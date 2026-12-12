import Foundation
import SpinLabCore

final class WorkflowDefinitionStore {
    private let fixedFileURL: URL?
    private let decoder = JSONDecoder()

    init(fileURL: URL? = nil) {
        self.fixedFileURL = fileURL
    }

    func load() -> [WorkflowDefinition] {
        guard let url = fixedFileURL ?? RuleLoader.currentBookPaths?.workflowURL,
              FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            let data = try Data(contentsOf: url)
            let draft = try decoder.decode(WorkflowFileDraft.self, from: data)
            let sharedInputs = draft.sharedInputs ?? WorkflowFileDraft.defaultSharedInputs
            return draft.workflows.map { entry in
                let usesShared = entry.usesSharedInputs ?? ["device"]
                let sharedForWorkflow = sharedInputs.filter { usesShared.contains($0.id) }
                let perWorkflow = entry.inputs ?? []
                let declaredInputs = sharedForWorkflow + perWorkflow
                var seenIDs: Set<String> = []
                let conditionFields = declaredInputs.compactMap { input -> WorkflowConditionField? in
                    guard seenIDs.insert(input.id).inserted else { return nil }
                    return WorkflowConditionField(definitionID: input.id)
                }
                return WorkflowDefinition(
                    id: entry.id,
                    displayName: entry.displayName,
                    conditionFields: conditionFields,
                    declaredInputs: declaredInputs
                )
            }
        } catch {
            AppLogger.shared.error(.import, "WorkflowDefinitionStore: workflow.json unreadable; no workflow definitions loaded",
                                   metadata: ["reason": error.localizedDescription])
            return []
        }
    }
}
