import Foundation
import Testing
@testable import SpinLabApp

@Suite("V5.1.8 Condition Unified Rules — Migration")
struct V518ConditionUnifiedRulesMigrationTests {

    // MARK: - Helpers

    private func runMigration(json: [String: Any]) throws -> [String: Any] {
        var warnings: [String] = []
        return try RulesBootstrapper.migrateMeasuringConditionV5ToV6IfNeeded(json: json, warnings: &warnings)
    }

    private func runMigrationWithWarnings(json: [String: Any]) throws -> (result: [String: Any], warnings: [String]) {
        var warnings: [String] = []
        let result = try RulesBootstrapper.migrateMeasuringConditionV5ToV6IfNeeded(json: json, warnings: &warnings)
        return (result, warnings)
    }

    // MARK: - Tests

    @Test("mixed fixture v4→v6: unit_suffix and token_map both become unified matches")
    func measuringConditionV5MixedFixtureMigratesToV6UnifiedMapRules() throws {
        let input: [String: Any] = [
            "version": 4,
            "conditionDefinitions": [
                [
                    "id": "temperature",
                    "displayName": "Temperature",
                    "kind": "unit_suffix",
                    "matches": [
                        ["type": "unit-suffix", "value": "K"],
                        ["type": "unit-suffix", "value": "C"]
                    ]
                ],
                [
                    "id": "device",
                    "displayName": "Device",
                    "kind": "token_map",
                    "matches": [
                        ["match": ["type": "equals", "value": "wafer"], "value": "wafer"]
                    ]
                ]
            ]
        ]
        let result = try runMigration(json: input)
        #expect((result["version"] as? Int) == 6)
        let defs = result["conditionDefinitions"] as? [[String: Any]] ?? []
        #expect(defs.count == 2)
        for def in defs {
            #expect(def["kind"] == nil, "kind must be absent in v6")
            let matches = def["matches"] as? [[String: Any]] ?? []
            #expect(!matches.isEmpty)
            for rule in matches {
                #expect(rule["match"] is [String: Any], "all rules must be MapRule shape {match, value}")
                #expect(rule["value"] is String, "all rules must have output value")
            }
        }
    }

    @Test("unit_suffix equals/contains rows migrate with $MATCH output")
    func unitSuffixEqualsContainsRowsMigrateWithMatchSentinel() throws {
        let input: [String: Any] = [
            "version": 4,
            "conditionDefinitions": [[
                "id": "current",
                "kind": "unit_suffix",
                "matches": [
                    ["type": "unit-suffix", "value": "mA"],
                    ["type": "equals", "value": "DC"],
                    ["type": "contains", "value": "AC"]
                ]
            ]]
        ]
        let result = try runMigration(json: input)
        let defs = result["conditionDefinitions"] as? [[String: Any]] ?? []
        let matches = defs.first?["matches"] as? [[String: Any]] ?? []
        #expect(matches.count == 3)
        for rule in matches {
            #expect((rule["value"] as? String) == "$MATCH",
                    "all unit_suffix rows must get $MATCH output regardless of op")
        }
    }

    @Test("hidden unit-suffix rows under token_map are carried at original position")
    func hiddenUnitSuffixRowsUnderTokenMapAreCarriedAtOriginalPosition() throws {
        let input: [String: Any] = [
            "version": 4,
            "conditionDefinitions": [[
                "id": "device",
                "kind": "token_map",
                "matches": [
                    ["match": ["type": "equals", "value": "wafer"], "value": "wafer"],
                    ["match": ["type": "unit-suffix", "value": "K"], "value": "$MATCH"],
                    ["match": ["type": "equals", "value": "chip"], "value": "chip"]
                ]
            ]]
        ]
        let result = try runMigration(json: input)
        let defs = result["conditionDefinitions"] as? [[String: Any]] ?? []
        let matches = defs.first?["matches"] as? [[String: Any]] ?? []
        #expect(matches.count == 3, "all rows including hidden unit-suffix must be preserved")
        let secondMatch = matches[1]["match"] as? [String: Any]
        #expect((secondMatch?["type"] as? String) == "unit-suffix",
                "unit-suffix row must stay at position 1")
    }

    @Test("unit-suffix rows with non-$MATCH output are rewritten and warned")
    func unitSuffixRowsWithNonMatchOutputAreRewrittenAndWarned() throws {
        let input: [String: Any] = [
            "version": 4,
            "conditionDefinitions": [[
                "id": "field",
                "kind": "token_map",
                "matches": [
                    ["match": ["type": "unit-suffix", "value": "T"], "value": "Tesla"]
                ]
            ]]
        ]
        let (result, warnings) = try runMigrationWithWarnings(json: input)
        let defs = result["conditionDefinitions"] as? [[String: Any]] ?? []
        let matches = defs.first?["matches"] as? [[String: Any]] ?? []
        #expect((matches.first?["value"] as? String) == "$MATCH",
                "unit-suffix row output must be rewritten to $MATCH")
        #expect(warnings.contains(where: { $0.contains("field") && $0.contains("Tesla") }),
                "warning must mention condition id and old value")
    }

    @Test("v6 migration is idempotent")
    func measuringConditionV6MigrationIsIdempotent() throws {
        let input: [String: Any] = [
            "version": 6,
            "conditionDefinitions": [[
                "id": "temperature",
                "displayName": "Temperature",
                "matches": [
                    ["match": ["type": "unit-suffix", "value": "K"], "value": "$MATCH"]
                ]
            ]]
        ]
        let (first, warnings1) = try runMigrationWithWarnings(json: input)
        let (second, warnings2) = try runMigrationWithWarnings(json: first)
        #expect((first["version"] as? Int) == 6)
        #expect((second["version"] as? Int) == 6)
        #expect(warnings1.isEmpty, "no warnings on already-v6 input")
        #expect(warnings2.isEmpty, "no warnings on second pass")
        let defs1 = first["conditionDefinitions"] as? [[String: Any]] ?? []
        let defs2 = second["conditionDefinitions"] as? [[String: Any]] ?? []
        #expect(defs1.count == defs2.count)
    }

    @Test("state=6 but measuring file version<6 still triggers migration")
    func stateVersionSixDoesNotSkipMeasuringConditionVersionBelowSix() throws {
        let measuringV4: [String: Any] = [
            "version": 4,
            "conditionDefinitions": [[
                "id": "temperature",
                "kind": "unit_suffix",
                "matches": [["type": "unit-suffix", "value": "K"]]
            ]]
        ]
        let result = try runMigration(json: measuringV4)
        #expect((result["version"] as? Int) == 6,
                "v4 input must be migrated to v6 regardless of what state file says")
        let defs = result["conditionDefinitions"] as? [[String: Any]] ?? []
        #expect(defs.first?["kind"] == nil, "kind must be absent after migration")
    }
}
