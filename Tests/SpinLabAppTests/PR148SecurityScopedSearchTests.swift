import Testing
import Foundation
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

// The Library bookmark callback must contain the actual catalog read.
private final class FakeRootAccess: LibraryRootAccessCapability {
    private(set) var withAccessCallCount = 0
    var scopedRoot: URL?
    var stubbedStatus: LibraryRootAccessStatus?

    func resolveRootURL(settings: LibrarySettings, sandboxed: Bool) -> LibraryRootAccessStatus {
        stubbedStatus ?? .available(rootURL: URL(fileURLWithPath: settings.rootPath ?? "", isDirectory: true))
    }

    func withAccess<T>(settings: LibrarySettings, sandboxed: Bool, _ body: (URL) throws -> T) rethrows -> T {
        withAccessCallCount += 1
        let rootURL = URL(fileURLWithPath: settings.rootPath ?? "", isDirectory: true)
        return try body(scopedRoot ?? rootURL)
    }
}

@Suite("PR #148 Security-Scoped Search")
struct PR148SecurityScopedSearchTests {
    private func makeTempDir() throws -> URL {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pr148-scoped-search-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return tmp
    }

    @Test("Search reads the Dataset catalog through the scoped URL")
    func catalogReadOccursWithinScopedAccess() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let e = try WP3CatalogTests.makeEnv()
        defer { try? FileManager.default.removeItem(at: e.s.root) }
        let first = try WP3CatalogTests.store(e, uid: e.s.uidA)
        _ = try WP3CatalogTests.store(e, uid: e.s.uidB, name: "other.dat", conditions: ["temperature": "90K"])

        let access = FakeRootAccess()
        // Only the scoped URL contains a Library. A catalog read before or after it would miss both.
        access.scopedRoot = e.s.root
        func search(_ text: String) throws -> [String] {
            try SearchWorkflowMeasurementsUseCase().execute(
                query: WorkflowSearchQuery(rawText: text), libraryRootURL: tmp, rootAccess: access
            ).map(\.id)
        }
        #expect(try search("AHE PN50 10K") == first.datasetIDs)
        #expect(access.withAccessCallCount == 1)
        #expect(try search("P").isEmpty)
        #expect(try search("PN50").count == 2)
        _ = try e.s.store.moveSampleToTrash(sample: e.s.sampleA, rootURL: e.s.root)
        #expect(try search("AHE 10K").isEmpty)
    }

    @Test("A retired Library cannot silently look like a successful empty search")
    func rejectsLegacyLibrary() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp.appending(path: "batches"), withIntermediateDirectories: false)
        #expect(throws: LibraryLayoutError.self) {
            try SearchWorkflowMeasurementsUseCase().execute(
                query: WorkflowSearchQuery(rawText: ""), libraryRootURL: tmp, rootAccess: FakeRootAccess()
            )
        }
    }

    @Test("missing bookmark still throws before any scoped access is attempted")
    func missingBookmarkStillThrows() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fakeRoot = FakeRootAccess()
        fakeRoot.stubbedStatus = .missingBookmark

        let settings = LibrarySettings(
            rootPath: tmp.path,
            rootBookmarkData: nil,
            backupPath: nil,
            backupLastSyncedAt: nil,
            allowedBatchPrefixes: [],
            lastRefreshAt: nil
        )

        let useCase = SearchWorkflowMeasurementsUseCase()
        #expect(throws: AppError.self) {
            _ = try useCase.execute(
                query: WorkflowSearchQuery(rawText: ""),
                settings: settings,
                libraryRootURL: tmp,
                rootAccess: fakeRoot
            )
        }
        #expect(fakeRoot.withAccessCallCount == 0, "must not attempt scoped access when the bookmark is missing")
    }

    @Test("stale bookmark still throws before any scoped access is attempted")
    func staleBookmarkStillThrows() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fakeRoot = FakeRootAccess()
        fakeRoot.stubbedStatus = .staleBookmark(rootURL: tmp)

        let settings = LibrarySettings(
            rootPath: tmp.path,
            rootBookmarkData: nil,
            backupPath: nil,
            backupLastSyncedAt: nil,
            allowedBatchPrefixes: [],
            lastRefreshAt: nil
        )

        let useCase = SearchWorkflowMeasurementsUseCase()
        #expect(throws: AppError.self) {
            _ = try useCase.execute(
                query: WorkflowSearchQuery(rawText: ""),
                settings: settings,
                libraryRootURL: tmp,
                rootAccess: fakeRoot
            )
        }
        #expect(fakeRoot.withAccessCallCount == 0, "must not attempt scoped access when the bookmark is stale")
    }
}
