import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

// R1 acceptance gate: after saving any section, the next in-process read must use new data.
// WorkbenchFeatureStore.conditionDefinitionOptions is the B-class snapshot that requires
// an explicit callback — this suite verifies the onRulesSaved → reloadWorkflowDefinitionsAfterRulesChange
// path is wired correctly.

@MainActor
@Suite("V5.1.5 Rules Save Immediate Effect (R1)", .serialized, .rulesGlobalState)
struct V515RulesSaveImmediateEffectTests {

    private func acquireIsolation() throws -> (dir: URL, paths: RulesConfigPaths) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SL-r1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, RulesConfigPaths(configDirectoryURL: dir))
    }

    private func releaseIsolation(dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    private func writeInitialConfig(paths: RulesConfigPaths) throws -> RulesConfigPaths {
        let fm = FileManager.default
        try? fm.removeItem(at: paths.configDirectoryURL)
        try fm.createDirectory(at: paths.configDirectoryURL, withIntermediateDirectories: true)

        try """
        {"version":1,"import":{"supportedFileExtensions":["csv"],"ignoredFileExtensions":[]}}
        """.data(using: .utf8)!.write(to: paths.importFiltersURL)

        try """
        {"version":1,"tokenization":{"separators":"_","caseFold":"preserve"},"sources":["file"],"channel":{"aliases":{}}}
        """.data(using: .utf8)!.write(to: paths.filenameTokenizationURL)

        try """
        {"version":4,"sampleId":{"batchPrefixes":["PN"]},"substrate":{"materials":[],"treatments":[],"orientations":[]}}
        """.data(using: .utf8)!.write(to: paths.sampleIdentificationURL)

        try """
        {"version":1,"workflows":[{"id":"MR","displayName":"MR","matchRules":[{"scope":"tokens","type":"equals","value":"MR"}],"conditionFieldIDs":["temperature"]}],"measurementTagRules":[]}
        """.data(using: .utf8)!.write(to: paths.workflowURL)

        // Only "temperature" defined initially
        try """
        {"version":2,"conditionDefinitions":[{"id":"temperature","label":"Temperature","kind":"unit_suffix","unitPattern":"^\\\\d+K$"}]}
        """.data(using: .utf8)!.write(to: paths.measuringConditionURL)

        return paths
    }

    // MARK: - Tests

    @Test("R1: RuleLoader cache updated immediately after sampleIdentification save")
    func r1SampleIdentificationPatternImmediatelyActive() throws {
        let (dir, paths) = try acquireIsolation()
        defer { releaseIsolation(dir: dir) }
        _ = try writeInitialConfig(paths: paths)
        let savedPaths = RuleLoader.currentBookPaths
        RuleLoader.configure(bookPaths: paths, internalPaths: AppInternalPaths())
        defer { RuleLoader.configure(bookPaths: savedPaths, internalPaths: AppInternalPaths()) }

        var r1Fired = false
        let store = RulesManagementStore(onRulesSaved: {
            let matches = RuleLoader.shared.loadCached().ruleSet.sampleId.matches
            if matches.contains(where: { $0.value == "NEWPATTERN" }) {
                r1Fired = true
            }
        }, rulesBookPaths: paths)
        store.present()

        var draft = try #require(store.sampleIdentificationDraft)
        draft.sampleId.batchPrefixes = ["NEWPATTERN"]
        store.updateSampleIdentification(draft)
        store.selectSection(.sampleIdentification)

        guard case .saved = store.saveCurrent() else {
            Issue.record("Expected .saved"); return
        }
        #expect(r1Fired, "RuleLoader cache must be updated before onRulesSaved fires")
    }

    @Test("R1: RuleLoader cache updated immediately after workflow save")
    func r1WorkflowMeasurementTagRuleImmediatelyActive() throws {
        let (dir, paths) = try acquireIsolation()
        defer { releaseIsolation(dir: dir) }
        _ = try writeInitialConfig(paths: paths)
        let savedPaths = RuleLoader.currentBookPaths
        RuleLoader.configure(bookPaths: paths, internalPaths: AppInternalPaths())
        defer { RuleLoader.configure(bookPaths: savedPaths, internalPaths: AppInternalPaths()) }

        var r1Fired = false
        let store = RulesManagementStore(onRulesSaved: {
            let ruleSet = RuleLoader.shared.loadCached().ruleSet
            if ruleSet.measurementTagRules.contains(where: { $0.value == "NEWTAG" }) {
                r1Fired = true
            }
        }, rulesBookPaths: paths)
        store.present()

        var draft = try #require(store.workflowDraft)
        draft.measurementTagRules.append(
            RulesPanelMapRule(match: .init(type: "equals", value: "NEWTAG"), value: "NEWTAG")
        )
        store.updateWorkflow(draft)
        store.selectSection(.workflow)

        guard case .saved = store.saveCurrent() else {
            Issue.record("Expected .saved"); return
        }
        #expect(r1Fired, "RuleLoader cache must reflect new measurementTagRule immediately")
    }

    @Test("R1: conditionDefinitionOptions updated via onRulesSaved callback")
    func r1ConditionDefinitionOptionsRefreshed() throws {
        let (dir, paths) = try acquireIsolation()
        defer { releaseIsolation(dir: dir) }
        _ = try writeInitialConfig(paths: paths)
        // Must point RuleLoader.shared at this test's own Rule Book: without this, the
        // onRulesSaved callback's RuleLoader.shared.loadCached() reads whatever Rule Book
        // (or none) another test left configured — a real SSOT bug this test was previously
        // masking, since FilenameRuleSet's old production fallback happened to define a
        // "field" condition itself, making the assertion pass for the wrong reason.
        let savedPaths = RuleLoader.currentBookPaths
        RuleLoader.configure(bookPaths: paths, internalPaths: AppInternalPaths())
        defer { RuleLoader.configure(bookPaths: savedPaths, internalPaths: AppInternalPaths()) }

        // Simulate the wiring in SpinLabAppState: store calls a closure that refreshes
        // conditionDefinitionOptions on the Workbench side. We verify the options list is stale
        // before save and fresh after.
        var capturedOptionsAfterSave: [String] = []
        var capturedRuleSetLoaded = false

        let store = RulesManagementStore(onRulesSaved: {
            let ruleSet = RuleLoader.shared.loadCached().ruleSet
            capturedRuleSetLoaded = true
            capturedOptionsAfterSave = ruleSet.conditionDefinitions.map(\.id)
        }, rulesBookPaths: paths)
        store.present()

        // Initially only "temperature"
        let initialIDs = store.measuringConditionDraft?.conditionDefinitions.map(\.id) ?? []
        #expect(initialIDs == ["temperature"])

        // Add "field" condition
        var draft = try #require(store.measuringConditionDraft)
        draft.conditionDefinitions.append(.init(id: "field", displayName: "Field", matches: [
            RulesPanelMapRule(match: .init(type: "unit-suffix", value: "T"), value: "$MATCH")
        ]))
        store.updateMeasuringCondition(draft)
        store.selectSection(.measuringCondition)

        guard case .saved = store.saveCurrent() else {
            Issue.record("Expected .saved"); return
        }

        // onRulesSaved must have fired, and the captured options must contain "field"
        #expect(capturedOptionsAfterSave.contains("field"),
                "conditionDefinition options must include 'field' immediately after save (R1)")
        #expect(capturedRuleSetLoaded)
    }

    @Test("R1: availableConditionFieldIDs in store refreshes after measuringCondition save")
    func r1AvailableConditionFieldIDsRefreshesOnSave() throws {
        let (dir, paths) = try acquireIsolation()
        defer { releaseIsolation(dir: dir) }
        _ = try writeInitialConfig(paths: paths)

        let store = RulesManagementStore(rulesBookPaths: paths)
        store.present()

        let before = store.availableConditionFieldIDs
        #expect(before == ["temperature"])

        var draft = try #require(store.measuringConditionDraft)
        draft.conditionDefinitions.append(.init(id: "current", displayName: "Current", matches: [
            RulesPanelMapRule(match: .init(type: "unit-suffix", value: "mA"), value: "$MATCH")
        ]))
        store.updateMeasuringCondition(draft)
        store.selectSection(.measuringCondition)

        guard case .saved = store.saveCurrent() else {
            Issue.record("Expected .saved"); return
        }

        // After save, store must reflect new conditions immediately
        let after = store.availableConditionFieldIDs
        #expect(after.contains("current"), "availableConditionFieldIDs must update after save")
    }
}
