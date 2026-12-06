import Foundation
import Testing
@testable import SpinLabApp

@Suite("V5.1.9 ConditionStandardization Recompute", .rulesGlobalState)
struct V519ConditionStandardizationRecomputeTests {

    // MARK: - Recompute pipeline smoke

    @Test("RuleLoader.bumpRuleSetVersion increments the rule-set version (stale-banner trigger)")
    func bumpRuleSetVersionIncrements() throws {
        // Verify that RuleLoader.shared.bumpRuleSetVersion() increments version.
        let before = RuleLoader.shared.load().ruleSetVersion
        guard case .success(let bumped) = RuleLoader.shared.bumpRuleSetVersion() else {
            Issue.record("bumpRuleSetVersion returned failure")
            return
        }
        #expect(bumped > before, "bumpRuleSetVersion must increment version for stale-banner trigger")
    }

}
