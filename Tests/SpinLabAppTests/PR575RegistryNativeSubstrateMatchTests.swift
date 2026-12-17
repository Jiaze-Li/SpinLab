import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// A Registry row that the Library already holds under another key (a sample created in the app) is not "new":
/// same batch, material, orientation and treatment set, with no treatment written meaning the original substrate.
@Suite("PR575 Registry rows match samples created in the app", .serialized, .rulesGlobalState)
struct PR575RegistryNativeSubstrateMatchTests {
    private func provider(originName: String, originMatch: String) throws -> InlineRuleProvider {
        let json = """
        {
            "version": 4,
            "tokenization": { "separators": "_", "caseFold": "preserve" },
            "sources": ["file"],
            "channel": { "aliases": {} },
            "sampleId": { "batchPrefixes": [] },
            "substrateConfig": {
                "materials": [],
                "treatments": [
                    { "displayName": "baked", "matches": [ { "type": "equals", "value": "baked" } ] },
                    { "displayName": "\(originName)", "matches": [ { "type": "equals", "value": "\(originMatch)" } ] }
                ],
                "orientations": []
            }
        }
        """
        var ruleSet = try JSONDecoder().decode(FilenameRuleSet.self, from: Data(json.utf8))
        ruleSet.loadWarnings = ruleSet.compile()
        return InlineRuleProvider(loadResult: RuleLoader.LoadResult(
            ruleSet: ruleSet,
            warnings: ruleSet.loadWarnings,
            metadata: RuleLoader.RuleMetadata(schemaVersion: ruleSet.version, sourceLabel: "test", sourcePath: "", contentHash: "test", loadedAt: .now)
        ))
    }

    private func sample(id: String, batch: String, treatments: [String], material: String, orientation: String, origin: String?) -> LibrarySample {
        LibrarySample(
            id: id,
            displayName: "\(batch) - \((treatments + ["\(material)(\(orientation))"]).joined(separator: " "))",
            batchId: batch,
            substrateRaw: "",
            substrateDisplay: (treatments + ["\(material)(\(orientation))"]).joined(separator: " "),
            substrateTokens: treatments + [material, orientation],
            substrateTags: [],
            metadata: [:],
            numericTags: [:],
            numericDisplay: [:],
            updatedAt: Date(timeIntervalSince1970: 0),
            origin: origin
        )
    }

    private func index(_ samples: [LibrarySample], batch: String, keys: [String]) -> LibraryIndex {
        LibraryIndex(
            createdAt: .now, updatedAt: .now, registryInternalPath: nil, registrySourcePath: nil,
            batches: [LibraryBatch(id: batch, displayName: batch, sheetName: "S", metadata: [:], numericTags: [:], numericDisplay: [:],
                                   sampleKeys: keys, updatedAt: Date(timeIntervalSince1970: 0))],
            samples: samples
        )
    }

    private func registryRows(_ rows: [(String, [String])], batch: String = "PN122") -> LibraryIndex {
        let samples = rows.map { sample(id: "\(batch)|\($0.0)", batch: batch, treatments: $0.1, material: "STO", orientation: $0.0, origin: nil) }
        return index(samples, batch: batch, keys: samples.map(\.id))
    }

    private func nativeIndex(_ rows: [(String, String)], batch: String = "PN122", treatment: String = "o") -> LibraryIndex {
        let samples = rows.map { sample(id: $0.0, batch: batch, treatments: [treatment], material: "STO", orientation: $0.1, origin: "native") }
        var idx = index(samples, batch: batch, keys: [])
        idx.batches[0].origin = "native"
        return idx
    }

    @Test("registry row without treatment equals a native original sample: nothing new, changed or removed, no batch change")
    func noTreatmentIsOrigin() throws {
        let engine = LibraryDiffEngine(ruleProvider: try provider(originName: "o", originMatch: "o"))
        let current = nativeIndex([("smp_a", "001"), ("smp_b", "110")])
        let diff = engine.diff(current: current, updated: registryRows([("001", []), ("110", [])]))
        #expect(diff.newSamples.isEmpty)
        #expect(diff.changedSamples.isEmpty)
        #expect(diff.removedSamples.isEmpty)
        #expect(diff.changedBatches.isEmpty)
        #expect(diff.warnings.isEmpty)

        let review = LibrarySyncService(libraryStore: LibraryStore(), libraryDiffEngine: engine).makeReview(diff: diff)
        let indicators = LibraryMutationService().makeSyncChangeIndicators(review: review)
        #expect(indicators.batchStatusByID.isEmpty)
        #expect(indicators.sampleChangesByID.isEmpty)
        #expect(indicators.batchChangesByID.isEmpty)
    }

    @Test("a written treatment stays distinct: baked STO(001) is new next to native o STO(001)")
    func writtenTreatmentIsDistinct() throws {
        let engine = LibraryDiffEngine(ruleProvider: try provider(originName: "o", originMatch: "o"))
        let current = nativeIndex([("smp_a", "001")])
        let diff = engine.diff(current: current, updated: registryRows([("001", ["baked"])]))
        #expect(diff.newSamples.map(\.id) == ["PN122|001"])
        #expect(diff.removedSamples.isEmpty)
    }

    @Test("two native samples of the same substrate: not new, warning names both, nothing changed")
    func ambiguousMatchWarns() throws {
        let engine = LibraryDiffEngine(ruleProvider: try provider(originName: "o", originMatch: "o"))
        let current = nativeIndex([("smp_a", "001"), ("smp_b", "001")], batch: "PN116")
        let diff = engine.diff(current: current, updated: registryRows([("001", [])], batch: "PN116"))
        #expect(diff.newSamples.isEmpty)
        #expect(diff.changedSamples.isEmpty)
        #expect(diff.removedSamples.isEmpty)
        let warning = try #require(diff.warnings.first)
        #expect(warning.message.contains("PN116"))
        #expect(warning.message.contains("smp_a"))
        #expect(warning.message.contains("smp_b"))
    }

    @Test("the origin treatment comes from the rules, not from the letter o")
    func originFromRules() throws {
        let renamed = LibraryDiffEngine(ruleProvider: try provider(originName: "original", originMatch: "O"))
        let current = nativeIndex([("smp_a", "001")], treatment: "original")
        #expect(renamed.diff(current: current, updated: registryRows([("001", [])])).newSamples.isEmpty)
        // With rules that have no such origin entry, "original" is just another treatment, so the row is new.
        let plain = LibraryDiffEngine(ruleProvider: try provider(originName: "o", originMatch: "o"))
        #expect(plain.diff(current: current, updated: registryRows([("001", [])])).newSamples.count == 1)
    }

    @Test("a registry sample stored with the origin treatment is the row without treatment, not new plus removed")
    func registrySampleMatchedByOrigin() throws {
        let engine = LibraryDiffEngine(ruleProvider: try provider(originName: "o", originMatch: "o"))
        let stored = sample(id: "PN122|o|STO|001", batch: "PN122", treatments: ["o"], material: "STO", orientation: "001", origin: nil)
        let current = index([stored], batch: "PN122", keys: [stored.id])
        let diff = engine.diff(current: current, updated: registryRows([("001", [])]))
        #expect(diff.newSamples.isEmpty)
        #expect(diff.removedSamples.isEmpty)
        #expect(diff.changedBatches.isEmpty)
    }

    @Test("Apply All and Apply Selected leave matched native samples byte-for-byte and do not remove them")
    func applyKeepsNativeSamples() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "PR575-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appending(path: "lib", directoryHint: .isDirectory)
        let settings = LibrarySettings(rootPath: root.path, allowedBatchPrefixes: [])
        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let engine = LibraryDiffEngine(ruleProvider: try provider(originName: "o", originMatch: "o"))
        let sync = LibrarySyncService(libraryStore: store, libraryDiffEngine: engine)

        // Stored samples of the batch, as the app writes them: native.
        let seed = nativeIndex([("PN122|o|STO|001", "001"), ("PN122|o|STO|110", "110")])
        var registryA = seed
        registryA.samples = registryA.samples.map { var s = $0; s.origin = nil; return s }
        registryA.batches[0].origin = nil
        registryA.batches[0].sampleKeys = registryA.samples.map(\.id)
        _ = try sync.applyAll(preview: LibraryPreview(index: registryA, warnings: []), rootURL: root, settings: settings)
        for var s in try store.readOnlyCompleteIndex(rootURL: root).samples {
            s.origin = "native"
            try store.updateSample(s, rootURL: root)
        }

        func snapshot() throws -> [String: Data] {
            var result: [String: Data] = [:]
            let base = root.standardizedFileURL.path
            for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])! {
                guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
                result[String(url.standardizedFileURL.path.dropFirst(base.count))] = try Data(contentsOf: url)
            }
            return result
        }
        let storedBefore = try store.readOnlyCompleteIndex(rootURL: root).samples.map(\.id).sorted()
        #expect(storedBefore.count == 2)
        let before = try snapshot().filter { !$0.key.hasSuffix("index.json") }

        // The registry now lists the same two substrates under keys without a treatment.
        let preview = LibraryPreview(index: registryRows([("001", []), ("110", [])]), warnings: [])
        let baseline = try store.readOnlyCompleteIndex(rootURL: root)
        let diff = engine.diff(current: baseline, updated: preview.index)
        #expect(diff.newSamples.isEmpty && diff.changedSamples.isEmpty && diff.removedSamples.isEmpty)

        _ = try sync.applyBatch(batchId: "PN122", preview: preview, rootURL: root, settings: settings)
        _ = try sync.applyAll(preview: preview, rootURL: root, settings: settings)

        #expect(try store.readOnlyCompleteIndex(rootURL: root).samples.map(\.id).sorted() == storedBefore)
        let after = try snapshot().filter { !$0.key.hasSuffix("index.json") }
        #expect(after == before)
    }
}
