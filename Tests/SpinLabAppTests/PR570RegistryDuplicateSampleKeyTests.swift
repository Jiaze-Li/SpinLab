import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// A sample key the registry defines twice must not block the sync review of everything else, and must never be
/// guessed: the review neither creates, changes nor removes the Library sample with that key.
@Suite("PR570 Registry duplicate sample key", .serialized, .rulesGlobalState)
struct PR570RegistryDuplicateSampleKeyTests {
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "PR570-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func parse(duplicate: Bool, in dir: URL, settings: LibrarySettings) throws -> LibraryRegistryParser.ParsedResult {
        let xlsx = dir.appending(path: "registry-\(duplicate).xlsx")
        try RegistryGrowthXLSXFixture.buildForDuplicateSampleKey(duplicate: duplicate, to: xlsx)
        return try withBundledRules { provider in
            try LibraryRegistryParser(ruleProvider: provider).parse(xlsxURL: xlsx, settings: settings)
        }
    }

    /// Relative path -> file bytes, for everything under `dir`.
    private func snapshot(_ dir: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        let base = dir.standardizedFileURL.path
        for case let url as URL in FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])! {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            result[String(url.standardizedFileURL.path.dropFirst(base.count))] = try Data(contentsOf: url)
        }
        return result
    }

    @Test("a duplicate key is reported with both rows and the rest of the registry is prepared")
    func previewKeepsGoing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = LibrarySettings(rootPath: dir.path, allowedBatchPrefixes: [])
        let parsed = try parse(duplicate: true, in: dir, settings: settings)

        let conflictKey = try #require(parsed.index.registryConflicts.keys.first)
        #expect(parsed.index.registryConflicts.count == 1)
        #expect(parsed.index.samples.allSatisfy { $0.id != conflictKey })
        #expect(parsed.index.batches.first { $0.id == "LNO2" }?.sampleKeys.contains(conflictKey) == false)
        let warning = try #require(parsed.warnings.first { $0.severity == .error })
        #expect(warning.affectedSampleKey == conflictKey)
        #expect(warning.message.contains(conflictKey))
        #expect(warning.message.contains("sheet LNO, row 3"))
        #expect(warning.message.contains("sheet LNO, row 6"))

        let root = dir.appending(path: "lib", directoryHint: .isDirectory)
        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let diff = LibraryDiffEngine().diff(current: try store.readOnlyCompleteIndex(rootURL: root), updated: parsed.index)
        #expect(diff.newSamples.count == 3)
        #expect(diff.newSamples.contains { $0.batchId == "LNO1" })
        #expect(diff.newSamples.contains { $0.batchId == "LNO3" })
        #expect(diff.newSamples.contains { $0.batchId == "LNO2" && $0.substrateDisplay.contains("LAO") })
        #expect(diff.newSamples.allSatisfy { $0.id != conflictKey })
        #expect(diff.changedSamples.isEmpty)
        #expect(diff.removedSamples.isEmpty)
    }

    @Test("a stored Sample with the conflicting key is left untouched by Apply All and Apply Selected")
    func storedSampleIsProtected() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = LibrarySettings(rootPath: dir.path, allowedBatchPrefixes: [])
        let root = dir.appending(path: "lib", directoryHint: .isDirectory)
        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let sync = LibrarySyncService(libraryStore: store, libraryDiffEngine: LibraryDiffEngine())

        // The registry was fine once: everything, including LNO2 / STO(001), is stored.
        let clean = try parse(duplicate: false, in: dir, settings: settings)
        _ = try sync.applyAll(preview: LibraryPreview(index: clean.index, warnings: clean.warnings), rootURL: root, settings: settings)
        let conflictKey = try #require(clean.index.samples.first { $0.batchId == "LNO2" && $0.substrateDisplay.contains("STO") }?.id)
        let stored = try #require(try store.readOnlyCompleteIndex(rootURL: root).samples.first { $0.legacySampleKey == conflictKey })
        let sampleDir = store.resolvedBatchDirectoryURL(root, batchID: "LNO2")
        let before = try snapshot(sampleDir)
        #expect(!before.isEmpty)

        // Now the registry repeats the key. The review must not remove or change that Sample.
        let dup = try parse(duplicate: true, in: dir, settings: settings)
        #expect(dup.index.registryConflicts.keys.contains(conflictKey))
        let preview = LibraryPreview(index: dup.index, warnings: dup.warnings)
        let baseline = try store.readOnlyCompleteIndex(rootURL: root)
        let diff = LibraryDiffEngine().diff(current: baseline, updated: dup.index)
        #expect(!diff.removedSamples.contains { $0.id == stored.id })
        #expect(!diff.changedSamples.contains { $0.sample.id == stored.id })
        #expect(!diff.newSamples.contains { $0.legacySampleKey == conflictKey })
        #expect(diff.changedBatches.allSatisfy { $0.batch.sampleKeys.contains(stored.id) || $0.batch.id != "LNO2" })

        _ = try sync.applyBatch(batchId: "LNO2", preview: preview, rootURL: root, settings: settings)
        _ = try sync.applyAll(preview: preview, rootURL: root, settings: settings)
        // Batch-level registry metadata still follows the registry rows (existing behaviour); everything else,
        // i.e. the stored Sample's own files, stays byte-for-byte.
        let afterFiles = try snapshot(sampleDir)
        #expect(afterFiles.filter { $0.key != "/batch.json" } == before.filter { $0.key != "/batch.json" })
        let after = try store.readOnlyCompleteIndex(rootURL: root)
        #expect(after.samples.contains { $0.id == stored.id })
        #expect(after.batches.first { $0.id == "LNO2" }?.sampleKeys.contains(stored.id) == true)
    }

    @Test("an unreadable or missing registry still fails")
    func unreadableRegistryStillFails() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = LibrarySettings(rootPath: dir.path, allowedBatchPrefixes: [])
        let junk = dir.appending(path: "junk.xlsx")
        try Data("not a workbook".utf8).write(to: junk)
        let dataActor = SpinLabDataActor()
        await #expect(throws: (any Error).self) {
            _ = try await dataActor.parseLibraryPreview(registryPath: junk.path, settings: settings)
        }
        await #expect(throws: (any Error).self) {
            _ = try await dataActor.parseLibraryPreview(registryPath: dir.appending(path: "missing.xlsx").path, settings: settings)
        }
    }
}
