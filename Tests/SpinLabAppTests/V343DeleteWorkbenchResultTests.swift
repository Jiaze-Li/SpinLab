import Foundation
import Testing
@testable import SpinLabApp

// MARK: - Fixture

/// Self-contained temp directory that mirrors a Library's `samples/` layout.
private struct FixtureDelete {
    let rootURL: URL
    let resolver: LibraryPathResolver
    private let fm = FileManager.default

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    init() throws {
        rootURL = fm.temporaryDirectory.appending(
            path: "spinlab-v343-delete-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        resolver = LibraryPathResolver(libraryRootURL: rootURL)
    }

    func cleanup() { try? fm.removeItem(at: rootURL) }

    // MARK: - Helpers

    /// Creates `samples/{sampleKey}/_spinlab/results_index.json` with the given references.
    func writeResultsIndex(sampleKey: String, references: [WorkbenchResultReference]) throws {
        let index = WorkbenchResultsIndex(sampleKey: sampleKey, updatedAt: Date(), references: references)
        let data = try Self.encoder.encode(index)
        let url = rootURL.appending(path: "samples/\(sampleKey)/_spinlab/results_index.json")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// Creates `samples/{sampleKey}/_spinlab/measurement_plot_index.json` with the given entries.
    func writePlotIndex(sampleKey: String, entries: [String: [String]]) throws {
        let index = MeasurementPlotIndex(sampleKey: sampleKey, updatedAt: Date(), entries: entries)
        let data = try Self.encoder.encode(index)
        let url = rootURL.appending(path: "samples/\(sampleKey)/_spinlab/measurement_plot_index.json")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// Writes corrupt (non-JSON) bytes to results_index.json.
    func writeCorruptResultsIndex(sampleKey: String) throws {
        let url = rootURL.appending(path: "samples/\(sampleKey)/_spinlab/results_index.json")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("<<<NOT JSON>>>".utf8).write(to: url)
    }

    /// Creates a dummy chart PNG so we can verify deletion.
    func writeChartFile(relativePath: String) throws {
        let url = try resolver.absoluteURL(for: relativePath)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("PNG".utf8).write(to: url)
    }

    func writeArchiveRootConflict(sampleKey: String) throws {
        let url = rootURL.appending(path: "samples/\(sampleKey)/deleted-charts")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("conflict".utf8).write(to: url)
    }

    func fileExists(relativePath: String) -> Bool {
        guard let url = try? resolver.absoluteURL(for: relativePath) else { return false }
        return fm.fileExists(atPath: url.path)
    }

    func loadResultsIndex(sampleKey: String) -> WorkbenchResultsIndex? {
        LoadWorkbenchResultsUseCase(pathResolver: resolver).execute(sampleKey: sampleKey)
    }

    func loadPlotIndex(sampleKey: String) -> MeasurementPlotIndex? {
        LoadMeasurementPlotIndexUseCase(pathResolver: resolver).execute(sampleKey: sampleKey)
    }

    func archivedRelativePath(for ref: WorkbenchResultReference, fileName: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss"

        let keyPart: String
        if !ref.chartIdentityKey.isEmpty {
            keyPart = ref.chartIdentityKey
        } else {
            let stem = URL(fileURLWithPath: ref.chartImagePath).deletingPathExtension().lastPathComponent
            keyPart = stem.isEmpty ? "chart" : stem
        }
        let archiveFolderName = "\(keyPart)-\(formatter.string(from: ref.generatedAt))"
        let components = ref.chartImagePath.split(separator: "/").map(String.init)
        guard let chartsIndex = components.firstIndex(of: "charts"), chartsIndex > 0 else {
            return "deleted-charts/\(archiveFolderName)/\(fileName)"
        }
        let prefix = components.prefix(chartsIndex).joined(separator: "/")
        return "\(prefix)/deleted-charts/\(archiveFolderName)/\(fileName)"
    }
}

private func makeRef(
    key: String = "chart-A",
    imagePath: String = "samples/S1/charts/chart-A.png",
    manifestPath: String = "samples/S1/charts/chart-A.manifest.json",
    generatedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
) -> WorkbenchResultReference {
    WorkbenchResultReference(
        chartIdentityKey: key,
        chartImagePath: imagePath,
        manifestPath: manifestPath,
        workflowID: "wf-1",
        generatedAt: generatedAt
    )
}

// MARK: - Happy path

@Suite("deleteWorkbenchResult — happy path")
struct DeleteWorkbenchResultHappyPath {

    @Test("archives chart files and removes active references")
    func archivesFilesAndRemovesActiveReferences() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let refA = makeRef()
        let refB = makeRef(key: "chart-B", imagePath: "samples/S1/charts/chart-B.png",
                           manifestPath: "samples/S1/charts/chart-B.manifest.json")
        try f.writeResultsIndex(sampleKey: "S1", references: [refA, refB])
        try f.writeChartFile(relativePath: refA.chartImagePath)
        try f.writeChartFile(relativePath: refA.manifestPath)

        let success = LibraryDiskCleanupService.deleteWorkbenchResultOnDisk(refA, rootURL: f.rootURL)

        #expect(success)
        // results_index should retain refB but not refA
        let idx = f.loadResultsIndex(sampleKey: "S1")
        #expect(idx != nil)
        #expect(idx?.references.count == 1)
        #expect(idx?.references.first?.chartIdentityKey == "chart-B")
        // chart files should be archived, not discarded
        #expect(!f.fileExists(relativePath: refA.chartImagePath))
        #expect(!f.fileExists(relativePath: refA.manifestPath))
        #expect(f.fileExists(relativePath: f.archivedRelativePath(for: refA, fileName: "chart-A.png")))
        #expect(f.fileExists(relativePath: f.archivedRelativePath(for: refA, fileName: "chart-A.manifest.json")))
        #expect(f.fileExists(relativePath: f.archivedRelativePath(for: refA, fileName: "archive.json")))
    }

    @Test("cleans measurement_plot_index.json on disk after delete")
    func cleansPlotIndexOnDisk() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let refA = makeRef()
        try f.writeResultsIndex(sampleKey: "S1", references: [refA])
        try f.writePlotIndex(sampleKey: "S1", entries: [
            "data1.txt": ["chart-A", "chart-B"],
            "data2.txt": ["chart-A"]
        ])
        try f.writeChartFile(relativePath: refA.chartImagePath)
        try f.writeChartFile(relativePath: refA.manifestPath)

        let success = LibraryDiskCleanupService.deleteWorkbenchResultOnDisk(refA, rootURL: f.rootURL)
        #expect(success)

        let plotIdx = f.loadPlotIndex(sampleKey: "S1")
        #expect(plotIdx != nil)
        // "chart-A" removed; "data1.txt" retains only "chart-B"; "data2.txt" dropped (empty)
        #expect(plotIdx?.entries.count == 1)
        #expect(plotIdx?.entries["data1.txt"] == ["chart-B"])
        #expect(plotIdx?.entries["data2.txt"] == nil)
    }

    @Test("succeeds when measurement_plot_index.json is absent")
    func succeedsWithoutPlotIndex() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let refA = makeRef()
        try f.writeResultsIndex(sampleKey: "S1", references: [refA])
        try f.writeChartFile(relativePath: refA.chartImagePath)
        try f.writeChartFile(relativePath: refA.manifestPath)
        // No plot index file created

        let success = LibraryDiskCleanupService.deleteWorkbenchResultOnDisk(refA, rootURL: f.rootURL)
        #expect(success)
        #expect(!f.fileExists(relativePath: refA.chartImagePath))
    }
}

@Suite("deleteWorkbenchResult — archive rollback")
struct DeleteWorkbenchResultArchiveRollback {

    @Test("returns false and leaves active data intact when archive staging fails")
    func archiveStagingFailureLeavesActiveDataIntact() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let refA = makeRef()
        try f.writeResultsIndex(sampleKey: "S1", references: [refA])
        try f.writePlotIndex(sampleKey: "S1", entries: ["run1.dat": ["chart-A"]])
        try f.writeChartFile(relativePath: refA.chartImagePath)
        try f.writeChartFile(relativePath: refA.manifestPath)
        try f.writeArchiveRootConflict(sampleKey: "S1")

        let success = LibraryDiskCleanupService.deleteWorkbenchResultOnDisk(refA, rootURL: f.rootURL)

        #expect(!success)
        let idx = f.loadResultsIndex(sampleKey: "S1")
        #expect(idx?.references.map(\.chartIdentityKey) == ["chart-A"])
        let plotIdx = f.loadPlotIndex(sampleKey: "S1")
        #expect(plotIdx?.entries["run1.dat"] == ["chart-A"])
        #expect(f.fileExists(relativePath: refA.chartImagePath))
        #expect(f.fileExists(relativePath: refA.manifestPath))
    }
}

// MARK: - Fail-closed

@Suite("deleteWorkbenchResult — fail-closed on corrupt index")
struct DeleteWorkbenchResultFailClosed {

    @Test("aborts when results_index.json is corrupt — files untouched")
    func abortsOnCorruptIndex() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let refA = makeRef()
        try f.writeCorruptResultsIndex(sampleKey: "S1")
        try f.writeChartFile(relativePath: refA.chartImagePath)
        try f.writeChartFile(relativePath: refA.manifestPath)

        let success = LibraryDiskCleanupService.deleteWorkbenchResultOnDisk(refA, rootURL: f.rootURL)

        #expect(!success)
        // Chart files must NOT be deleted — fail-closed
        #expect(f.fileExists(relativePath: refA.chartImagePath))
        #expect(f.fileExists(relativePath: refA.manifestPath))
    }

    @Test("aborts when ANY sample has corrupt index, even if other samples are clean")
    func abortsOnAnyCorruptSample() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let refA = makeRef()
        // S1 is valid and references chart-A
        try f.writeResultsIndex(sampleKey: "S1", references: [refA])
        // S2 is corrupt
        try f.writeCorruptResultsIndex(sampleKey: "S2")
        try f.writeChartFile(relativePath: refA.chartImagePath)

        let success = LibraryDiskCleanupService.deleteWorkbenchResultOnDisk(refA, rootURL: f.rootURL)

        #expect(!success)
        // Even S1's index should be unchanged — atomic abort
        let idx = f.loadResultsIndex(sampleKey: "S1")
        #expect(idx?.references.count == 1)
        #expect(f.fileExists(relativePath: refA.chartImagePath))
    }
}

// MARK: - Multi-sample

@Suite("deleteWorkbenchResult — multi-sample cleanup")
struct DeleteWorkbenchResultMultiSample {

    @Test("cleans both results_index and plot_index across multiple samples")
    func cleansAcrossSamples() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let refA = makeRef()
        let refA2 = makeRef(key: "chart-A",
                            imagePath: "samples/S2/charts/chart-A.png",
                            manifestPath: "samples/S2/charts/chart-A.manifest.json")

        // Both S1 and S2 reference chart-A
        try f.writeResultsIndex(sampleKey: "S1", references: [refA])
        try f.writeResultsIndex(sampleKey: "S2", references: [refA2])
        try f.writePlotIndex(sampleKey: "S1", entries: ["data.txt": ["chart-A"]])
        try f.writePlotIndex(sampleKey: "S2", entries: ["data.txt": ["chart-A", "chart-C"]])
        try f.writeChartFile(relativePath: refA.chartImagePath)
        try f.writeChartFile(relativePath: refA.manifestPath)

        let success = LibraryDiskCleanupService.deleteWorkbenchResultOnDisk(refA, rootURL: f.rootURL)
        #expect(success)

        // S1: results_index empty, plot_index entry dropped
        let idx1 = f.loadResultsIndex(sampleKey: "S1")
        #expect(idx1?.references.isEmpty == true)
        let plot1 = f.loadPlotIndex(sampleKey: "S1")
        #expect(plot1?.entries.isEmpty == true)

        // S2: results_index empty, plot_index retains chart-C
        let idx2 = f.loadResultsIndex(sampleKey: "S2")
        #expect(idx2?.references.isEmpty == true)
        let plot2 = f.loadPlotIndex(sampleKey: "S2")
        #expect(plot2?.entries["data.txt"] == ["chart-C"])
    }
}

// MARK: - Empty identity key safety

@Suite("deleteWorkbenchResult — empty identity key safety")
struct DeleteWorkbenchResultEmptyIdentityKey {

    @Test("deleting one empty-key chart preserves sibling empty-key, valid-key, and other-sample charts")
    func deletingOneEmptyKeyPreservesSiblings() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let sharedTime = Date(timeIntervalSince1970: 1_700_000_000)
        let emptyA = makeRef(
            key: "",
            imagePath: "samples/S1/charts/legacy_a.png",
            manifestPath: "samples/S1/charts/legacy_a.manifest.json",
            generatedAt: sharedTime
        )
        let emptyB = makeRef(
            key: "",
            imagePath: "samples/S1/charts/legacy_b.png",
            manifestPath: "samples/S1/charts/legacy_b.manifest.json",
            generatedAt: sharedTime
        )
        let validC = makeRef(
            key: "chart-C",
            imagePath: "samples/S1/charts/chart-C.png",
            manifestPath: "samples/S1/charts/chart-C.manifest.json",
            generatedAt: sharedTime
        )
        let otherSampleEmpty = makeRef(
            key: "",
            imagePath: "samples/S2/charts/other_legacy.png",
            manifestPath: "samples/S2/charts/other_legacy.manifest.json",
            generatedAt: sharedTime
        )

        try f.writeResultsIndex(sampleKey: "S1", references: [emptyA, emptyB, validC])
        try f.writeResultsIndex(sampleKey: "S2", references: [otherSampleEmpty])
        for ref in [emptyA, emptyB, validC, otherSampleEmpty] {
            try f.writeChartFile(relativePath: ref.chartImagePath)
            try f.writeChartFile(relativePath: ref.manifestPath)
        }

        let success = LibraryDiskCleanupService.deleteWorkbenchResultOnDisk(emptyA, rootURL: f.rootURL)
        #expect(success)

        // S1: only emptyA removed; emptyB and validC remain in index and on disk
        let idx1 = f.loadResultsIndex(sampleKey: "S1")
        #expect(idx1?.references.count == 2)
        #expect(idx1?.references.contains { $0.chartImagePath == emptyA.chartImagePath } == false)
        #expect(idx1?.references.contains { $0.chartImagePath == emptyB.chartImagePath } == true)
        #expect(idx1?.references.contains { $0.chartIdentityKey == "chart-C" } == true)

        #expect(!f.fileExists(relativePath: emptyA.chartImagePath))
        #expect(!f.fileExists(relativePath: emptyA.manifestPath))
        #expect(f.fileExists(relativePath: emptyB.chartImagePath))
        #expect(f.fileExists(relativePath: emptyB.manifestPath))
        #expect(f.fileExists(relativePath: validC.chartImagePath))
        #expect(f.fileExists(relativePath: validC.manifestPath))

        // Archived emptyA is recoverable under deleted-charts/legacy_a-<ts>/
        #expect(f.fileExists(relativePath: f.archivedRelativePath(for: emptyA, fileName: "legacy_a.png")))
        #expect(f.fileExists(relativePath: f.archivedRelativePath(for: emptyA, fileName: "legacy_a.manifest.json")))
        #expect(f.fileExists(relativePath: f.archivedRelativePath(for: emptyA, fileName: "archive.json")))

        // S2: completely untouched
        let idx2 = f.loadResultsIndex(sampleKey: "S2")
        #expect(idx2?.references.count == 1)
        #expect(f.fileExists(relativePath: otherSampleEmpty.chartImagePath))
        #expect(f.fileExists(relativePath: otherSampleEmpty.manifestPath))

        // Deleting second empty-key chart with identical generatedAt also succeeds without archive collision
        let successB = LibraryDiskCleanupService.deleteWorkbenchResultOnDisk(emptyB, rootURL: f.rootURL)
        #expect(successB)
        #expect(f.loadResultsIndex(sampleKey: "S1")?.references.map(\.chartIdentityKey) == ["chart-C"])
        #expect(f.fileExists(relativePath: f.archivedRelativePath(for: emptyB, fileName: "legacy_b.png")))
    }
}

// MARK: - Archive collision, restore failure, and samples-scan failure safety

@Suite("deleteWorkbenchResult — archive & scan fail-closed safety")
struct DeleteWorkbenchResultArchiveAndScanSafety {

    private final class FaultingFileManager: FileManager, @unchecked Sendable {
        var failListingURLs: Set<URL> = []
        var failRemoveURLs: Set<URL> = []
        var failCopyDestinations: Set<URL> = []

        override func contentsOfDirectory(
            at url: URL,
            includingPropertiesForKeys keys: [URLResourceKey]?,
            options mask: FileManager.DirectoryEnumerationOptions = []
        ) throws -> [URL] {
            if failListingURLs.contains(url.standardizedFileURL) {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
            }
            return try super.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: mask)
        }

        override func removeItem(at URL: URL) throws {
            if failRemoveURLs.contains(URL.standardizedFileURL) {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
            }
            try super.removeItem(at: URL)
        }

        override func copyItem(at srcURL: URL, to dstURL: URL) throws {
            if failCopyDestinations.contains(dstURL.standardizedFileURL) {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
            }
            try super.copyItem(at: srcURL, to: dstURL)
        }
    }

    @Test("pre-existing archive directory is never overwritten or deleted on collision")
    func preExistingArchivePreserved() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let refA = makeRef()
        try f.writeResultsIndex(sampleKey: "S1", references: [refA])
        try f.writeChartFile(relativePath: refA.chartImagePath)
        try f.writeChartFile(relativePath: refA.manifestPath)

        // Seed a historical archive at the exact target archive directory
        let historicalRel = f.archivedRelativePath(for: refA, fileName: "historical.png")
        let historicalURL = try f.resolver.absoluteURL(for: historicalRel)
        try FileManager.default.createDirectory(at: historicalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("HISTORICAL".utf8).write(to: historicalURL)

        let outcome = LibraryDiskCleanupService.deleteWorkbenchResultOnDiskWithDetails(refA, rootURL: f.rootURL)
        #expect(!outcome.succeeded)
        #expect(outcome.errorMessage?.contains("already exists") == true)

        // Historical archive must remain completely intact
        #expect(f.fileExists(relativePath: historicalRel))
        #expect(try Data(contentsOf: historicalURL) == Data("HISTORICAL".utf8))

        // Active chart and index must also remain untouched
        #expect(f.fileExists(relativePath: refA.chartImagePath))
        #expect(f.fileExists(relativePath: refA.manifestPath))
        #expect(f.loadResultsIndex(sampleKey: "S1")?.references.count == 1)
    }

    @Test("rollback file restore failure preserves archive copy and reports failure")
    func rollbackRestoreFailurePreservesArchive() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let refA = makeRef()
        try f.writeResultsIndex(sampleKey: "S1", references: [refA])
        try f.writeChartFile(relativePath: refA.chartImagePath)
        try f.writeChartFile(relativePath: refA.manifestPath)

        let imageURL = try f.resolver.absoluteURL(for: refA.chartImagePath).standardizedFileURL
        let manifestURL = try f.resolver.absoluteURL(for: refA.manifestPath).standardizedFileURL

        let fm = FaultingFileManager()
        // Allow PNG removal, fail manifest removal, then fail restoring PNG from archive
        fm.failRemoveURLs.insert(manifestURL)
        fm.failCopyDestinations.insert(imageURL)

        let outcome = LibraryDiskCleanupService.deleteWorkbenchResultOnDiskWithDetails(
            refA,
            rootURL: f.rootURL,
            fileManager: fm
        )
        #expect(!outcome.succeeded)
        #expect(outcome.errorMessage?.contains("archive copy preserved") == true)

        // Archive copy MUST still exist so the user can recover
        #expect(f.fileExists(relativePath: f.archivedRelativePath(for: refA, fileName: "chart-A.png")))
        #expect(f.fileExists(relativePath: f.archivedRelativePath(for: refA, fileName: "chart-A.manifest.json")))
        #expect(f.fileExists(relativePath: f.archivedRelativePath(for: refA, fileName: "archive.json")))
    }

    @Test("samples directory enumeration failure aborts without deleting files")
    func samplesScanFailureAbortsSafely() throws {
        let f = try FixtureDelete()
        defer { f.cleanup() }

        let refA = makeRef()
        try f.writeResultsIndex(sampleKey: "S1", references: [refA])
        try f.writeChartFile(relativePath: refA.chartImagePath)
        try f.writeChartFile(relativePath: refA.manifestPath)

        let fm = FaultingFileManager()
        let samplesURL = f.rootURL.appending(path: "samples", directoryHint: .isDirectory).standardizedFileURL
        fm.failListingURLs.insert(samplesURL)

        let outcome = LibraryDiskCleanupService.deleteWorkbenchResultOnDiskWithDetails(
            refA,
            rootURL: f.rootURL,
            fileManager: fm
        )
        #expect(!outcome.succeeded)
        #expect(outcome.errorMessage?.contains("scan samples directory") == true)

        // Nothing deleted or archived
        #expect(f.fileExists(relativePath: refA.chartImagePath))
        #expect(f.fileExists(relativePath: refA.manifestPath))
        #expect(!f.fileExists(relativePath: f.archivedRelativePath(for: refA, fileName: "chart-A.png")))
        #expect(f.loadResultsIndex(sampleKey: "S1")?.references.count == 1)
    }
}
