import Foundation
import SpinLabCore
import SpinLabDomain

/// Searches registered measurements in the Library Dataset catalog.
struct SearchWorkflowMeasurementsUseCase {
    func execute(
        query: WorkflowSearchQuery,
        settings: LibrarySettings = .default,
        libraryRootURL: URL,
        workflowDefinitions: [WorkflowDefinition] = [],
        fileManager: FileManager = .default,
        rootAccess: any LibraryRootAccessCapability = LibraryRootAccess()
    ) throws -> [WorkflowMeasurementSearchHit] {
        let parsed = parseQuery(query.rawText)
        let numericTermStrings = parsed.numericTerms.map { "\($0.field)=\($0.value)" }
        print("[SpinLab][Search] query=\"\(query.rawText)\" textTokens=\(parsed.textTokens) numericTerms=\(numericTermStrings)")

        let effectiveSettings = settings.rootPath == nil
            ? LibrarySettings(
                rootPath: libraryRootURL.path,
                rootBookmarkData: nil,
                backupPath: settings.backupPath,
                backupLastSyncedAt: settings.backupLastSyncedAt,
                allowedBatchPrefixes: settings.allowedBatchPrefixes,
                lastRefreshAt: settings.lastRefreshAt
            )
            : settings
        let sandboxed = LibraryRootAccess.isSandboxed()
        switch rootAccess.resolveRootURL(settings: effectiveSettings, sandboxed: sandboxed) {
        case .missingBookmark, .staleBookmark:
            throw AppError.validation("Please reselect Library Root.")
        case .fallback, .available:
            break
        }
        let displayNameByID = Dictionary(
            workflowDefinitions.map { (WorkflowKey.normalized($0.id), $0.displayName) },
            uniquingKeysWith: { first, _ in first }
        )
        // Hold the scope for both the layout check and the complete catalog read.
        return try rootAccess.withAccess(settings: effectiveSettings, sandboxed: sandboxed) { rootURL in
            guard fileManager.fileExists(atPath: rootURL.path) else {
                throw AppError.notFound("Library root not found at \(rootURL.path).")
            }
            switch LibraryLayoutRouter.resolve(rootURL: rootURL, fileManager: fileManager) {
            case .uninitialized: return []
            case let .invalid(error): throw error
            case .v2: break
            }
            let hits = try standardDatasetHits(
                rootURL: rootURL, textTokens: parsed.textTokens,
                numericTerms: parsed.numericTerms, displayNameByID: displayNameByID
            )
            print("[SpinLab][Search] matchedHits=\(hits.count)")
            return hits.sorted(by: compareHit)
        }
    }

    static func standardHit(summary: AnalysisDatasetSummary, displayName: String) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: "", measurementFilePath: "", sourceFilePath: "",
            workflowID: WorkflowKey.afm.rawValue, workflowDisplayName: displayName, workflowCanonicalID: WorkflowKey.afm.rawValue,
            batchID: summary.batchID, sampleKey: summary.sampleKey.isEmpty ? summary.sampleDisplayName : summary.sampleKey, sampleSubstrate: summary.substrate,
            conditions: [:], channels: summary.channelIDs, appliedAt: .distantPast,
            inputRef: .datasetV2(
                datasetID: summary.datasetID, sourceID: summary.sourceID, sampleUID: summary.sampleUID,
                originalFileName: summary.originalFileName, channelIDs: summary.channelIDs
            )
        )
    }

    /// A V2 hit from the public catalog. Workflow, conditions, channels and time come from the stored
    /// Source context (never from a path or file name); identity stays the Dataset ID.
    static func standardHit(
        entry: MeasurementCatalogEntry, registration: WorkbenchV2InputRegistration, displayName: String
    ) -> WorkflowMeasurementSearchHit {
        let channels = registration.channels(of: entry)
        let confirmedConditions = entry.conditionValues.filter { entry.conditions[$0.key]?.origin.isConfirmed == true }
        return WorkflowMeasurementSearchHit(
            sidecarPath: "", measurementFilePath: "", sourceFilePath: "",
            workflowID: registration.workflowID, workflowDisplayName: displayName,
            workflowCanonicalID: registration.workflowID,
            batchID: entry.batchID, sampleKey: entry.sampleKey.isEmpty ? entry.sampleDisplayName : entry.sampleKey, sampleSubstrate: entry.substrate,
            conditions: confirmedConditions,
            typedConditions: TypedConditionAccessor.typedConditions(from: confirmedConditions),
            channels: channels, appliedAt: entry.measuredAtDate ?? .distantPast,
            inputRef: .datasetV2(
                datasetID: entry.datasetID, sourceID: entry.sourceID, sampleUID: entry.sampleUID,
                originalFileName: entry.originalFileName, channelIDs: channels
            )
        )
    }

    /// V2 hits: identity is the Dataset ID. Only Datasets of a workflow the Workbench has registered
    /// (`WorkbenchV2InputRegistry`) are offered; Source-only Sources and unregistered workflows never
    /// appear. Text matching uses the workflow aliases, Sample key, batch, file name, conditions and
    /// channels; numeric terms use the owning Sample’s Growth records or earlier numeric tags.
    func standardDatasetHits(
        rootURL: URL,
        textTokens: [String],
        numericTerms: [(value: Double, field: String, fallbackToken: String)],
        displayNameByID: [String: String]
    ) throws -> [WorkflowMeasurementSearchHit] {
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let catalog = try service.listMeasurementCatalog(includeSourceOnly: false, rootURL: rootURL)
        var hits: [WorkflowMeasurementSearchHit] = []
        for entry in catalog.datasets {
            guard let registration = WorkbenchV2InputRegistry.registration(for: entry) else { continue }
            let displayName = displayNameByID[registration.workflowID] ?? registration.defaultDisplayName
            let hit = Self.standardHit(entry: entry, registration: registration, displayName: displayName)
            var tokens: Set<String> = []
            for value in [registration.workflowID, displayName, entry.batchID, entry.sampleDisplayName, hit.sampleKey, entry.substrate,
                          hit.sampleBatchAndSubstrate, entry.originalFileName] + hit.channels {
                appendSearchTokens(from: value, to: &tokens)
            }
            for (key, value) in hit.conditions {
                appendSearchTokens(from: key, to: &tokens)
                appendSearchTokens(from: value, to: &tokens)
            }
            let textOK = textTokens.allSatisfy { token in
                token.count >= 2 ? tokens.contains(where: { $0.hasPrefix(token) }) : tokens.contains(token)
            }
            guard textOK, Self.numericTermsSatisfied(numericTerms, sampleNumericTags: entry.sampleNumericTags, tokens: tokens, growthLayers: entry.growthLayers) else { continue }
            hits.append(hit)
        }
        return hits
    }

    /// Each numeric term must match the Sample tag within tolerance; a missing tag falls back to a text token.
    static func numericTermsSatisfied(
        _ terms: [(value: Double, field: String, fallbackToken: String)],
        sampleNumericTags: [String: Double], tokens: Set<String>, growthLayers: [[String: Double]]? = nil
    ) -> Bool {
        // Adopted Growth contract: every numeric term must hold in ONE layer; the legacy tags and text tokens are
        // no longer a second authority, so a missing Growth value never matches.
        if let growthLayers {
            guard !terms.isEmpty else { return true }
            let conditions = terms.map {
                GrowthSearchFacts.Condition(tagIDs: GrowthSearchFacts.tagIDs(forField: $0.field), expected: $0.value,
                                            tolerance: NumericUnitMap.tolerance(for: $0.value))
            }
            return GrowthSearchFacts.firstLayerSatisfying(conditions, layers: growthLayers) != nil
        }
        for term in terms {
            let tol = NumericUnitMap.tolerance(for: term.value)
            let actual: Double? = sampleNumericTags[term.field]
                ?? (term.field == "生长温度" ? sampleNumericTags["温度"] : nil)
            if let actual {
                if abs(actual - term.value) <= tol { continue }
                return false
            }
            if tokens.contains(term.fallbackToken) { continue }
            return false
        }
        return true
    }

    private func normalizeToken(_ value: String) -> String {
        let normalizedOmega = value
            .replacingOccurrences(of: "ω", with: "w")
            .replacingOccurrences(of: "Ω", with: "w")
            .lowercased()

        let parts = normalizedOmega
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        return parts.joined(separator: "")
    }

    private struct ParsedQuery {
        var textTokens: [String]
        var numericTerms: [(value: Double, field: String, fallbackToken: String)]
    }

    /// Parses raw query text into text tokens and numeric terms.
    /// Numeric terms are extracted from raw tokens BEFORE normalizeToken (to preserve decimals).
    private func parseQuery(_ rawText: String) -> ParsedQuery {
        let rawTokens = rawText.split(whereSeparator: \.isWhitespace).map(String.init)
        var textTokens: [String] = []
        var numericTerms: [(value: Double, field: String, fallbackToken: String)] = []

        for raw in rawTokens {
            if let parsed = NumericUnitMap.parse(raw) {
                numericTerms.append((value: parsed.value, field: parsed.field, fallbackToken: normalizeToken(raw)))
            } else {
                let normalized = normalizeToken(raw)
                if !normalized.isEmpty {
                    textTokens.append(normalized)
                }
            }
        }
        return ParsedQuery(textTokens: textTokens, numericTerms: numericTerms)
    }

    private func appendSearchTokens(from value: String, to tokens: inout Set<String>) {
        let whole = normalizeToken(value)
        if !whole.isEmpty {
            tokens.insert(whole)
        }

        let normalizedOmega = value
            .replacingOccurrences(of: "ω", with: "w")
            .replacingOccurrences(of: "Ω", with: "w")
            .lowercased()

        let parts = normalizedOmega
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .map(normalizeToken)
            .filter { !$0.isEmpty }

        for part in parts {
            tokens.insert(part)
        }
    }

    private func compareHit(_ lhs: WorkflowMeasurementSearchHit, _ rhs: WorkflowMeasurementSearchHit) -> Bool {
        if lhs.batchID != rhs.batchID {
            return lhs.batchID.localizedStandardCompare(rhs.batchID) == .orderedAscending
        }
        if lhs.sampleKey != rhs.sampleKey {
            return lhs.sampleKey.localizedStandardCompare(rhs.sampleKey) == .orderedAscending
        }
        return lhs.id < rhs.id
    }
}
