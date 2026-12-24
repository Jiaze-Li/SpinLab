import Foundation
import Testing
@testable import SpinLabApp

@Suite("Native Sample Protection - Batch Resilience")
struct NativeSampleBatchResilienceTests {
    private func makeTempLibrary() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-native-resilience-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func registrySample(id: String, batch: String, target: String) -> LibrarySample {
        LibrarySample(
            id: id, displayName: "Registry \(id)", batchId: batch, substrateRaw: "STO", substrateDisplay: "STO",
            substrateTokens: ["sto"], substrateTags: [], metadata: ["Target": target], orderedMetadata: [],
            numericTags: [:], numericDisplay: [:], sourceSheetName: "Sheet1", sourceRowNumber: 2,
            updatedAt: Date()
        )
    }

    private func registryBatch(id: String, sampleKeys: [String]) -> LibraryBatch {
        LibraryBatch(
            id: id, displayName: id, sheetName: "Sheet1", metadata: [:], numericTags: [:], numericDisplay: [:],
            sampleKeys: sampleKeys, updatedAt: Date()
        )
    }

    private func preview(batch: LibraryBatch, samples: [LibrarySample]) -> LibraryPreview {
        LibraryPreview(
            index: LibraryIndex(
                createdAt: Date(), updatedAt: Date(), registryInternalPath: nil, registrySourcePath: nil,
                batches: [batch], samples: samples
            ),
            warnings: []
        )
    }

    private func makeNative(root: URL, store: LibraryStore) throws -> LibrarySample {
        let draft = CreateNativeSampleDraft(
            batchId: "RB7", substrateDescription: "STO",
            displayName: "Native One", metadata: ["Target": "Native"]
        )
        let outcome = NativeSampleCreationService(ruleProvider: FixedRules.bundled).createSample(
            draft: draft, rootURL: root, libraryStore: store, settings: .default
        )
        guard case let .success(sample, _, _) = outcome else {
            throw CocoaError(.fileWriteUnknown)
        }
        return sample
    }

    @Test("A native conflict skips only that sample; Apply All still creates the others")
    func nativeConflictDoesNotBlockOtherSamples() throws {
        let root = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore()
        try store.ensureRootDirectories(at: root)
        let native = try makeNative(root: root, store: store)
        let sync = LibrarySyncService(libraryStore: store, libraryDiffEngine: LibraryDiffEngine(ruleProvider: FixedRules.bundled))

        let conflicting = registrySample(id: native.id, batch: "RB7", target: "WRONG")
        let clean1 = registrySample(id: "RB_REG1", batch: "RB7", target: "A")
        let clean2 = registrySample(id: "RB_REG2", batch: "RB7", target: "B")
        let batch = registryBatch(id: "RB7", sampleKeys: [native.id, clean1.id, clean2.id])

        _ = try sync.applyAll(
            preview: preview(batch: batch, samples: [conflicting, clean1, clean2]), rootURL: root, settings: .default
        )

        let index = try store.readOnlyCompleteIndex(rootURL: root)
        #expect(index.samples.contains { $0.legacySampleKey == "RB_REG1" })
        #expect(index.samples.contains { $0.legacySampleKey == "RB_REG2" })
        #expect(index.samples.first { $0.id == native.id }?.metadata["Target"] == "Native")
    }

    @Test("Applying to a Library Root that does not exist yet creates it instead of failing")
    func applyAllCreatesMissingRoot() throws {
        let parent = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appending(path: "NotYetCreated", directoryHint: .isDirectory)
        let store = LibraryStore()
        let sync = LibrarySyncService(libraryStore: store, libraryDiffEngine: LibraryDiffEngine(ruleProvider: FixedRules.bundled))
        let prev = preview(batch: registryBatch(id: "RB7", sampleKeys: []), samples: [])

        #expect(!FileManager.default.fileExists(atPath: root.path))
        _ = try sync.applyAll(preview: prev, rootURL: root, settings: .default)
        #expect(FileManager.default.fileExists(atPath: root.path))
    }
}
