import Testing
import Foundation
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

// MARK: - Fakes

private final class MockRuleLoader: @unchecked Sendable, RuleProviding {
    enum Call: Equatable { case reloadCached, bumpRuleSetVersion }
    private(set) var calls: [Call] = []

    @discardableResult func reloadCached() -> RuleLoader.LoadResult {
        calls.append(.reloadCached)
        return loadSeededRulesForTest()
    }

    @discardableResult func bumpRuleSetVersion() -> Result<Int, Error> {
        calls.append(.bumpRuleSetVersion)
        return .success(1)
    }
}

// MARK: - Tests

@Suite("V5.1.14 Shared Singleton Absence (INV-16)", .serialized, .rulesGlobalState)
@MainActor
struct V5114SharedSingletonAbsenceTests {

    // INV-16a: RulesManagementStore save chain routes through injected RuleProviding
    @Test("INV-16a: RulesManagementStore persist calls injected ruleLoader, not RuleLoader.shared directly")
    func rulesSaveChainUsesInjectedLoader() throws {
        try withTempRulesBook(prefix: "SL-inv16") { paths, _ in
            let mockLoader = MockRuleLoader()
            let store = RulesManagementStore(rulesBookPaths: paths, ruleLoader: mockLoader)
            store.present()

            let outcome = store.saveCurrent()
            guard case .saved = outcome else {
                Issue.record("save must succeed before injected-loader calls can be verified: \(outcome)")
                return
            }

            #expect(mockLoader.calls.contains(.reloadCached),
                    "injected ruleLoader must receive reloadCached() after save")
            #expect(mockLoader.calls.contains(.bumpRuleSetVersion),
                    "injected ruleLoader must receive bumpRuleSetVersion() after save")
        }
    }
}
