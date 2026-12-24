import Foundation
import SpinLabDomain

private enum RegistryMetadataField: String {
    case batch
    case sample
    case measurement
    case device
    case temperature
}

private enum RegistryMetadataAliasBook {
    private static let ruleProvider: any SpinLabRuleProviding = SpinLabRuleProvider.shared

    static func aliases(for field: RegistryMetadataField) -> [String] {
        ruleProvider.ruleSet().registry?.metadataLookupAliases[field.rawValue] ?? []
    }
}

protocol WorkflowExtension {
    var workflow: WorkflowKey { get }
}

protocol MetadataExtension {
    func parseFilename(from fileURL: URL) -> SpinLabDomain.ParsedFilenameHints
    func defaultConfirmationDraft(
        pending: SpinLabDomain.PendingImport,
        suggestedProjectName: String?,
        registryLookup: SampleRegistryLookupResult?,
        fallbackSampleID: String?
    ) -> PendingImportConfirmationDraft
}

protocol AnalysisModuleExtension {
    func defaultResultSummary(for measurement: SpinLabDomain.Measurement) -> String
}

struct AMRPHEWorkflowExtension: WorkflowExtension {
    let workflow: WorkflowKey = .ahe
}

struct AMRPHEMetadataExtension: MetadataExtension {
    private let ruleProvider: any SpinLabRuleProviding

    init(ruleProvider: any SpinLabRuleProviding = SpinLabRuleProvider.shared) {
        self.ruleProvider = ruleProvider
    }

    func parseFilename(from fileURL: URL) -> SpinLabDomain.ParsedFilenameHints {
        let parser = FilenameRuleParser(ruleSet: ruleProvider.ruleSet())
        return parser.parse(from: fileURL)
    }

    func defaultConfirmationDraft(
        pending: SpinLabDomain.PendingImport,
        suggestedProjectName: String?,
        registryLookup: SampleRegistryLookupResult?,
        fallbackSampleID: String?
    ) -> PendingImportConfirmationDraft {
        var draft = PendingImportConfirmationDraft(
            batchName: pending.parsedHints.batchName ?? fallbackSampleID ?? "",
            sampleName: pending.parsedHints.sampleName ?? "",
            measurementName: pending.parsedHints.measurementName ?? pending.fileName,
            workflowID: pending.parsedHints.workflowID ?? "",
            conditionValues: seedConditionValues(from: pending.parsedHints),
            selectedExistingProjectName: suggestedProjectName ?? PendingImportConfirmationDraft.noProjectOption,
            newProjectName: ""
        )

        if let registryLookup {
            applyRegistryMetadata(registryLookup, to: &draft)
        }

        if let sampleID = fallbackSampleID,
           draft.sampleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.sampleName = sampleID
        }

        return draft
    }

    private func applyRegistryMetadata(_ lookup: SampleRegistryLookupResult, to draft: inout PendingImportConfirmationDraft) {
        draft.batchName = firstNonEmpty(
            draft.batchName,
            metadataValue(in: lookup, keys: RegistryMetadataAliasBook.aliases(for: .batch))
        )
        draft.sampleName = firstNonEmpty(
            draft.sampleName,
            metadataValue(in: lookup, keys: RegistryMetadataAliasBook.aliases(for: .sample))
        )
        draft.measurementName = firstNonEmpty(
            draft.measurementName,
            metadataValue(in: lookup, keys: RegistryMetadataAliasBook.aliases(for: .measurement))
        )
        let tempKey = ConditionFieldCatalog.temperatureID
        if draft.conditionValues[tempKey, default: ""].isEmpty,
           let v = metadataValue(in: lookup, keys: RegistryMetadataAliasBook.aliases(for: .temperature)) {
            draft.conditionValues[tempKey] = v
        }
        let deviceKey = ConditionFieldCatalog.deviceID
        if draft.conditionValues[deviceKey, default: ""].isEmpty,
           let v = metadataValue(in: lookup, keys: RegistryMetadataAliasBook.aliases(for: .device)) {
            draft.conditionValues[deviceKey] = v
        }
    }

    private func firstNonEmpty(_ candidates: String?...) -> String {
        for candidate in candidates {
            guard let candidate else { continue }
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return ""
    }

    private func metadataValue(in lookup: SampleRegistryLookupResult, keys: [String]) -> String? {
        for key in keys {
            for (existingKey, value) in lookup.metadata where existingKey.caseInsensitiveCompare(key) == .orderedSame {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }
}

struct AMRPHEAnalysisModuleExtension: AnalysisModuleExtension {
    func defaultResultSummary(for measurement: SpinLabDomain.Measurement) -> String {
        "AMR/PHE result placeholder for \(measurement.name)"
    }
}

// MARK: - 3ω AHE Extension Bundle

struct ThreeOmegaAHEWorkflowExtension: WorkflowExtension {
    let workflow: WorkflowKey = .threeOmega
}

struct ThreeOmegaAHEMetadataExtension: MetadataExtension {
    let workflow: WorkflowKey = .threeOmega
    private let ruleProvider: any SpinLabRuleProviding = SpinLabRuleProvider.shared

    func parseFilename(from fileURL: URL) -> SpinLabDomain.ParsedFilenameHints {
        // Delegate to the generic filename rule parser (handles .lvm, temperature, current).
        // Workflow ID is injected as "3w" to match WorkflowWorkspaceRegistry routing.
        let parser = FilenameRuleParser(ruleSet: ruleProvider.ruleSet())
        var hints = parser.parse(from: fileURL)
        if hints.workflowID == nil || hints.workflowID?.isEmpty == true {
            hints.workflowID = workflow.rawValue
        }
        return hints
    }

    func defaultConfirmationDraft(
        pending: SpinLabDomain.PendingImport,
        suggestedProjectName: String?,
        registryLookup: SampleRegistryLookupResult?,
        fallbackSampleID: String?
    ) -> PendingImportConfirmationDraft {
        PendingImportConfirmationDraft(
            batchName: pending.parsedHints.batchName ?? fallbackSampleID ?? "",
            sampleName: pending.parsedHints.sampleName ?? fallbackSampleID ?? "",
            measurementName: pending.parsedHints.measurementName ?? pending.fileName,
            workflowID: workflow.rawValue,
            conditionValues: seedConditionValues(from: pending.parsedHints),
            selectedExistingProjectName: suggestedProjectName ?? PendingImportConfirmationDraft.noProjectOption,
            newProjectName: ""
        )
    }
}

struct ThreeOmegaAHEAnalysisModuleExtension: AnalysisModuleExtension {
    func defaultResultSummary(for measurement: SpinLabDomain.Measurement) -> String {
        "3w result for \(measurement.name)"
    }
}

// MARK: - XY Rotation

struct XYRotationWorkflowExtension: WorkflowExtension {
    let workflow: WorkflowKey = .xyRotation
}

struct XYRotationMetadataExtension: MetadataExtension {
    let workflow: WorkflowKey = .xyRotation
    private let ruleProvider: any SpinLabRuleProviding = SpinLabRuleProvider.shared

    func parseFilename(from fileURL: URL) -> SpinLabDomain.ParsedFilenameHints {
        let parser = FilenameRuleParser(ruleSet: ruleProvider.ruleSet())
        var hints = parser.parse(from: fileURL)
        if hints.workflowID == nil || hints.workflowID?.isEmpty == true {
            hints.workflowID = workflow.rawValue
        }
        return hints
    }

    func defaultConfirmationDraft(
        pending: SpinLabDomain.PendingImport,
        suggestedProjectName: String?,
        registryLookup: SampleRegistryLookupResult?,
        fallbackSampleID: String?
    ) -> PendingImportConfirmationDraft {
        PendingImportConfirmationDraft(
            batchName: pending.parsedHints.batchName ?? fallbackSampleID ?? "",
            sampleName: pending.parsedHints.sampleName ?? fallbackSampleID ?? "",
            measurementName: pending.parsedHints.measurementName ?? pending.fileName,
            workflowID: workflow.rawValue,
            conditionValues: seedConditionValues(from: pending.parsedHints),
            selectedExistingProjectName: suggestedProjectName ?? PendingImportConfirmationDraft.noProjectOption,
            newProjectName: ""
        )
    }
}

struct XYRotationAnalysisModuleExtension: AnalysisModuleExtension {
    func defaultResultSummary(for measurement: SpinLabDomain.Measurement) -> String {
        "XY Rotation result for \(measurement.name)"
    }
}

// MARK: - RSM

struct RSMWorkflowExtension: WorkflowExtension {
    let workflow: WorkflowKey = .rsm
}

struct RSMMetadataExtension: MetadataExtension {
    let workflow: WorkflowKey = .rsm
    private let ruleProvider: any SpinLabRuleProviding = SpinLabRuleProvider.shared

    func parseFilename(from fileURL: URL) -> SpinLabDomain.ParsedFilenameHints {
        let parser = FilenameRuleParser(ruleSet: ruleProvider.ruleSet())
        var hints = parser.parse(from: fileURL)
        if hints.workflowID == nil || hints.workflowID?.isEmpty == true {
            hints.workflowID = workflow.rawValue
        }
        return hints
    }

    func defaultConfirmationDraft(
        pending: SpinLabDomain.PendingImport,
        suggestedProjectName: String?,
        registryLookup: SampleRegistryLookupResult?,
        fallbackSampleID: String?
    ) -> PendingImportConfirmationDraft {
        PendingImportConfirmationDraft(
            batchName: pending.parsedHints.batchName ?? fallbackSampleID ?? "",
            sampleName: pending.parsedHints.sampleName ?? fallbackSampleID ?? "",
            measurementName: pending.parsedHints.measurementName ?? pending.fileName,
            workflowID: workflow.rawValue,
            conditionValues: seedConditionValues(from: pending.parsedHints),
            selectedExistingProjectName: suggestedProjectName ?? PendingImportConfirmationDraft.noProjectOption,
            newProjectName: ""
        )
    }
}

struct RSMAnalysisModuleExtension: AnalysisModuleExtension {
    func defaultResultSummary(for measurement: SpinLabDomain.Measurement) -> String {
        "RSM result for \(measurement.name)"
    }
}

/// Seeds conditionValues from parsed filename hints using well-known field keys.
/// This is a best-effort mapping; the UI filters displayed fields by workflow definition.
private func seedConditionValues(from hints: SpinLabDomain.ParsedFilenameHints) -> [String: String] {
    ConditionFieldCatalog.conditionValues(from: hints)
}
