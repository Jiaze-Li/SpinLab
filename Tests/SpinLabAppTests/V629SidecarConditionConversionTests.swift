import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

@Suite("V6.29 SidecarConditionConversion", .rulesGlobalState)
struct V629SidecarConditionConversionTests {

    private func makeTempLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-cond-conv-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func writeSidecar(
        at root: URL,
        relativePath: String,
        workflow: String,
        conditions: [String: SourcedValue],
        overrides: [String: ManualValueOverride] = [:],
        sourceFilePath: String? = nil
    ) throws -> URL {
        let url = root.appending(path: relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sidecarName = url.lastPathComponent
        let measurementName = sidecarName.hasSuffix(".spinlab.json")
            ? String(sidecarName.dropLast(".spinlab.json".count))
            : sidecarName
        let resolvedSourcePath = sourceFilePath ?? "/tmp/source/\(measurementName)"
        let sidecar = SpinLabFileSidecar(
            workflow: workflow,
            workflowDisplayName: workflow,
            channels: ["file"],
            sourceFilePath: resolvedSourcePath,
            appliedAt: Date(timeIntervalSince1970: 1_700_000_000),
            ruleSnapshot: SidecarRuleSnapshot(
                ruleSetVersion: 14,
                ruleSetFingerprint: "v5:old",
                appliedAt: Date(timeIntervalSince1970: 1_700_000_000),
                fields: SidecarRuleFields(sampleID: nil, conditions: conditions, substrateTags: [])
            ),
            userOverrides: SidecarUserOverrides(conditions: overrides),
            sampleKey: "PN101||STO|111"
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(sidecar).write(to: url, options: .atomic)
        return url
    }

    @Test("AHE and MR preserve an explicit temperature even when it matched the old filename estimate")
    func manualTemperatureWinsDuringConversion() throws {
        let root = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        for workflow in ["ahe", "MR"] {
            let url = try writeSidecar(
                at: root, relativePath: "PN101_0deg_\(workflow)_T_50.003 K_scan.lvm.spinlab.json",
                workflow: workflow,
                conditions: ["temperature": SourcedValue(value: "50 K", source: "old")],
                overrides: ["temperature": ManualValueOverride(value: "50 K", reason: "manual", at: Date())]
            )
            let conversion = SidecarConditionConversion(rootURL: root, ruleSet: loadSeededRulesForTest().ruleSet)
            let sidecar = try SidecarConditionConversion.makeDecoder().decode(SpinLabFileSidecar.self, from: Data(contentsOf: url))
            let result = conversion.evaluate(sidecar: sidecar, sidecarURL: url, recognizer: WorkflowInputRecognizer())
            #expect(result.newSnapshotConditions["temperature"]?.value == "50.003 K")
            #expect(!result.clearedOverrideKeys.contains("temperature"))
        }
    }

    @Test("A missing temperature declaration or token cannot erase the previous value or its origin")
    func preserveUnreplacedConditions() throws {
        let root = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = SourcedValue(value: "50.003 K", source: "rule:condition.temperature#0")
        let url = try writeSidecar(
            at: root, relativePath: "PN101_0deg_AHE_scan.lvm.spinlab.json",
            workflow: "ahe", conditions: ["temperature": old, "frequency": SourcedValue(value: "137 Hz", source: "old")],
            overrides: ["temperature": ManualValueOverride(value: "51 K", reason: "manual", at: Date())]
        )
        let conversion = SidecarConditionConversion(
            rootURL: root, ruleSet: loadSeededRulesForTest().ruleSet,
            rulesConfigDirectoryURL: nil, internalPaths: AppInternalPaths(appSupportDirectoryURL: root)
        )
        let preview = try #require(try conversion.previewSummary())
        #expect(preview.retainedQuantities.contains { $0.quantity == "frequency" })
        #expect(preview.hasUnexpectedLoss)
        let decoder = SidecarConditionConversion.makeDecoder()
        let sidecar = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: url))
        let result = conversion.evaluate(sidecar: sidecar, sidecarURL: url, recognizer: WorkflowInputRecognizer())
        #expect(result.newSnapshotConditions["temperature"] == old)
        #expect(result.newSnapshotConditions["frequency"]?.value == "137 Hz")
        #expect(result.clearedOverrideKeys.isEmpty)
    }

    @Test("runIfNeeded backs up original bytes under _spinlab/backups/, converts once, and is idempotent")
    func runIfNeededBacksUpAndConvertsOnce() throws {
        let root = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        let threeOmegaRel = "batches/PN/PN101/samples/PN101||STO|111/measurements/3w/20260719_PN101_111_0deg_3w_T_50.004 K_Iac_0.0004 A.lvm.spinlab.json"
        let threeOmegaURL = try writeSidecar(
            at: root,
            relativePath: threeOmegaRel,
            workflow: "3w",
            conditions: [
                "temperature": SourcedValue(value: "50K", source: "rule:condition.temperature#0"),
                "device": SourcedValue(value: "0deg", source: "rule:condition.device#0"),
                "current": SourcedValue(value: "0.4mA", source: "rule:condition.current#0")
            ]
        )
        let ivRel = "batches/PN/PN73/samples/PN73||STO|111/measurements/IV/20260606_PN73_111_30deg_IV__H_25000.453125 Oe_T_50.001 K.lvm.spinlab.json"
        let ivURL = try writeSidecar(
            at: root,
            relativePath: ivRel,
            workflow: "IV",
            conditions: [
                "temperature": SourcedValue(value: "50K", source: "rule:condition.temperature#0"),
                "field": SourcedValue(value: "2.5T", source: "rule:condition.field#0"),
                "device": SourcedValue(value: "30deg", source: "rule:condition.device#0")
            ]
        )
        let xyRel = "batches/PN/PN67/samples/PN67||STO|111/measurements/XY/PN67_111_wafer_XY_90shift.lvm.spinlab.json"
        let xyURL = try writeSidecar(
            at: root,
            relativePath: xyRel,
            workflow: "XY",
            conditions: [
                "device": SourcedValue(value: "wafer", source: "rule:condition.device#1"),
                "shift": SourcedValue(value: "90shift", source: "rule:condition.shift#0")
            ]
        )

        let ivOriginalBytes = try Data(contentsOf: ivURL)
        let ruleSet = loadSeededRulesForTest().ruleSet
        let conversion = SidecarConditionConversion(rootURL: root, ruleSet: ruleSet, now: Date(timeIntervalSince1970: 1_765_400_000))
        try conversion.runIfNeeded()

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let threeOmegaAfter = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: threeOmegaURL))
        #expect(threeOmegaAfter.effectiveConditions["temperature"] == "50.004 K")
        #expect(threeOmegaAfter.effectiveConditions["device"] == "0deg")
        #expect(threeOmegaAfter.effectiveConditions["current"] == "0.4mA")

        let ivAfter = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: ivURL))
        #expect(ivAfter.effectiveConditions["temperature"] == "50.001 K")
        #expect(ivAfter.effectiveConditions["field"] == "2.5000453125 T")
        #expect(ivAfter.effectiveConditions["device"] == "30deg")

        let xyAfter = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: xyURL))
        #expect(xyAfter.effectiveConditions["device"] == "wafer")
        #expect(xyAfter.effectiveConditions["phiOffset"] == "90 deg")
        #expect(xyAfter.effectiveConditions["shift"] == nil)

        // Verify backup under _spinlab/backups/ matches original bytes
        let backupsDir = root.appending(path: SidecarConditionConversion.backupsRelativePath)
        let backupFolders = try FileManager.default.contentsOfDirectory(atPath: backupsDir.path)
        let folder = try #require(backupFolders.first(where: { $0.hasPrefix("condition-conversion-") }))
        let backupIV = backupsDir.appending(path: "\(folder)/\(ivRel)")
        #expect(try Data(contentsOf: backupIV) == ivOriginalBytes)

        // Completion marker written; second run is a no-op
        #expect(FileManager.default.fileExists(atPath: root.appending(path: SidecarConditionConversion.completionRelativePath).path))
        try conversion.runIfNeeded()
        #expect(try FileManager.default.contentsOfDirectory(atPath: backupsDir.path).count == 1)
    }

    @Test("stale overrides matching old snapshot are cleared when workflow declares new value; differing or undeclared overrides are preserved")
    func clearsStaleOverridesAndPreservesDifferingOrUndeclared() throws {
        let root = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        // PN104 3w: temperature override == old snapshot ("90K") and 3w declares temperature ("90.004 K") -> cleared;
        // device override ("custom-dev") != old snapshot ("60deg") -> preserved.
        let pn104Rel = "batches/PN/PN104/samples/PN104||STO|110/measurements/3w/20260813_PN104_110_90deg_3w_T_90.004 K.lvm.spinlab.json"
        let pn104URL = try writeSidecar(
            at: root,
            relativePath: pn104Rel,
            workflow: "3w",
            conditions: [
                "temperature": SourcedValue(value: "90K", source: "rule:condition.temperature#0"),
                "device": SourcedValue(value: "60deg", source: "rule:condition.device#0")
            ],
            overrides: [
                "temperature": ManualValueOverride(value: "90K", reason: "manual", at: Date(timeIntervalSince1970: 1_700_000_000)),
                "device": ManualValueOverride(value: "custom-dev", reason: "manual", at: Date(timeIntervalSince1970: 1_700_000_000))
            ]
        )

        // SL122 empty workflow: device="wafer" and field="3T" match old snapshot, but workflow="" declares neither -> preserved.
        let sl122Rel = "batches/SL/SL122/samples/SL122||STO|111/measurements/SL122_111_wafer_3T.lvm.spinlab.json"
        let sl122URL = try writeSidecar(
            at: root,
            relativePath: sl122Rel,
            workflow: "",
            conditions: [
                "device": SourcedValue(value: "wafer", source: "rule:condition.device#1"),
                "field": SourcedValue(value: "3T", source: "rule:condition.field#0")
            ],
            overrides: [
                "device": ManualValueOverride(value: "wafer", reason: "manual", at: Date(timeIntervalSince1970: 1_700_000_000)),
                "field": ManualValueOverride(value: "3T", reason: "manual", at: Date(timeIntervalSince1970: 1_700_000_000))
            ]
        )

        // SL135 3w with short-token temperature "100K" (no T_ label): 3w falls back to short token "100 K";
        // override == old snapshot ("100K") -> cleared and adopts "100 K".
        let sl135Rel = "batches/SL/SL135/samples/SL135||MGO|110/measurements/3w/SL135_3w_device10_2mA_100K_20251117071431.lvm.spinlab.json"
        let sl135URL = try writeSidecar(
            at: root,
            relativePath: sl135Rel,
            workflow: "3w",
            conditions: [
                "current": SourcedValue(value: "2mA", source: "rule:condition.current#0"),
                "temperature": SourcedValue(value: "100K", source: "rule:condition.temperature#0")
            ],
            overrides: [
                "temperature": ManualValueOverride(value: "100K", reason: "manual", at: Date(timeIntervalSince1970: 1_700_000_000))
            ]
        )

        // SL135 3w with differing manual override ("105 K" != old snapshot "100K") -> preserved.
        let sl135DifferingRel = "batches/SL/SL135/samples/SL135||MGO|110/measurements/3w/SL135_3w_device10_2mA_100K_20251117071432.lvm.spinlab.json"
        let sl135DifferingURL = try writeSidecar(
            at: root,
            relativePath: sl135DifferingRel,
            workflow: "3w",
            conditions: [
                "temperature": SourcedValue(value: "100K", source: "rule:condition.temperature#0")
            ],
            overrides: [
                "temperature": ManualValueOverride(value: "105 K", reason: "manual", at: Date(timeIntervalSince1970: 1_700_000_000))
            ]
        )

        let ruleSet = loadSeededRulesForTest().ruleSet
        try SidecarConditionConversion(rootURL: root, ruleSet: ruleSet).runIfNeeded()

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let pn104After = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: pn104URL))
        #expect(pn104After.ruleSnapshot.fields.conditions["temperature"]?.value == "90.004 K")
        #expect(pn104After.userOverrides.conditions["temperature"] == nil)
        #expect(pn104After.effectiveConditions["temperature"] == "90.004 K")
        #expect(pn104After.userOverrides.conditions["device"]?.value == "custom-dev")
        #expect(pn104After.effectiveConditions["device"] == "custom-dev")

        let sl122After = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: sl122URL))
        #expect(sl122After.userOverrides.conditions["device"]?.value == "wafer")
        #expect(sl122After.userOverrides.conditions["field"]?.value == "3T")

        let sl135After = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: sl135URL))
        #expect(sl135After.ruleSnapshot.fields.conditions["temperature"]?.value == "100 K")
        #expect(sl135After.ruleSnapshot.fields.conditions["current"]?.value == "2mA")
        #expect(sl135After.userOverrides.conditions["temperature"] == nil)
        #expect(sl135After.effectiveConditions["temperature"] == "100 K")

        let sl135DifferingAfter = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: sl135DifferingURL))
        #expect(sl135DifferingAfter.ruleSnapshot.fields.conditions["temperature"]?.value == "100 K")
        #expect(sl135DifferingAfter.userOverrides.conditions["temperature"]?.value == "105 K")
        #expect(sl135DifferingAfter.effectiveConditions["temperature"] == "105 K")
    }

    @Test("corrupt sidecar is skipped without blocking valid sidecars or completion marker")
    func skipsCorruptSidecarWithoutAborting() throws {
        let root = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        let validRel = "batches/PN/PN101/samples/PN101||STO|111/measurements/3w/20260719_PN101_111_0deg_3w_T_50.004 K.lvm.spinlab.json"
        let validURL = try writeSidecar(
            at: root,
            relativePath: validRel,
            workflow: "3w",
            conditions: ["temperature": SourcedValue(value: "50K", source: "rule:old")]
        )
        let corruptURL = root.appending(path: "batches/PN/PN101/samples/PN101||STO|111/measurements/3w/corrupt.lvm.spinlab.json")
        try Data("{ invalid json".utf8).write(to: corruptURL)

        let ruleSet = loadSeededRulesForTest().ruleSet
        try SidecarConditionConversion(rootURL: root, ruleSet: ruleSet).runIfNeeded()

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let after = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: validURL))
        #expect(after.effectiveConditions["temperature"] == "50.004 K")
        #expect(FileManager.default.fileExists(atPath: root.appending(path: SidecarConditionConversion.completionRelativePath).path))
    }

    @Test("unknown sidecar JSON keys are preserved and partial-run done list prevents re-backup")
    func preservesUnknownFieldsAndSkipsAlreadyConvertedOnRetry() throws {
        let root = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        let rel = "batches/PN/PN101/samples/PN101||STO|111/measurements/3w/20260719_PN101_111_0deg_3w_T_50.004 K.lvm.spinlab.json"
        let url = try writeSidecar(
            at: root,
            relativePath: rel,
            workflow: "3w",
            conditions: ["temperature": SourcedValue(value: "50K", source: "rule:old")],
            sourceFilePath: "/tmp/source/20260719_PN101_111_0deg_3w_T_50.004 K.lvm"
        )
        // Inject an unmodeled top-level field
        var raw = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        raw["customLegacyField"] = "keep-me"
        try JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys]).write(to: url)

        let ruleSet = loadSeededRulesForTest().ruleSet
        try SidecarConditionConversion(rootURL: root, ruleSet: ruleSet).runIfNeeded()

        let afterRaw = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        #expect(afterRaw?["customLegacyField"] as? String == "keep-me")
        #expect(FileManager.default.fileExists(atPath: root.appending(path: SidecarConditionConversion.convertedPathsRelativePath).path))

        // Simulate missing completion marker and re-run: must NOT create a second backup for already-done file
        try FileManager.default.removeItem(at: root.appending(path: SidecarConditionConversion.completionRelativePath))
        try SidecarConditionConversion(rootURL: root, ruleSet: ruleSet, now: Date(timeIntervalSince1970: 1_765_500_000)).runIfNeeded()
        let backupsDir = root.appending(path: SidecarConditionConversion.backupsRelativePath)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backupsDir.path).count == 1)
    }

    @Test("measuring_condition.json is preserved when skipped or incomplete, and backed up + removed only on complete conversion")
    func measuringConditionLifecycleDependsOnConversionCompletion() throws {
        let root = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        let configDir = root.appending(path: "config", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        seedBundledRulesForTest(at: RulesConfigPaths(configDirectoryURL: configDir))
        let legacyURL = configDir.appending(path: "measuring_condition.json")
        let legacyBytes = Data("{\"version\":7}".utf8)
        try legacyBytes.write(to: legacyURL)

        let validRel = "batches/PN/PN101/samples/PN101||STO|111/measurements/3w/20260719_PN101_111_0deg_3w_T_50.004 K.lvm.spinlab.json"
        _ = try writeSidecar(
            at: root,
            relativePath: validRel,
            workflow: "3w",
            conditions: ["temperature": SourcedValue(value: "50K", source: "rule:old")]
        )

        // 1. Empty workflowDeclaredInputs -> skipped, measuring_condition.json preserved
        var emptyRuleSet = loadSeededRulesForTest().ruleSet
        emptyRuleSet.workflowDeclaredInputs = [:]
        try SidecarConditionConversion(rootURL: root, ruleSet: emptyRuleSet, rulesConfigDirectoryURL: configDir).runIfNeeded()
        #expect(FileManager.default.fileExists(atPath: legacyURL.path))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: SidecarConditionConversion.completionRelativePath).path))

        // 2. Corrupt sidecar -> incomplete conversion, measuring_condition.json preserved
        let corruptURL = root.appending(path: "batches/PN/PN101/samples/PN101||STO|111/measurements/3w/corrupt.lvm.spinlab.json")
        try Data("{ invalid".utf8).write(to: corruptURL)
        let fullRuleSet = loadSeededRulesForTest().ruleSet
        try SidecarConditionConversion(rootURL: root, ruleSet: fullRuleSet, rulesConfigDirectoryURL: configDir).runIfNeeded()
        #expect(FileManager.default.fileExists(atPath: legacyURL.path))

        // 3. Remove corrupt sidecar and completion marker, re-run -> complete conversion backs up & removes measuring_condition.json
        try FileManager.default.removeItem(at: corruptURL)
        try FileManager.default.removeItem(at: root.appending(path: SidecarConditionConversion.completionRelativePath))
        try SidecarConditionConversion(rootURL: root, ruleSet: fullRuleSet, rulesConfigDirectoryURL: configDir).runIfNeeded()
        #expect(!FileManager.default.fileExists(atPath: legacyURL.path))

        let backupsDir = root.appending(path: SidecarConditionConversion.backupsRelativePath)
        let backupFolders = try FileManager.default.contentsOfDirectory(atPath: backupsDir.path)
        let folder = try #require(backupFolders.first(where: { $0.hasPrefix("condition-conversion-") }))
        #expect(try Data(contentsOf: backupsDir.appending(path: "\(folder)/measuring_condition.json")) == legacyBytes)
    }

    @Test("V2 library under records/ is converted while _spinlab/backups/ is skipped during enumeration")
    func convertsV2RecordsLayout() throws {
        let root = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        let v2Rel = "records/batches/PN/PN101/samples/PN101||STO|111/measurements/3w/20260719_PN101_111_0deg_3w_T_50.004 K.lvm.spinlab.json"
        let v2URL = try writeSidecar(
            at: root,
            relativePath: v2Rel,
            workflow: "3w",
            conditions: ["temperature": SourcedValue(value: "50K", source: "rule:old")]
        )
        // Seed a decoy file under _spinlab/backups/ that must never be touched
        let decoyURL = root.appending(path: "_spinlab/backups/older/decoy.spinlab.json")
        try FileManager.default.createDirectory(at: decoyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not-scanned".utf8).write(to: decoyURL)

        let ruleSet = loadSeededRulesForTest().ruleSet
        try SidecarConditionConversion(rootURL: root, ruleSet: ruleSet).runIfNeeded()

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let after = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: v2URL))
        #expect(after.effectiveConditions["temperature"] == "50.004 K")
        #expect(try Data(contentsOf: decoyURL) == Data("not-scanned".utf8))
    }
}
