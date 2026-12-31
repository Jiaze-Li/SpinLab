import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

@Suite("V6.29 RulesBook Single Source, v3->v4 Migration & Conversion Safety Gate", .serialized, .rulesGlobalState)
struct V629RulesBookSingleSourceTests {

    @Test("workflow.json v3->v4 migration merges declaredInputs/sharedInputs, preserves user content, and reports unmapped custom workflows")
    func workflowV3ToV4MigrationPreservesUserContentAndReportsCustom() throws {
        let v3: [String: Any] = [
            "version": 3,
            "measurementTagRules": [
                ["match": ["type": "equals", "value": "CUSTOMTAG"], "value": "CustomTag"]
            ],
            "workflows": [
                [
                    "id": "3w",
                    "displayName": "My 3w",
                    "conditionFieldIDs": ["device", "temperature"],
                    "matchRules": [["type": "equals", "value": "3w"]]
                ],
                [
                    "id": "custom_kerr",
                    "displayName": "Kerr",
                    "conditionFieldIDs": ["device"],
                    "matchRules": [["type": "equals", "value": "kerr"]]
                ]
            ]
        ]

        var warnings: [String] = []
        let result = try WorkflowRulesMigration.migrateV3ToV4IfNeeded(json: v3, warnings: &warnings)

        #expect(result.migrated["version"] as? Int == 4)
        #expect(result.migrated["sharedInputs"] != nil)

        let tagRules = try #require(result.migrated["measurementTagRules"] as? [[String: Any]])
        #expect(tagRules.count == 1)
        #expect(tagRules.first?["value"] as? String == "CustomTag")

        let workflows = try #require(result.migrated["workflows"] as? [[String: Any]])
        let byID = Dictionary(uniqueKeysWithValues: workflows.compactMap { wf -> (String, [String: Any])? in
            guard let id = wf["id"] as? String else { return nil }
            return (id, wf)
        })

        let w3 = try #require(byID["3w"])
        #expect(w3["displayName"] as? String == "My 3w")
        #expect(w3["conditionFieldIDs"] == nil)
        let w3Inputs = try #require(w3["inputs"] as? [[String: Any]])
        #expect(w3Inputs.contains { ($0["id"] as? String) == "temperature" })
        #expect((w3["usesSharedInputs"] as? [String]) == ["device"])

        let custom = try #require(byID["custom_kerr"])
        #expect(custom["displayName"] as? String == "Kerr")
        #expect(custom["conditionFieldIDs"] == nil)
        #expect((custom["inputs"] as? [[String: Any]])?.isEmpty == true)
        #expect(warnings.contains { $0.contains("custom_kerr") })
    }

    @Test("RulesBootstrapper migrates v3 workflow.json to v4 with backup even when migration_state was at v7")
    func bootstrapperMigratesV3WorkflowWhenStateWasV7() throws {
        try withTempRulesDirectory(prefix: "SL-v3v4-boot") { dir, paths in
            seedBundledRulesForTest(at: paths)
            let v3Workflow = """
            {
              "measurementTagRules": [],
              "version": 3,
              "workflows": [
                {
                  "conditionFieldIDs": ["device", "temperature"],
                  "displayName": "3w",
                  "id": "3w",
                  "matchRules": [{"type": "equals", "value": "3w"}]
                }
              ]
            }
            """
            try Data(v3Workflow.utf8).write(to: paths.workflowURL)
            try Data("{\"version\":7}".utf8).write(to: dir.appendingPathComponent("measuring_condition.json"))

            let internalPaths = AppInternalPaths(appSupportDirectoryURL: dir)
            let staleState = "{\"rules_schema_version\":7}"
            try Data(staleState.utf8).write(to: internalPaths.migrationStateURL)

            RulesBootstrapper.migrateRulesBookIfNeeded(paths: paths, internalPaths: internalPaths)

            let migratedObj = try #require(
                JSONSerialization.jsonObject(with: Data(contentsOf: paths.workflowURL)) as? [String: Any]
            )
            #expect(migratedObj["version"] as? Int == 4)
            #expect(migratedObj["sharedInputs"] != nil)

            let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path)
                .filter { $0.hasPrefix(".backup-") }
            #expect(!backups.isEmpty)
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("measuring_condition.json").path))
        }
    }

    @Test("workflow.json v3->v4 migration rejects missing or non-integer version")
    func workflowMigrationRejectsMalformedVersion() throws {
        var warnings: [String] = []
        #expect(throws: Error.self) {
            _ = try WorkflowRulesMigration.migrateV3ToV4IfNeeded(json: ["workflows": []], warnings: &warnings)
        }
        #expect(throws: Error.self) {
            _ = try WorkflowRulesMigration.migrateV3ToV4IfNeeded(json: ["version": "3", "workflows": []], warnings: &warnings)
        }
        #expect(throws: Error.self) {
            _ = try WorkflowRulesMigration.migrateV3ToV4IfNeeded(json: ["version": true, "workflows": []], warnings: &warnings)
        }
    }

    @Test("XY workflow resolves T_ instrumentLabel temperature first and falls back to K/C filenameToken")
    func xyTemperaturePriorityFallback() throws {
        let ruleSet = loadSeededRulesForTest().ruleSet
        let xyInputs = ruleSet.declaredInputs(forWorkflowID: "XY")
        let tempSources = xyInputs.filter { $0.id == "temperature" }.map(\.source)
        #expect(tempSources == [.instrumentLabel, .filenameToken])

        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let withLabel = parser.parse(from: URL(fileURLWithPath: "/tmp/XY_90shift_80K_T_50.004 K.lvm"))
        #expect(withLabel.typedConditions["temperature"] == .quantity(50.004, unit: "K"))

        let legacyLVM = parser.parse(from: URL(fileURLWithPath: "/tmp/XY/wafer_Rxx_Rxy_8T_1mA_170K_20260123144931.lvm"))
        #expect(legacyLVM.typedConditions["temperature"] == .quantity(170, unit: "K"))
    }
}
