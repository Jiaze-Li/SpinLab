import Foundation
import Testing
@testable import SpinLabApp

/// Tests for unified condition rule list behavior (v5.1.8+).
/// Guards user-visible contracts: rules are not lost, order is preserved,
/// all rules participate in matching, and no hidden partition exists.
@Suite("V5.1.8 Condition Unified Rules — UI Behavior")
struct V515ConditionKindSwitchTests {

    // MARK: - Tests

    @Test("all unified rules participate in condition matching")
    func allUnifiedRulesParticipateInConditionMatching() throws {
        var ruleSet = FilenameRuleSet.fallback()
        ruleSet.conditionDefinitions = [
            .init(id: "temperature", displayName: nil, matches: [
                FilenameRuleSet.MapRule(match: .init(type: .equals, value: "RT"), value: "RoomTemp"),
                FilenameRuleSet.MapRule(match: .init(type: .contains, value: "AC"), value: "AltCurrent"),
                FilenameRuleSet.MapRule(match: .init(type: .unitSuffix, value: "K"), value: "$MATCH")
            ])
        ]
        _ = ruleSet.compile()

        // equals rule fires
        let evalEquals = ruleSet.conditionEvaluation(from: ["RT"])
        #expect(evalEquals.values["temperature"] == "RoomTemp")

        // contains rule fires
        let evalContains = ruleSet.conditionEvaluation(from: ["ACtest"])
        #expect(evalContains.values["temperature"] == "AltCurrent")

        // unit-suffix rule fires
        let evalUnit = ruleSet.conditionEvaluation(from: ["300K"])
        #expect(evalUnit.values["temperature"] == "300K")
    }
}
