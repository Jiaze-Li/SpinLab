import Foundation
import SpinLabCore
import SpinLabDomain

/// Finds a workflow's hits among Library measurement files and standard Datasets.
struct SearchWorkflowMeasurementsUseCase {
    private let sampleKeyNormalizer: SampleKeyNormalizer

    init(sampleKeyNormalizer: SampleKeyNormalizer = SampleKeyNormalizer()) {
        self.sampleKeyNormalizer = sampleKeyNormalizer
    }

    func execute(
        query: WorkflowSearchQuery,
        settings: LibrarySettings = .default,
        libraryRootURL: URL,
        workflowDefinitions: [WorkflowDefinition] = [],
        fileManager: FileManager = .default,
        libraryAccess: any LibraryAccessCapability = LibraryStore(),
        sidecarBulkReader: any LibrarySidecarBulkReaderCapability = LibrarySidecarBulkReader(),
        rootAccess: any LibraryRootAccessCapability = LibraryRootAccess()
    ) throws -> [WorkflowMeasurementSearchHit] {
        guard fileManager.fileExists(atPath: libraryRootURL.path) else {
            throw AppError.notFound("Library root not found at \(libraryRootURL.path).")
        }

        let parsed = parseQuery(query.rawText)
        let numericTermStrings = parsed.numericTerms.map { "\($0.field)=\($0.value)" }
        print("[SpinLab][Search] query=\"\(query.rawText)\" textTokens=\(parsed.textTokens) numericTerms=\(numericTermStrings)")

        let effectiveSettings = settings.rootPath == nil
            ? LibrarySettings(
                rootPath: libraryRootURL.path,
                rootBookmarkData: nil,
                registryInternalPath: settings.registryInternalPath,
                registrySourcePath: settings.registrySourcePath,
                backupPath: settings.backupPath,
                backupLastSyncedAt: settings.backupLastSyncedAt,
                allowedBatchPrefixes: settings.allowedBatchPrefixes,
                lastRefreshAt: settings.lastRefreshAt
            )
            : settings
        let sandboxed = LibraryRootAccess.isSandboxed()
        let rootResolution = rootAccess.resolveRootURL(settings: effectiveSettings, sandboxed: sandboxed)
        let resolvedLibraryRootURL: URL
        switch rootResolution {
        case .available(let rootURL), .staleBookmark(let rootURL), .fallback(let rootURL):
            resolvedLibraryRootURL = rootURL
        case .missingBookmark:
            throw AppError.validation("Please reselect Library Root.")
        }
        if case .fallback(let rootURL) = rootResolution {
            print("[SpinLab][Search] warning=fallback path access used for \(rootURL.path)")
        }
        if case .staleBookmark = rootResolution {
            throw AppError.validation("Please reselect Library Root.")
        }

        // Load library index for numeric matching and trashed-sample exclusion (graceful: empty if missing)
        let indexContext = loadIndexContext(libraryRootURL: resolvedLibraryRootURL, libraryAccess: libraryAccess)
        let numericTagsBySampleKey = indexContext.numericTagsBySampleKey
        let trashedSampleKeys = indexContext.trashedSampleKeys

        // Security-scoped access must stay active for the full bulk enumeration + sidecar
        // decode, not just the directory listing — otherwise reads beyond the initial
        // enumeration can silently fail once the scope is released.
        let bulkResult = rootAccess.withAccess(settings: effectiveSettings, sandboxed: sandboxed) { scopedRootURL in
            sidecarBulkReader.enumerateSidecars(rootURL: scopedRootURL, fileManager: fileManager)
        }
        print("[SpinLab][Search] scannedSidecars=\(bulkResult.records.count + bulkResult.diagnostics.skippedCount)")
        if bulkResult.diagnostics.skippedCount > 0 {
            print("[SpinLab][Search] warning=skipped \(bulkResult.diagnostics.skippedCount) corrupt/unreadable sidecar(s)")
        }
        if bulkResult.records.isEmpty {
            print("[SpinLab][Search] warning=no sidecars discovered under \(resolvedLibraryRootURL.path)")
        }

        let displayNameByID = Dictionary(
            workflowDefinitions.map { ($0.id.lowercased(), $0.displayName) },
            uniquingKeysWith: { first, _ in first }
        )

        var hits: [WorkflowMeasurementSearchHit] = []
        hits.reserveCapacity(bulkResult.records.count)

        for record in bulkResult.records {
            let (hit, resolvedWorkflowID) = buildHit(sidecar: record.sidecar, sidecarURL: record.sidecarURL, displayNameByID: displayNameByID)
            let legacySampleKey = parsePathInfo(sidecarURL: record.sidecarURL).legacySampleKey
            if trashedSampleKeys.contains(hit.sampleKey) || trashedSampleKeys.contains(legacySampleKey) {
                continue
            }
            let sampleNumericTags = numericTagsBySampleKey[hit.sampleKey] ?? [:]
            if matches(hit: hit, resolvedWorkflowID: resolvedWorkflowID, textTokens: parsed.textTokens, numericTerms: parsed.numericTerms, sampleNumericTags: sampleNumericTags) {
                hits.append(hit)
            }
        }
        // Standard (V2) AFM Datasets come from the asset database in one batched query; they have no sidecar.
        if case .v2 = LibraryLayoutRouter.resolve(rootURL: resolvedLibraryRootURL, fileManager: fileManager) {
            let v2Hits = try standardDatasetHits(
                rootURL: resolvedLibraryRootURL, libraryAccess: libraryAccess, textTokens: parsed.textTokens,
                numericTerms: parsed.numericTerms, displayNameByID: displayNameByID
            )
            hits.append(contentsOf: v2Hits)
        }
        print("[SpinLab][Search] matchedHits=\(hits.count)")

        return hits.sorted(by: compareHit)
    }

    static func standardHit(summary: AnalysisDatasetSummary, displayName: String) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: "", measurementFilePath: "", sourceFilePath: "",
            workflowID: "afm", workflowDisplayName: displayName, workflowCanonicalID: "afm",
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
    /// channels; numeric terms follow the V1 rule against the owning Sample's numeric tags.
    func standardDatasetHits(
        rootURL: URL,
        libraryAccess: any LibraryAccessCapability,
        textTokens: [String],
        numericTerms: [(value: Double, field: String, fallbackToken: String)],
        displayNameByID: [String: String]
    ) throws -> [WorkflowMeasurementSearchHit] {
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let catalog = try service.listMeasurementCatalog(rootURL: rootURL)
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

    private func buildHit(sidecar: SpinLabFileSidecar, sidecarURL: URL, displayNameByID: [String: String]) -> (hit: WorkflowMeasurementSearchHit, resolvedWorkflowID: String) {
        let pathInfo = parsePathInfo(sidecarURL: sidecarURL)
        // resolvedWorkflowID: from sidecar only — never falls back to folder path.
        // workflowID: may fall back to folder for display purposes only.
        let resolvedWorkflowID = sidecar.resolvedWorkflow
        let workflowID = firstNonEmpty(sidecar.resolvedWorkflow, pathInfo.workflowFolder) ?? ""
        let workflowCanonicalID = canonicalWorkflowID(from: workflowID, displayName: sidecar.workflowDisplayName)
        let workflowDisplayName = preferredWorkflowDisplayName(
            sidecarDisplayName: sidecar.workflowDisplayName,
            workflowID: workflowID,
            canonicalID: workflowCanonicalID,
            displayNameByID: displayNameByID
        )

        // Ownership (Phase 2): sidecar.sampleKey is the canonical TestRecord identity
        // (Phase 1) and wins whenever present — it is never re-normalized here. Only
        // sidecars written before Phase 1 (sampleKey == nil) fall back to the legacy
        // path-derived + renormalized value.
        let sampleKey = sidecar.sampleKey ?? pathInfo.legacySampleKey

        let hit = WorkflowMeasurementSearchHit(
            sidecarPath: sidecarURL.path,
            measurementFilePath: measurementFilePath(fromSidecarURL: sidecarURL),
            sourceFilePath: sidecar.sourceFilePath,
            workflowID: workflowID,
            workflowDisplayName: workflowDisplayName,
            workflowCanonicalID: workflowCanonicalID,
            batchID: pathInfo.batchID,
            sampleKey: sampleKey,
            sampleSubstrate: sampleSubstrate(from: sampleKey),
            conditions: sidecar.effectiveConditions,
            typedConditions: TypedConditionAccessor.typedConditions(from: sidecar.effectiveConditions),
            channels: sidecar.channels,
            appliedAt: sidecar.appliedAt,
            measurementTimestamp: sidecar.measurementTimestamp
        )
        return (hit: hit, resolvedWorkflowID: resolvedWorkflowID)
    }

    private func preferredWorkflowDisplayName(
        sidecarDisplayName: String,
        workflowID: String,
        canonicalID: String,
        displayNameByID: [String: String]
    ) -> String {
        // Look up from registry definitions (case-insensitive via lowercased key).
        if let registryName = displayNameByID[workflowID.lowercased()]
            ?? displayNameByID[canonicalID.lowercased()],
           !registryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return registryName
        }

        let trimmedSidecar = sidecarDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSidecar.isEmpty {
            return trimmedSidecar
        }

        let trimmedID = workflowID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedID.isEmpty ? canonicalID.uppercased() : trimmedID
    }

    private func measurementFilePath(fromSidecarURL sidecarURL: URL) -> String {
        let suffix = ".spinlab.json"
        guard sidecarURL.lastPathComponent.hasSuffix(suffix) else {
            return sidecarURL.deletingPathExtension().path
        }
        let baseName = String(sidecarURL.lastPathComponent.dropLast(suffix.count))
        return sidecarURL.deletingLastPathComponent().appending(path: baseName).path
    }

    private func matches(
        hit: WorkflowMeasurementSearchHit,
        resolvedWorkflowID: String,
        textTokens: [String],
        numericTerms: [(value: Double, field: String, fallbackToken: String)],
        sampleNumericTags: [String: Double]
    ) -> Bool {
        if textTokens.isEmpty && numericTerms.isEmpty { return true }

        let searchableTokens = searchTokens(for: hit, resolvedWorkflowID: resolvedWorkflowID)

        // Text tokens: all must match. Tokens of length >= 2 may match by prefix;
        // single-character tokens remain exact-only to avoid overly broad matches.
        let textOK = textTokens.allSatisfy { queryToken in
            if queryToken.count >= 2 {
                return searchableTokens.contains(where: { $0.hasPrefix(queryToken) })
            }
            return searchableTokens.contains(queryToken)
        }
        guard textOK else { return false }

        // Numeric terms: each must match via tolerance OR fall back to text matching
        guard Self.numericTermsSatisfied(numericTerms, sampleNumericTags: sampleNumericTags, tokens: searchableTokens) else { return false }

        return true
    }

    private func searchTokens(for hit: WorkflowMeasurementSearchHit, resolvedWorkflowID: String) -> Set<String> {
        // Workflow tokens are only included when the workflow identity comes from sidecar metadata.
        // pathInfo.workflowFolder (path-derived) is intentionally excluded to prevent folder names
        // from matching queries that should only match real workflow identities.
        var workflowValues: [String] = []
        var workflowTokens: [String] = []
        if !resolvedWorkflowID.isEmpty {
            let resolvedCanonical = canonicalWorkflowID(from: resolvedWorkflowID, displayName: hit.workflowDisplayName)
            workflowValues = [resolvedWorkflowID, hit.workflowDisplayName, resolvedCanonical]
            workflowTokens = workflowAliases(
                canonicalID: resolvedCanonical,
                workflowID: resolvedWorkflowID,
                workflowDisplayName: hit.workflowDisplayName
            )
        }

        let baseValues: [String] = workflowValues + [
            hit.batchID,
            hit.sampleKey,
            hit.sampleSubstrate,
            hit.sampleBatchAndSubstrate
        ] + workflowTokens + hit.channels

        var tokens: Set<String> = []
        for value in baseValues {
            appendSearchTokens(from: value, to: &tokens)
        }

        for (key, value) in hit.conditions {
            appendSearchTokens(from: key, to: &tokens)
            appendSearchTokens(from: value, to: &tokens)
        }

        return tokens
    }

    private func workflowAliases(canonicalID: String, workflowID: String, workflowDisplayName: String) -> [String] {
        let normalizedWorkflowID = normalizeToken(workflowID)
        let normalizedDisplayName = normalizeToken(workflowDisplayName)
        return [normalizedWorkflowID, normalizedDisplayName, canonicalID]
    }

    private func canonicalWorkflowID(from workflowID: String, displayName: String) -> String {
        return workflowID
    }

    /// batchID and workflowFolder are always path-derived (Library directory layout owns
    /// them; the sidecar carries no independent claim to either). legacySampleKey is
    /// ONLY a fallback for sidecars written before Phase 1 (sidecar.sampleKey == nil) —
    /// current sidecars must use sidecar.sampleKey verbatim and must never be routed
    /// through this parsing/renormalization path.
    private func parsePathInfo(sidecarURL: URL) -> (batchID: String, legacySampleKey: String, workflowFolder: String) {
        let components = sidecarURL.pathComponents
        let normalizedComponents = components.map { $0.lowercased() }

        let batchID: String = {
            guard let batchesIndex = normalizedComponents.firstIndex(of: "batches"),
                  batchesIndex + 2 < components.count else {
                return ""
            }
            return components[batchesIndex + 2]
        }()

        let rawSampleFolderName: String = {
            guard let samplesIndex = normalizedComponents.firstIndex(of: "samples"),
                  samplesIndex + 1 < components.count else {
                return ""
            }
            return components[samplesIndex + 1]
        }()

        let workflowFolder: String = {
            guard let measurementsIndex = normalizedComponents.firstIndex(of: "measurements"),
                  measurementsIndex + 1 < components.count else {
                return ""
            }
            return components[measurementsIndex + 1]
        }()

        let legacySampleKey = sampleKeyNormalizer.canonicalOrOriginal(
            from: rawSampleFolderName,
            fallbackBatchID: batchID,
            fallbackSampleTags: fallbackSampleTags(from: rawSampleFolderName)
        )
        return (batchID: batchID, legacySampleKey: legacySampleKey, workflowFolder: workflowFolder)
    }

    private func sampleSubstrate(from sampleKey: String) -> String {
        if let descriptor = SampleSemanticDescriptor.fromSampleKey(sampleKey) {
            let material = descriptor.material ?? ""
            let orientation = descriptor.orientation ?? ""
            return "\(material)\(orientation)"
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let tokens = sampleKey.split(separator: "|").map(String.init)
        guard tokens.count >= 3 else {
            return ""
        }
        return tokens[2]
    }

    private func fallbackSampleTags(from sampleKey: String) -> [String] {
        if sampleKey.contains("|") {
            return sampleKey
                .split(separator: "|", omittingEmptySubsequences: false)
                .dropFirst()
                .map(String.init)
                .flatMap { SampleTokenization.matchingTokens(from: $0) }
        }
        return SampleTokenization.matchingTokens(from: sampleKey)
    }

    private func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            guard let value else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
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

    private func loadIndexContext(
        libraryRootURL: URL,
        libraryAccess: any LibraryAccessCapability
    ) -> (numericTagsBySampleKey: [String: [String: Double]], trashedSampleKeys: Set<String>) {
        guard let index = libraryAccess.loadIndex(from: libraryRootURL) else { return ([:], []) }
        let batchesByID = Dictionary(index.batches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var map: [String: [String: Double]] = [:]
        map.reserveCapacity(index.samples.count)
        var trashed: Set<String> = []
        let store = LibraryStore()
        for sample in index.samples {
            var merged = sample.numericTags
            if let batch = batchesByID[sample.batchId] {
                for (key, value) in batch.numericTags {
                    merged[key] = value
                }
            }
            if !merged.isEmpty {
                map[sample.id] = merged
            }
            if sample.isTrashed {
                trashed.insert(sample.id)
                trashed.insert(store.sanitizedPathComponent(sample.id))
            }
        }
        return (map, trashed)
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
        if lhs.measurementFilePath != rhs.measurementFilePath {
            return lhs.measurementFilePath.localizedStandardCompare(rhs.measurementFilePath) == .orderedAscending
        }
        return lhs.id < rhs.id
    }
}
