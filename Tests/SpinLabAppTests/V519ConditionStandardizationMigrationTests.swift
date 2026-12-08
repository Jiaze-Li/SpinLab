import Foundation
import Testing
@testable import SpinLabApp

@Suite("V5.1.9 ConditionStandardization Migration")
struct V519ConditionStandardizationMigrationTests {

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()
    private let decoder = JSONDecoder()

    // MARK: - v6→v7 migration

    @Test("v7 migration preserves match rule order and $MATCH values")
    func v7MigrationPreservesMatchRuleOrderAndValues() throws {
        let v6JSON: [String: Any] = [
            "version": 6,
            "conditionDefinitions": [[
                "id": "temperature",
                "matches": [
                    ["match": ["type": "unit-suffix", "value": "K"], "value": "$MATCH"],
                    ["match": ["type": "unit-suffix", "value": "C"], "value": "$MATCH"],
                    ["match": ["type": "equals", "value": "RT"], "value": "RoomTemp"]
                ]
            ]]
        ]
        var warnings: [String] = []
        let result = try RulesBootstrapper.migrateMeasuringConditionV6ToV7IfNeeded(json: v6JSON, warnings: &warnings)
        #expect(result["version"] as? Int == 7)
        let matches = try migratedMatches(result)
        try #require(matches.count == 3)
        #expect(matches.map { ($0["match"] as? [String: Any])?["value"] as? String } == ["K", "C", "RT"])
        #expect(matches.map { $0["value"] as? String } == ["$MATCH", "$MATCH", "RoomTemp"])
    }

    @Test("v7 migration does not add identity transforms")
    func v7MigrationDoesNotAddIdentityTransforms() throws {
        let v6JSON: [String: Any] = [
            "version": 6,
            "conditionDefinitions": [[
                "id": "field",
                "matches": [["match": ["type": "unit-suffix", "value": "T"], "value": "$MATCH"]]
            ]]
        ]
        var warnings: [String] = []
        let result = try RulesBootstrapper.migrateMeasuringConditionV6ToV7IfNeeded(json: v6JSON, warnings: &warnings)
        let match = try #require(try migratedMatches(result).first)
        let transform = try #require(match["transform"], "migrated rows must carry the transform key")
        #expect(transform is NSNull, "transform must be null for non-configured rows after migration")
    }

    @Test("v7 migration is idempotent")
    func measuringConditionV7MigrationIsIdempotent() throws {
        let v6JSON: [String: Any] = [
            "version": 6,
            "conditionDefinitions": [[
                "id": "current",
                "matches": [["match": ["type": "unit-suffix", "value": "mA"], "value": "$MATCH"]]
            ]]
        ]
        let configuredV7JSON: [String: Any] = [
            "version": 7,
            "conditionDefinitions": [[
                "id": "current",
                "standardization": ["standardUnit": "mA", "precision": "0.1"],
                "matches": [["match": ["type": "unit-suffix", "value": "A"], "value": "$MATCH", "transform": "*1000"]]
            ]]
        ]
        var warnings: [String] = []

        let once = try RulesBootstrapper.migrateMeasuringConditionV6ToV7IfNeeded(json: v6JSON, warnings: &warnings)
        let twice = try RulesBootstrapper.migrateMeasuringConditionV6ToV7IfNeeded(json: once, warnings: &warnings)
        #expect(once["version"] as? Int == 7)
        #expect(NSDictionary(dictionary: twice) == NSDictionary(dictionary: once))

        let configured = try RulesBootstrapper.migrateMeasuringConditionV6ToV7IfNeeded(json: configuredV7JSON, warnings: &warnings)
        #expect(NSDictionary(dictionary: configured) == NSDictionary(dictionary: configuredV7JSON),
                "an already-v7 file keeps its configured standardization and transforms")
        #expect(warnings.isEmpty)
    }

    private func migratedMatches(_ json: [String: Any]) throws -> [[String: Any]] {
        let definitions = try #require(json["conditionDefinitions"] as? [[String: Any]])
        return try #require(definitions.first?["matches"] as? [[String: Any]])
    }

    @Test("v7 runtime decodes missing standardization as nil (does not crash)")
    func v7RuntimeDecodesMissingStandardizationAsNil() throws {
        let jsonData = """
        {
            "version": 7,
            "conditionDefinitions": [
                {
                    "id": "temperature",
                    "matches": [
                        {"match": {"type": "unit-suffix", "value": "K"}, "value": "$MATCH"}
                    ]
                }
            ]
        }
        """.data(using: .utf8)!

        struct V7Stub: Decodable {
            var version: Int
            var conditionDefinitions: [FilenameRuleSet.ConditionDefinition]
        }
        let decoded = try decoder.decode(V7Stub.self, from: jsonData)
        #expect(decoded.version == 7)
        let def = decoded.conditionDefinitions.first
        #expect(def?.standardization == nil, "missing standardization decodes as nil, not crash")
        #expect(def?.matches.count == 1)
    }

    // MARK: - Draft round-trip

    @Test("v7 draft round-trip preserves standardization and transforms")
    func v7DraftRoundTripPreservesStandardizationAndTransforms() throws {
        let original = MeasuringConditionFileDraft(
            version: 7,
            conditionDefinitions: [
                .init(
                    id: "current",
                    displayName: "Current",
                    standardization: RulesPanelConditionStandardization(standardUnit: "mA", precision: "0.1"),
                    matches: [
                        RulesPanelMapRule(match: .init(type: "unit-suffix", value: "mA"), value: "$MATCH", transform: nil),
                        RulesPanelMapRule(match: .init(type: "unit-suffix", value: "A"), value: "$MATCH", transform: "*1000")
                    ]
                )
            ]
        )
        let data = try encoder.encode(original)
        let decoded = try decoder.decode(MeasuringConditionFileDraft.self, from: data)
        let reencoded = try encoder.encode(decoded)

        #expect(data == reencoded, "encode→decode→encode must be byte-stable")
        let def = decoded.conditionDefinitions.first
        #expect(def?.standardization.standardUnit == "mA")
        #expect(def?.standardization.precision == "0.1")
        #expect(def?.matches[0].transform == nil)
        #expect(def?.matches[1].transform == "*1000")
    }
}
