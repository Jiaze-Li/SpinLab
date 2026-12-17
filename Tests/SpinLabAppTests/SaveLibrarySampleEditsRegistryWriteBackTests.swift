import CryptoKit
import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("Sample edits and the Registry spreadsheet (V1 writes, V2 never)")
struct SaveLibrarySampleEditsRegistryWriteBackTests {
    private let baseDate = Date(timeIntervalSince1970: 1_000_000)

    /// Registry-origin sample: no `origin` field, like the real Library's registry samples.
    private var sample: LibrarySample {
        LibrarySample(
            id: "S1", displayName: "S1", batchId: "B1", substrateRaw: "STO", substrateDisplay: "STO",
            substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [],
            numericTags: [:], numericDisplay: [:], updatedAt: baseDate
        )
    }

    private func run(isV2: Bool, registryURL: URL?, syncCalls: inout Int) -> Result<SaveLibrarySampleEditsUseCase.Output, AppError> {
        let base = sample
        let draft = LibrarySampleEditDraft(
            sampleId: "S1", batchId: "B1", baseUpdatedAt: baseDate, substrateTagsText: "",
            numericValues: [], metadataValues: []
        )
        let index = LibraryIndex(
            createdAt: baseDate, updatedAt: baseDate, registryInternalPath: nil, registrySourcePath: nil,
            batches: [], samples: [base]
        )
        var calls = 0
        let result = SaveLibrarySampleEditsUseCase().execute(
            input: .init(rootPath: "/tmp/spinlab-registry-writeback", draft: draft, baseSample: base, isV2Library: isV2),
            snapshotIndexFromFilesystem: { _ in index },
            applyDraft: { _, current in current },
            updateSample: { _, _ in },
            resolveRegistrySourceURL: { registryURL },
            syncRegistrySource: { _, _, _ in
                calls += 1
                return LibraryRegistrySourceSyncResult(
                    metadataWrittenCount: 0, metadataFailedCount: 0, manualLoggedCount: 0,
                    metadataLogSheetName: "", manualLogSheetName: "")
            }
        )
        syncCalls = calls
        return result
    }

    private func sha(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    private func syntheticSpreadsheet() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "synthetic-registry-\(UUID().uuidString).xlsx")
        try Data("synthetic spreadsheet bytes".utf8).write(to: url)
        return url
    }

    @Test("V2: editing a registry-origin sample leaves the spreadsheet untouched and reports no sync problem")
    func v2DoesNotTouchSpreadsheet() throws {
        let url = try syntheticSpreadsheet()
        defer { try? FileManager.default.removeItem(at: url) }
        let before = try sha(url)
        var calls = 0
        guard case let .success(output) = run(isV2: true, registryURL: url, syncCalls: &calls) else {
            Issue.record("Expected success")
            return
        }
        #expect(calls == 0)
        #expect(try sha(url) == before)
        #expect(output.syncIssue == nil)
        #expect(output.nonFatalError == nil)
        #expect(output.syncSummary == nil)
    }

    @Test("V2: no registry source at all gives no \"registry source not found\" message")
    func v2WithoutSourceIsQuiet() {
        var calls = 0
        guard case let .success(output) = run(isV2: true, registryURL: nil, syncCalls: &calls) else {
            Issue.record("Expected success")
            return
        }
        #expect(calls == 0)
        #expect(output.syncIssue == nil)
        #expect(output.nonFatalError == nil)
    }

    @Test("V1: a registry-origin sample is still synced to the spreadsheet")
    func v1StillSyncs() throws {
        let url = try syntheticSpreadsheet()
        defer { try? FileManager.default.removeItem(at: url) }
        var calls = 0
        guard case let .success(output) = run(isV2: false, registryURL: url, syncCalls: &calls) else {
            Issue.record("Expected success")
            return
        }
        #expect(calls == 1)
        #expect(output.syncSummary != nil)
    }

    @Test("V1: a missing registry source is still reported")
    func v1MissingSourceReported() {
        var calls = 0
        guard case let .success(output) = run(isV2: false, registryURL: nil, syncCalls: &calls) else {
            Issue.record("Expected success")
            return
        }
        #expect(output.syncIssue == .sourceMissing)
    }

    private func libraryRoot(v2: Bool) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "spinlab-reg-\(UUID().uuidString)")
        let fm = FileManager.default
        if v2 {
            try fm.createDirectory(at: root.appending(path: "records/batches"), withIntermediateDirectories: true)
            try fm.createDirectory(at: root.appending(path: "records/samples"), withIntermediateDirectories: true)
            try LibraryLayoutRouter.writeV2Marker(at: root)
        } else {
            try fm.createDirectory(at: root.appending(path: "batches"), withIntermediateDirectories: true)
        }
        return root
    }

    /// The Registry section's gate and the save path read the same store state, from the real Library root.
    @Test("Store reports V2 from the real Library root; Registry section follows it")
    @MainActor func storeLayoutDrivesVisibility() throws {
        let v2 = try libraryRoot(v2: true)
        let v1 = try libraryRoot(v2: false)
        defer { try? FileManager.default.removeItem(at: v2); try? FileManager.default.removeItem(at: v1) }
        let store = LibraryFeatureStore()
        store.librarySettings.rootPath = v2.path
        #expect(store.isV2LibraryLayout)
        #expect(!RegistryWorkspaceSectionView.isOffered(inV2Library: store.isV2LibraryLayout))
        store.librarySettings.rootPath = v1.path
        #expect(!store.isV2LibraryLayout)
        #expect(RegistryWorkspaceSectionView.isOffered(inV2Library: store.isV2LibraryLayout))
        store.librarySettings.rootPath = nil
        #expect(!store.isV2LibraryLayout)
    }

    /// The input the store hands the save use case carries the real Library layout.
    @Test("Store save input takes isV2Library from the Library root")
    @MainActor func storeSavePathUsesRealLayout() throws {
        for isV2 in [true, false] {
            let root = try libraryRoot(v2: isV2)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = LibraryFeatureStore()
            store.librarySettings.rootPath = root.path
            #expect(store.sampleEditSaveInput().isV2Library == isV2)
        }
    }
}
