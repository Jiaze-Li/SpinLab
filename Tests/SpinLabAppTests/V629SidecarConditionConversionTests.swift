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
        let ruleSet = RuleLoader.shared.loadFromBundleOnly().ruleSet
        let conversion = SidecarConditionConversion(rootURL: root, ruleSet: ruleSet, now: Date(timeIntervalSince1970: 1_765_400_000))
        try conversion.runIfNeeded()

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let threeOmegaAfter = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: threeOmegaURL))
        #expect(threeOmegaAfter.effectiveConditions["temperature"] == "50.004 K")
        #expect(threeOmegaAfter.effectiveConditions["device"] == "0deg")
        #expect(threeOmegaAfter.effectiveConditions["current"] == nil)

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

    @Test("manual overrides are preserved while ruleSnapshot conditions update to workflow-declared values")
    func preservesOverridesAndUpdatesRuleSnapshot() throws {
        let root = try makeTempLibrary()
        defer { try? FileManager.default.removeItem(at: root) }

        let rel = "batches/PN/PN104/samples/PN104||STO|110/measurements/3w/20260813_PN104_110_90deg_3w_T_90.004 K.lvm.spinlab.json"
        let url = try writeSidecar(
            at: root,
            relativePath: rel,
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

        let ruleSet = RuleLoader.shared.loadFromBundleOnly().ruleSet
        try SidecarConditionConversion(rootURL: root, ruleSet: ruleSet).runIfNeeded()

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let after = try decoder.decode(SpinLabFileSidecar.self, from: Data(contentsOf: url))
        #expect(after.ruleSnapshot.fields.conditions["temperature"]?.value == "90.004 K")
        #expect(after.userOverrides.conditions["temperature"]?.value == "90K")
        #expect(after.effectiveConditions["device"] == "custom-dev")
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

        let ruleSet = RuleLoader.shared.loadFromBundleOnly().ruleSet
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

        let ruleSet = RuleLoader.shared.loadFromBundleOnly().ruleSet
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
}
