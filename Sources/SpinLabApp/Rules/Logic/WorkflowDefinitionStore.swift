import Foundation
import SpinLabCore

final class WorkflowDefinitionStore {
    private let fixedFileURL: URL?
    private let decoder = JSONDecoder()

    init(fileURL: URL? = nil) {
        self.fixedFileURL = fileURL
    }

    enum LoadResult: Equatable {
        case missing
        case loaded([WorkflowDefinition])
        case failed(String)

        var definitions: [WorkflowDefinition] {
            if case let .loaded(definitions) = self { return definitions }
            return []
        }

        var errorMessage: String? {
            if case let .failed(reason) = self { return reason }
            return nil
        }
    }

    func load() -> [WorkflowDefinition] {
        loadResult().definitions
    }

    func loadResult() -> LoadResult {
        guard let url = fixedFileURL ?? RuleLoader.currentBookPaths?.workflowURL,
              FileManager.default.fileExists(atPath: url.path) else { return .missing }
        do {
            let data = try Data(contentsOf: url)
            let draft = try decoder.decode(WorkflowFileDraft.self, from: data)
            let sharedInputs = draft.sharedInputs ?? WorkflowFileDraft.defaultSharedInputs
            let definitions = draft.workflows.map { entry in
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
            return .loaded(definitions)
        } catch {
            AppLogger.shared.error(.import, "WorkflowDefinitionStore: workflow.json unreadable; no workflow definitions loaded",
                                   metadata: ["reason": error.localizedDescription])
            return .failed("Rules configuration (workflow.json) could not be read: \(error.localizedDescription)")
        }
    }
}
