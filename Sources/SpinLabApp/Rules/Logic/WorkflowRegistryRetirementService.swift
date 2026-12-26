import Foundation
import SpinLabDomain
import SpinLabCore

struct WorkflowRegistryRetirementService {
    private let paths: RulesConfigPaths?
    private let fileManager: FileManager

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()

    private let decoder = JSONDecoder()

    init(paths: RulesConfigPaths? = nil, fileManager: FileManager = .default) {
        self.paths = paths
        self.fileManager = fileManager
    }

    var outerRegistryURL: URL? {
        paths.map {
            $0.configDirectoryURL
                .deletingLastPathComponent()
                .appendingPathComponent("workflow_registry.json")
        }
    }

    func runIfNeeded() {
        guard let p = paths, let registryURL = outerRegistryURL,
              fileManager.fileExists(atPath: registryURL.path) else { return }
        do {
            try retire(paths: p, outerRegistryURL: registryURL)
        } catch {
            AppLogger.shared.error(.import, "WorkflowRegistry retirement failed — outer registry left in place", metadata: [
                "reason": error.localizedDescription
            ])
        }
    }

    private func retire(paths: RulesConfigPaths, outerRegistryURL: URL) throws {
        let ts = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")

        let registryData = try Data(contentsOf: outerRegistryURL)
        let registryEntries: [WorkflowDefinition]
        do {
            registryEntries = try decoder.decode([WorkflowDefinition].self, from: registryData)
        } catch {
            // Backup and skip merge — outer registry is unreadable
            let backupURL = outerRegistryURL.deletingLastPathComponent()
                .appendingPathComponent("workflow_registry.json.backup-\(ts)")
            try fileManager.moveItem(at: outerRegistryURL, to: backupURL)
            AppLogger.shared.error(.import, "WorkflowRegistry retirement: outer registry undecodable; backed up without merge", metadata: [
                "reason": error.localizedDescription
            ])
            return
        }

        guard fileManager.fileExists(atPath: paths.workflowURL.path) else {
            // No workflow.json — retire the outer registry without merging
            let backupURL = outerRegistryURL.deletingLastPathComponent()
                .appendingPathComponent("workflow_registry.json.backup-\(ts)")
            try fileManager.moveItem(at: outerRegistryURL, to: backupURL)
            AppLogger.shared.info(.import, "WorkflowRegistry retired (no workflow.json to merge into)", metadata: [:])
            return
        }
        var draft: WorkflowFileDraft
        do {
            draft = try decoder.decode(WorkflowFileDraft.self, from: Data(contentsOf: paths.workflowURL))
        } catch {
            // workflow.json unreadable — retire the outer registry without merging, as before, and say why
            let backupURL = outerRegistryURL.deletingLastPathComponent()
                .appendingPathComponent("workflow_registry.json.backup-\(ts)")
            try fileManager.moveItem(at: outerRegistryURL, to: backupURL)
            AppLogger.shared.error(.import, "WorkflowRegistry retired without merge: workflow.json unreadable", metadata: [
                "reason": error.localizedDescription
            ])
            return
        }

        var skippedRegistryOnlyIDs: [String] = []
        for entry in registryEntries {
            if let idx = draft.workflows.firstIndex(where: {
                WorkflowKey.isSame($0.id, entry.id)
            }) {
                // Same ID: update displayName, preserve matchRules
                draft.workflows[idx].displayName = entry.displayName
            } else {
                // Registry-only ID with no routing rules in workflow.json: skip.
                // Appending with empty matchRules would create an entry that fails
                // RulesManagementStore save validation (matchRules must be non-empty),
                // blocking the user from saving the Workflow section after upgrade.
                skippedRegistryOnlyIDs.append(entry.id)
            }
        }

        if !skippedRegistryOnlyIDs.isEmpty {
            AppLogger.shared.info(.import, "WorkflowRegistry retirement: skipped registry-only IDs (no matching workflow.json routing rules)", metadata: [
                "skippedIDs": skippedRegistryOnlyIDs.joined(separator: ",")
            ])
        }

        let mergedData = try encoder.encode(draft)

        // Backup workflow.json before overwriting
        let workflowBackupURL = paths.workflowURL.appendingPathExtension("backup-\(ts)")
        try fileManager.copyItem(at: paths.workflowURL, to: workflowBackupURL)

        // Atomic write merged workflow.json
        try mergedData.write(to: paths.workflowURL, options: .atomic)

        // Retire outer registry
        let registryBackupURL = outerRegistryURL.deletingLastPathComponent()
            .appendingPathComponent("workflow_registry.json.backup-\(ts)")
        try fileManager.moveItem(at: outerRegistryURL, to: registryBackupURL)

        AppLogger.shared.info(.import, "WorkflowRegistry retired: merged \(registryEntries.count) entries into workflow.json", metadata: [
            "backup": registryBackupURL.lastPathComponent
        ])
    }
}
