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
        #expect(guarder.accepts(originalPath: "/tmp/a/PN20_RT.dat"))
        #expect(!guarder.accepts(originalPath: "/tmp/a/../a/PN20_RT.dat"))
        #expect(!guarder.accepts(originalPath: "/tmp/c/PN30_RT.dat"))
    }

    @Test("a file name is accepted once, ignoring case, and never when excluded")
    func fileNameRules() {
        var guarder = DuplicateGuard(excludedFileNames: ["Done.dat"])
        #expect(guarder.accepts(originalPath: "/tmp/a/PN20_RT.dat"))
        #expect(!guarder.accepts(originalPath: "/tmp/b/pn20_rt.dat"))
        #expect(!guarder.accepts(originalPath: "/tmp/b/DONE.dat"))
        #expect(guarder.accepts(originalPath: "/tmp/b/PN21_RT.dat"))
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
            excludedFileNames: [], onCompleted: { imported = $0 }
        )
        #expect(store.importProgressState.totalCount == 4)
        #expect(await MainActorPolling.wait(polls: 1_500, interval: .milliseconds(20)) { !store.importProgressState.isRunning })
        #expect(imported.map(\.fileName) == ["PN20_RT.dat", "PN40_RT.dat"])
    }
}
