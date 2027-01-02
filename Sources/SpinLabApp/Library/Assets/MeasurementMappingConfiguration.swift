import Foundation
import SpinLabDomain
import SpinLabCore

// MARK: - Task 11 P2a — where the mapped route is enabled and where its configuration comes from

struct MeasurementMappingConfiguration: Sendable {
    /// Confirmed workflows whose table files must go through Mapping + Selector (codec version 2).
    /// Once a workflow is here, a refusal never falls back to the version 1 route.
    var enabledWorkflows: Set<String>
    var loadBook: @Sendable () -> MeasurementMappingBookLoad
    /// Filename tokenization of the active Rules Book; `nil` when it is not available.
    var filenameRules: @Sendable () -> FilenameRuleSet?

    /// Production maps RT, AHE and 3ω (`3w`; Task 11 P2b/P3/P5a). By design (never silent rule installation,
    /// no fallback), Libraries require explicit installation
    /// of `measurement_mappings.default.json` as `measurement_mappings.json` in the active Rules Book;
    /// without a matching profile, enabled workflows stay Source-only with user-facing guidance.
    static let production = MeasurementMappingConfiguration(
        enabledWorkflows: Set([WorkflowKey.rt, .ahe, .threeOmega, .mr].map(\.rawValue)),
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
        let enablementURL = directory.appending(path: syntheticEnablementFileName)
        let workflows: [String]
        do {
            let data = try Data(contentsOf: enablementURL)
            workflows = try JSONDecoder().decode([String].self, from: data)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return .production
        } catch {
            AppLogger.shared.warning(.library, "Failed to load synthetic measurement mapping enablement", metadata: [
                "path": enablementURL.path, "error": error.localizedDescription
            ])
            return .production
        }
        return MeasurementMappingConfiguration(
            enabledWorkflows: Set(workflows),
            loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: directory) },
            filenameRules: { FilenameRuleSet.empty() }
        )
    }

    func isEnabled(workflowID: String?) -> Bool {
        let workflowID = workflowID?.trimmingCharacters(in: .whitespacesAndNewlines)
        return enabledWorkflows.contains { WorkflowKey.isSame($0, workflowID) }
    }
}
