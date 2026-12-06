import Testing
import Foundation
@testable import SpinLabApp

// MARK: - Mock

private final class MockRuleLoader: @unchecked Sendable, RuleProviding {
    enum Call: Equatable { case reloadCached, bumpRuleSetVersion }
    private(set) var calls: [Call] = []

    @discardableResult func reloadCached() -> RuleLoader.LoadResult {
        calls.append(.reloadCached)
        return RuleLoader().loadFromBundleOnly()
    }

    @discardableResult func bumpRuleSetVersion() -> Result<Int, Error> {
        calls.append(.bumpRuleSetVersion)
        return .success(1)
    }
}

// MARK: - Tests

@Suite("V5.1.14 Rules Live Reload Order")
struct V5114RulesLiveReloadOrderTests {

    // INV-1: save → cache update → version bump → onRulesSaved in this exact order
    @Test("INV-1: reloadCached fires before bumpRuleSetVersion fires before onRulesSaved")
    @MainActor
    func saveCompletionOrder() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SL-reload-order-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = RulesConfigPaths(configDirectoryURL: dir)
        try writeMinimalRulesBook(to: paths)

        let mock = MockRuleLoader()
        var callsAtOnRulesSaved: [MockRuleLoader.Call]?
        let store = RulesManagementStore(
            onRulesSaved: { callsAtOnRulesSaved = mock.calls },
            rulesBookPaths: paths,
            ruleLoader: mock
        )
        store.present()
        var draft = try #require(store.importFiltersDraft)
        draft.config.supportedFileExtensions.append("xyz")
        store.updateImportFilters(draft)
        store.selectSection(.importFilters)

        guard case .saved = store.saveCurrent() else {
            Issue.record("expected .saved"); return
        }
        #expect(callsAtOnRulesSaved == [.reloadCached, .bumpRuleSetVersion])
    }
}
