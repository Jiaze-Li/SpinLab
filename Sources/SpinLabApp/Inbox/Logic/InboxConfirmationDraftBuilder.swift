import Foundation
import SpinLabDomain

/// The suggested confirmation draft of one pending file, built in one place for both callers:
/// the Inbox page and the local Agent preview (#528). The same file, Rules Book, Registry and
/// workflow definitions therefore give the same suggestion in both.
struct InboxConfirmationDraftBuilder {
    let metadataExtension: any MetadataExtension
    let sampleRegistry: any SampleRegistryIndexing
    let workflowDefinitions: [WorkflowDefinition]

    func registryLookup(for pending: SpinLabDomain.PendingImport) -> SampleRegistryLookupResult? {
        if let sampleID = pending.parsedHints.sampleIDs.first {
            return sampleRegistry.lookup(sampleID: sampleID)
        }
        return sampleRegistry.lookup(from: pending.fileName)
    }

    func draft(for pending: SpinLabDomain.PendingImport, suggestedProjectName: String?) -> PendingImportConfirmationDraft {
        let resolvedSampleID = pending.parsedHints.sampleIDs.first ?? sampleRegistry.sampleID(from: pending.fileName)
        var draft = metadataExtension.defaultConfirmationDraft(
            pending: pending,
            suggestedProjectName: suggestedProjectName,
            registryLookup: registryLookup(for: pending),
            fallbackSampleID: resolvedSampleID
        )
        let rawDraftWorkflow = draft.workflowID.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.workflowID = canonicalWorkflowID(from: rawDraftWorkflow) ?? rawDraftWorkflow
        return draft
    }

    /// The workflow definition ID spelled as the Rules Book spells it, or nil when no definition has that ID.
    func canonicalWorkflowID(from rawWorkflow: String?) -> String? {
        guard let raw = rawWorkflow?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return workflowDefinitions.first(where: { $0.id.caseInsensitiveCompare(raw) == .orderedSame })?.id
    }
}
