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

    @Test("SidecarConditionConversion blocks and preserves measuring_condition.json if workflow.json is v3")
    func conversionBlocksWhenWorkflowIsV3() throws {
        try withTempRulesDirectory(prefix: "SL-v3-block") { dir, paths in
            seedBundledRulesForTest(at: paths)
            let v3Workflow = """
            {"version":3,"workflows":[{"id":"3w","displayName":"3w","conditionFieldIDs":["device"],"matchRules":[]}],"measurementTagRules":[]}
            """
            try Data(v3Workflow.utf8).write(to: paths.workflowURL)
            let legacyURL = dir.appendingPathComponent("measuring_condition.json")
            try Data("{\"version\":7}".utf8).write(to: legacyURL)

            let libRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SL-lib-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: libRoot) }

            let ruleSet = loadSeededRulesForTest().ruleSet
            let conversion = SidecarConditionConversion(
                rootURL: libRoot,
                ruleSet: ruleSet,
                rulesConfigDirectoryURL: dir,
                internalPaths: AppInternalPaths(appSupportDirectoryURL: dir)
            )

            let summary = try conversion.previewSummary()
            #expect(summary?.blockingReason != nil)

            try conversion.runIfNeeded()
            #expect(FileManager.default.fileExists(atPath: legacyURL.path))
            #expect(!FileManager.default.fileExists(atPath: libRoot.appendingPathComponent(SidecarConditionConversion.completionRelativePath).path))
        }
    }

    @Test("previewSummary separates renamed, value-changed, and by-design retired quantities with zero unexpected losses")
    func previewSummaryClassifiesTransitions() throws {
        try withTempRulesDirectory(prefix: "SL-summary") { dir, paths in
            seedBundledRulesForTest(at: paths)
            let internalPaths = AppInternalPaths(appSupportDirectoryURL: dir)
            let ruleSet = RuleLoader().load(from: paths, internalPaths: internalPaths).ruleSet

            let libRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SL-lib-sum-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: libRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: libRoot) }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601

            func writeSidecar(_ rel: String, wf: String, conditions: [String: SourcedValue], sourcePath: String) throws {
                let url = libRoot.appendingPathComponent(rel)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let sidecar = SpinLabFileSidecar(
                    workflow: wf,
                    workflowDisplayName: wf,
                    channels: [],
                    sourceFilePath: sourcePath,
                    appliedAt: Date(),
                    ruleSnapshot: SidecarRuleSnapshot(
                        ruleSetVersion: 1,
                        ruleSetFingerprint: "v1:test",
                        appliedAt: Date(),
                        fields: SidecarRuleFields(sampleID: nil, conditions: conditions, substrateTags: [])
                    )
                )
                try encoder.encode(sidecar).write(to: url)
            }

            try writeSidecar(
                "batches/PN/PN104/samples/PN104||STO|111/measurements/3w/20260812_PN104_111_60deg_3w_Iac_0.001000 A_T_90.001 K.lvm.spinlab.json",
                wf: "3w",
                conditions: [
                    "device": SourcedValue(value: "60deg", source: "old"),
                    "temperature": SourcedValue(value: "90K", source: "old"),
                    "current": SourcedValue(value: "1mA", source: "old")
                ],
                sourcePath: "/tmp/20260812_PN104_111_60deg_3w_Iac_0.001000 A_T_90.001 K.lvm"
            )
            try writeSidecar(
                "batches/PN/PN57/samples/PN57||STO|111/measurements/XY/XY_90shift_170K_PN57_wafer_8T_1mA.dat.spinlab.json",
                wf: "XY",
                conditions: [
                    "device": SourcedValue(value: "wafer", source: "old"),
                    "shift": SourcedValue(value: "90shift", source: "old"),
                    "temperature": SourcedValue(value: "170K", source: "old"),
                    "field": SourcedValue(value: "8T", source: "old"),
                    "current": SourcedValue(value: "1mA", source: "old")
                ],
                sourcePath: "/tmp/XY_90shift_170K_PN57_wafer_8T_1mA.dat"
            )

            let conversion = SidecarConditionConversion(
                rootURL: libRoot,
                ruleSet: ruleSet,
                rulesConfigDirectoryURL: dir,
                internalPaths: internalPaths
            )
            let summary = try #require(try conversion.previewSummary())

            #expect(summary.totalSidecars == 2)
            #expect(summary.willChangeCount == 2)
            #expect(summary.hasUnexpectedLoss == false)
            #expect(summary.renamedQuantities.contains { $0.workflowID == "XY" && $0.quantity == "shift → phiOffset" && $0.fileCount == 1 })
            #expect(summary.valueChangedQuantities.contains { $0.workflowID == "3w" && $0.quantity == "temperature" && $0.fileCount == 1 })
            #expect(summary.byDesignRetiredQuantities.contains { $0.workflowID == "3w" && $0.quantity == "current" && $0.fileCount == 1 })
            #expect(summary.valueChangedQuantities.contains { $0.workflowID == "XY" && $0.quantity == "temperature" && $0.fileCount == 1 })
            #expect(summary.byDesignRetiredQuantities.contains { $0.workflowID == "XY" && $0.quantity == "field" && $0.fileCount == 1 })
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

    @Test("confirmConditionConversion refuses stale plan when Rules Book directory changed after preview")
    func confirmRefusesStalePlanWhenRulesBookChanged() throws {
        let savedPaths = RuleLoader.currentBookPaths
        let savedInternal = RuleLoader.currentInternalPaths
        defer { RuleLoader.configure(bookPaths: savedPaths, internalPaths: savedInternal) }

        let seeded1 = makeSeededRulesTempDirectory(prefix: "SL-gate-1")
        let seeded2 = makeSeededRulesTempDirectory(prefix: "SL-gate-2")
        defer {
            try? FileManager.default.removeItem(at: seeded1.directoryURL)
            try? FileManager.default.removeItem(at: seeded2.directoryURL)
        }

        RuleLoader.configure(bookPaths: seeded1.paths, internalPaths: AppInternalPaths(appSupportDirectoryURL: seeded1.directoryURL))
        let ruleSet1 = RuleLoader.shared.reloadCached().ruleSet
        let summary = SidecarConditionConversionSummary(
            totalSidecars: 1,
            willChangeCount: 1,
            unchangedCount: 0,
            corruptCount: 0,
            staleOverridesClearedCount: 0,
            staleOverrideSidecarCount: 0,
            preservedOverrideNoticeCount: 0,
            renamedQuantities: [],
            valueChangedQuantities: [],
            byDesignRetiredQuantities: [],
            unexpectedLossQuantities: [],
            unexpectedLossExamples: [],
            blockingReason: nil
        )
        let plan = PendingConditionConversionPlan(
            rootURL: seeded1.directoryURL,
            ruleSet: ruleSet1,
            rulesConfigDirectoryURL: seeded1.directoryURL,
            summary: summary
        )

        RuleLoader.configure(bookPaths: seeded2.paths, internalPaths: AppInternalPaths(appSupportDirectoryURL: seeded2.directoryURL))
        let err = LibraryOpenTasks.confirmConditionConversion(plan: plan)
        #expect(err != nil)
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

    @Test("LibraryOpenTasks surfaces pendingConditionConversion with blockingReason when workflow.json is v3")
    func libraryOpenTasksSurfacesBlockedPlan() throws {
        let savedPaths = RuleLoader.currentBookPaths
        let savedInternal = RuleLoader.currentInternalPaths
        defer { RuleLoader.configure(bookPaths: savedPaths, internalPaths: savedInternal) }

        try withTempRulesDirectory(prefix: "SL-open-blocked") { dir, paths in
            seedBundledRulesForTest(at: paths)
            let v3Workflow = """
            {"version":3,"workflows":[{"id":"3w","displayName":"3w","conditionFieldIDs":["device"],"matchRules":[]}],"measurementTagRules":[]}
            """
            try Data(v3Workflow.utf8).write(to: paths.workflowURL)
            let internalPaths = AppInternalPaths(appSupportDirectoryURL: dir)
            RuleLoader.configure(bookPaths: paths, internalPaths: internalPaths)
            _ = RuleLoader.shared.reloadCached()

            let libRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SL-lib-open-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: libRoot.appendingPathComponent("batches"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: libRoot) }

            let outcome = LibraryOpenTasks(libraryStore: LibraryStore()).run(rootURL: libRoot)
            #expect(outcome.errorMessage != nil)
            #expect(outcome.pendingConditionConversion != nil)
            #expect(outcome.pendingConditionConversion?.summary.blockingReason != nil)
            #expect(outcome.pendingConditionConversion?.summary.needsUserConfirmation == true)
        }
    }
}
