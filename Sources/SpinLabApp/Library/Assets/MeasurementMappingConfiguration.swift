import Foundation

// MARK: - Task 11 P2a — where the mapped route is enabled and where its configuration comes from

struct MeasurementMappingConfiguration: Sendable {
    /// Confirmed workflows whose table files must go through Mapping + Selector (codec version 2).
    /// Once a workflow is here, a refusal never falls back to the version 1 route.
    var enabledWorkflows: Set<String>
    var loadBook: @Sendable () -> MeasurementMappingBookLoad
    /// Filename tokenization of the active Rules Book; `nil` when it is not available.
    var filenameRules: @Sendable () -> FilenameRuleSet?

    /// Production maps RT and AHE (Task 11 P2b/P3). Without a usable `measurement_mappings.json` in the active
    /// Rules Book a mapped workflow's table file stays stored only, with the reason; it never falls back to version 1.
    static let production = MeasurementMappingConfiguration(
        enabledWorkflows: ["RT", "AHE"],
        loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: RuleLoader.currentBookPaths?.configDirectoryURL) },
        filenameRules: {
            let loaded = RuleLoader.shared.loadCached()
            return loaded.metadata.sourceLabel == "RulesBook" ? loaded.ruleSet : nil
        }
    )

    /// Where the test-only enablement lives inside an isolated configuration directory.
    static let syntheticDirectoryName = "synthetic_mappings"
    static let syntheticEnablementFileName = "enabled_workflows.json"

    /// The configuration of this process. Only an isolated test launch (which refuses to start on
    /// anything but marked synthetic folders) can enable a workflow, from files inside its own
    /// configuration directory. An ordinary launch never reads them and gets `production`.
    static func resolve(isolation: IsolatedLaunch.Configuration?) -> MeasurementMappingConfiguration {
        guard let isolation else { return .production }
        let directory = isolation.configDirectory.appending(path: syntheticDirectoryName, directoryHint: .isDirectory)
        guard let data = try? Data(contentsOf: directory.appending(path: syntheticEnablementFileName)),
              let workflows = try? JSONDecoder().decode([String].self, from: data) else { return .production }
        return MeasurementMappingConfiguration(
            enabledWorkflows: Set(workflows),
            loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: directory) },
            filenameRules: { FilenameRuleSet.empty() }
        )
    }

    func isEnabled(workflowID: String?) -> Bool {
        guard let workflowID = workflowID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return enabledWorkflows.contains { $0.lowercased() == workflowID }
    }
}
