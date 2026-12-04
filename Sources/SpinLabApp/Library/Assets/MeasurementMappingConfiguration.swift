import Foundation

// MARK: - Task 11 P2a — where the mapped route is enabled and where its configuration comes from

struct MeasurementMappingConfiguration: Sendable {
    /// Confirmed workflows whose table files must go through Mapping + Selector (codec version 2).
    /// Once a workflow is here, a refusal never falls back to the version 1 route.
    var enabledWorkflows: Set<String>
    var loadBook: @Sendable () -> MeasurementMappingBookLoad
    /// Filename tokenization of the active Rules Book; `nil` when it is not available.
    var filenameRules: @Sendable () -> FilenameRuleSet?

    /// Production enables no workflow yet: real RT mapping waits for P2a-2 and the P2b decisions.
    static let production = MeasurementMappingConfiguration(
        enabledWorkflows: [],
        loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: RuleLoader.currentBookPaths?.configDirectoryURL) },
        filenameRules: {
            let loaded = RuleLoader.shared.loadCached()
            return loaded.metadata.sourceLabel == "RulesBook" ? loaded.ruleSet : nil
        }
    )

    func isEnabled(workflowID: String?) -> Bool {
        guard let workflowID = workflowID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return enabledWorkflows.contains { $0.lowercased() == workflowID }
    }
}
