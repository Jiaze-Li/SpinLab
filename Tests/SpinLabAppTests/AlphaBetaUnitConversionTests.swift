import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

@Suite("3ω α/β one-time unit conversion (#405)")
struct AlphaBetaUnitConversionTests {
    private let alphaUnit = "Ω·μm³·cm²·V⁻²·S⁻²"
    private let betaUnit = "Ω·μm³·V⁻²"

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "alpha-beta-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func record(_ id: String, _ metric: String, _ value: Double, _ unit: String,
                        workflow: String = "3w") -> WorkbenchMetricRecord {
        WorkbenchMetricRecord(
            recordID: id, sampleKey: "PN1|a|STO|111", displayKey: "PN1", workflowID: workflow, metric: metric,
            value: value, canonicalUnit: unit, generatedAt: Date(timeIntervalSince1970: 0), runID: "run")
    }

    /// A file as earlier versions wrote it: no `valueIsPhysical` anywhere.
    private func writeOldStore(_ records: [WorkbenchMetricRecord], root: URL, sampleKey: String = "PN1|a|STO|111") throws -> URL {
        let layout = LibraryArtifactLayout(libraryRootURL: root)
        let index = Dictionary(uniqueKeysWithValues: records.map {
            ($0.recordID, WorkbenchLatestMetricPointer(
                recordID: $0.recordID, value: $0.value, canonicalUnit: $0.canonicalUnit, generatedAt: $0.generatedAt))
        })
        let url = try layout.measurementDataURL(sampleKey: sampleKey)
        try AtomicFileWriter().write(
            LibraryMeasurementDataStore(layout: layout).encode(WorkbenchMeasurementDataStore(records: records, latestIndex: index)),
            to: url)
        return url
    }

    private func load(_ root: URL) throws -> WorkbenchMeasurementDataStore {
        try #require(try LibraryMeasurementDataStore(layout: LibraryArtifactLayout(libraryRootURL: root))
            .loadStrict(sampleKey: "PN1|a|STO|111"))
    }

    private func backups(_ root: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(
            atPath: root.appending(path: AlphaBetaUnitConversion.backupsRelativePath).path)) ?? []
    }

    @Test("converts records and current values after backing the file up; other records stay")
    func converts() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try writeOldStore([
            record("a", "alpha", 9.4e0, alphaUnit),
            record("b", "beta", -92.0, betaUnit),
            record("si", "alpha", 2.3e-30, "Ω·m³/V²"),
            record("r2", "r_squared", 0.99, ""),
            record("ahe", "Hc", 0.5, "T", workflow: "AHE"),
        ], root: root)
        let original = try Data(contentsOf: url)

        try AlphaBetaUnitConversion(rootURL: root).runIfNeeded()

        let store = try load(root)
        let values = Dictionary(uniqueKeysWithValues: store.records.map { ($0.recordID, $0.value) })
        #expect(values == ["a": 9.4e0 / 1e9, "b": -92.0 / 1e2, "si": 2.3e-30, "r2": 0.99, "ahe": 0.5])
        #expect(store.latestIndex.mapValues(\.value) == values)
        let folder = try #require(backups(root).first)
        let backup = root.appending(
            path: "\(AlphaBetaUnitConversion.backupsRelativePath)/\(folder)/samples/PN1|a|STO|111/_spinlab/measurement_data.json")
        #expect(try Data(contentsOf: backup) == original)
    }

    @Test("a second run changes nothing, with or without the completion file")
    func neverDividesTwice() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try writeOldStore([record("a", "alpha", 9.4, alphaUnit)], root: root)
        try AlphaBetaUnitConversion(rootURL: root).runIfNeeded()
        let converted = try Data(contentsOf: url)

        try AlphaBetaUnitConversion(rootURL: root).runIfNeeded()
        #expect(try Data(contentsOf: url) == converted)

        // As after an interrupted run: the record's own mark protects it.
        try FileManager.default.removeItem(at: root.appending(path: AlphaBetaUnitConversion.completionRelativePath))
        try AlphaBetaUnitConversion(rootURL: root).runIfNeeded()
        #expect(try Data(contentsOf: url) == converted)
        #expect(backups(root).count == 1)
    }

    @Test("once complete, a file whose marks were lost is not divided again")
    func completionStopsLaterRuns() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeOldStore([record("a", "alpha", 9.4, alphaUnit)], root: root)
        try AlphaBetaUnitConversion(rootURL: root).runIfNeeded()
        // An older app rewriting the file drops the field it does not know.
        let url = try writeOldStore([record("a", "alpha", 9.4e-9, alphaUnit)], root: root)
        let before = try Data(contentsOf: url)

        try AlphaBetaUnitConversion(rootURL: root).runIfNeeded()
        #expect(try Data(contentsOf: url) == before)
    }

    @Test("a value saved by this version is marked and never converted")
    func newRecordsAreNotConverted() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try PersistMeasurementDataUseCase(writer: AtomicFileWriter(), pathResolver: LibraryPathResolver(libraryRootURL: root))
            .execute(sampleKey: "PN1|a|STO|111", record: record("new", "alpha", 9.4e-9, alphaUnit))

        #expect(try load(root).records.map(\.valueIsPhysical) == [true])

        try AlphaBetaUnitConversion(rootURL: root).runIfNeeded()

        #expect(try load(root).records.map(\.value) == [9.4e-9])
        #expect(backups(root).isEmpty)
    }

    @Test("an unreadable file is reported, the rest are converted, and a later run finishes the job")
    func unreadableFileIsRetried() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeOldStore([record("a", "alpha", 9.4, alphaUnit)], root: root)
        let broken = try LibraryArtifactLayout(libraryRootURL: root).measurementDataURL(sampleKey: "PN2")
        try AtomicFileWriter().write(Data("not json".utf8), to: broken)

        #expect(throws: (any Error).self) { try AlphaBetaUnitConversion(rootURL: root).runIfNeeded() }
        #expect(try load(root).records.map(\.value) == [9.4 / 1e9])
        #expect(!FileManager.default.fileExists(
            atPath: root.appending(path: AlphaBetaUnitConversion.completionRelativePath).path))

        _ = try writeOldStore([record("c", "beta", 50, betaUnit)], root: root, sampleKey: "PN2")
        try AlphaBetaUnitConversion(rootURL: root).runIfNeeded()
        #expect(try load(root).records.map(\.value) == [9.4 / 1e9])
        #expect(try LibraryMeasurementDataStore(layout: LibraryArtifactLayout(libraryRootURL: root))
            .loadStrict(sampleKey: "PN2")?.records.map(\.value) == [0.5])
    }

    @Test("after a partly failed run, a converted file whose marks were lost is not divided again")
    func lostMarksBeforeRetry() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try writeOldStore([record("a", "alpha", 9.4, alphaUnit)], root: root)
        let broken = try LibraryArtifactLayout(libraryRootURL: root).measurementDataURL(sampleKey: "PN2")
        try AtomicFileWriter().write(Data("not json".utf8), to: broken)
        #expect(throws: (any Error).self) { try AlphaBetaUnitConversion(rootURL: root).runIfNeeded() }
        // An older app rewriting the converted file drops the field it does not know.
        let url = try writeOldStore([record("a", "alpha", 9.4 / 1e9, alphaUnit)], root: root)
        let before = try Data(contentsOf: url)

        _ = try writeOldStore([record("c", "beta", 50, betaUnit)], root: root, sampleKey: "PN2")
        try AlphaBetaUnitConversion(rootURL: root).runIfNeeded()

        #expect(try Data(contentsOf: url) == before)
        #expect(try LibraryMeasurementDataStore(layout: LibraryArtifactLayout(libraryRootURL: root))
            .loadStrict(sampleKey: "PN2")?.records.map(\.value) == [0.5])
    }

    @Test("a Library with no saved metrics is not written to")
    func emptyLibraryUntouched() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "samples/PN1"), withIntermediateDirectories: true)
        try AlphaBetaUnitConversion(rootURL: root).runIfNeeded()
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "_spinlab").path))
    }
}
