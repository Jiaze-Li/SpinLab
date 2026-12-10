import Foundation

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
                return WorkflowDefinition(
                    id: entry.id,
                    displayName: entry.displayName,
                    conditionFields: entry.conditionFieldIDs.map { WorkflowConditionField(definitionID: $0) },
                    declaredInputs: sharedForWorkflow + perWorkflow
                )
            }
        } catch {
            fputs("[WorkflowDefinitionStore] load failed: \(error)\n", stderr)
            return []
        }
    }
}
