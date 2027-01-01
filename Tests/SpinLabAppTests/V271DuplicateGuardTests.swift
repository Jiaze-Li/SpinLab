import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

@Suite("V2.7.1 Duplicate Guard")
struct V271DuplicateGuardTests {
    @Test("a path is accepted once, however it is spelled, and never when excluded")
    func pathRules() {
        var guarder = DuplicateGuard(excludedOriginalPaths: ["/tmp/c/PN30_RT.dat"])
        let accepted = ["/tmp/a/PN20_RT.dat", "/tmp/a/../a/PN20_RT.dat", "/tmp/c/PN30_RT.dat"]
            .map { guarder.accepts(originalPath: $0) }
        #expect(accepted == [true, false, false])
    }

    @Test("a name alone never proves two measurements are duplicates")
    func fileNameRules() {
        var guarder = DuplicateGuard()
        let accepted = ["/tmp/a/PN20_RT.dat", "/tmp/b/pn20_rt.dat", "/tmp/b/DONE.dat", "/tmp/b/PN21_RT.dat"]
            .map { guarder.accepts(originalPath: $0) }
        #expect(accepted == [true, true, true, true])
    }

    /// The import itself compares content: a renamed copy, and a file already in the Library, stay out.
    @MainActor
    @Test("an import leaves out renamed copies and content the Library already has")
    func importDeduplicatesByContent() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spinlab-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ name: String, _ text: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            return url
        }
        _ = try write("PN20_RT.dat", "same content")
        _ = try write("PN20_RT_copy.dat", "same content")
        let archived = try write("PN30_RT.dat", "already in the Library")
        _ = try write("PN40_RT.dat", "unique content")
        _ = try write("blank.dat", "")
        _ = try write("empty.dat", "")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("repeat"), withIntermediateDirectories: true)
        _ = try write("repeat/PN40_RT.dat", "independent reading")
        let filter = InboxImportFilterService()
        let archivedFingerprint = try #require(filter.contentFingerprint(for: archived))

        let store = InboxFeatureStore(
            inboxRepository: InboxRepository(persistence: LocalPersistenceStub(pendingImports: [])),
            routingCapabilities: .live,
            ruleRuntime: DefaultRuleRuntimeCapability(ruleProvider: FixedRules.bundled)
        )
        let pipeline = withBundledRules { provider in
            SpinLabImportPipeline(
                workflowExtension: AMRPHEWorkflowExtension(),
                metadataExtension: AMRPHEMetadataExtension(ruleProvider: provider),
                ruleProvider: provider
            )
        }
        var imported: [SpinLabDomain.PendingImport] = []
        store.startImportFiles(
            from: [root], inboxImportFilter: filter, importPipeline: pipeline,
            excludedOriginalFilePaths: [], excludedContentFingerprints: [archivedFingerprint.uppercased()],
            onCompleted: { imported = $0 }
        )
        #expect(store.importProgressState.totalCount == 7)
        #expect(await MainActorPolling.wait(polls: 1_500, interval: .milliseconds(20)) { !store.importProgressState.isRunning })
        #expect(store.incompleteInputs.count == 2)
        #expect(imported.map(\.fileName) == ["PN20_RT.dat", "PN40_RT.dat", "PN40_RT.dat"])
    }
}
