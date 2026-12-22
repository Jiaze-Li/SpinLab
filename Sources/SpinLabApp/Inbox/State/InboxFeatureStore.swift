import Foundation
import Observation
import SpinLabCore
import SpinLabDomain

struct ImportProgressState {
    var isRunning: Bool = false
    var totalCount: Int = 0
    var processedCount: Int = 0
    var currentFileName: String = ""
    var failedCount: Int = 0
}

@MainActor
@Observable
final class InboxFeatureStore: RoutingRuleMetadataRefreshing {
    var pendingImports: [SpinLabDomain.PendingImport]
    var selectedPendingImportID: UUID?
    private(set) var routingRuleVersion: Int = 0
    private(set) var routingRuleSourceLabel: String = "unknown"
    private(set) var routingRuleSourcePath: String = "unknown"
    private(set) var routingRuleFingerprint: String = "unknown"
    private(set) var routingRuleHashPrefix: String = "unknown"
    private(set) var routingSnapshotRevision: Int = 0
    var importProgressState: ImportProgressState = .init()
    var lastApplySummary: String? = nil
    /// Files of dropped folders the page discards (empty measurements, stray logs; #655), waiting for the user to
    /// confirm moving them to the Trash.
    private(set) var pendingDiscards: [InboxPageDiscardGroup] = []
    var lastDiscardSummary: String? = nil

    @ObservationIgnored
    let inboxRoutingState: InboxRoutingState

    @ObservationIgnored
    private let inboxRepository: InboxRepository
    @ObservationIgnored
    private let draftAudit: InboxDraftAuditRecorder
    @ObservationIgnored
    private var pendingImportsProjectionTask: Task<Void, Never>?
    @ObservationIgnored
    private var importTask: Task<Void, Never>?
    @ObservationIgnored
    private var bufferedPendingImportsProjection: [SpinLabDomain.PendingImport]?
    @ObservationIgnored
    private var isPendingImportsProjectionDrainScheduled = false

    init(
        inboxRepository: InboxRepository,
        routingCapabilities: RoutingCapabilities,
        ruleRuntime: any RuleRuntimeCapability,
        auditLogger: (any AuditLogging)? = nil
    ) {
        self.inboxRepository = inboxRepository
        self.draftAudit = InboxDraftAuditRecorder(auditLogger: auditLogger ?? AuditLogger.shared)
        self.pendingImports = inboxRepository.pendingImports
        self.selectedPendingImportID = inboxRepository.pendingImports.first?.id
        self.inboxRoutingState = InboxRoutingState(
            routingCapabilities: routingCapabilities,
            ruleRuntime: ruleRuntime
        )
    }

    deinit {
        pendingImportsProjectionTask?.cancel()
        importTask?.cancel()
    }

    func restoreInteraction(selectedPendingImportID: UUID?) {
        if let selectedPendingImportID,
           pendingImports.contains(where: { $0.id == selectedPendingImportID }) {
            self.selectedPendingImportID = selectedPendingImportID
        }
    }

    func pruneWorkspaceByValidPendingIDs(
        _ workspaceByPendingID: [String: InboxPendingWorkspaceState]
    ) -> [String: InboxPendingWorkspaceState] {
        let validPendingIDs = Set(pendingImports.map { InteractionSnapshotKeyCodec.dictionaryKey(for: $0.id) })
        return workspaceByPendingID.filter { key, _ in
            validPendingIDs.contains(key)
        }
    }

    func restoreRoutingDrafts(from workspaceByPendingID: [String: InboxPendingWorkspaceState]) {
        // Routing matching must not be driven by persisted interaction snapshot drafts.
        // Keep runtime routing drafts empty on restore so matching only uses current sample text.
        _ = workspaceByPendingID
        inboxRoutingState.restoreDrafts(from: [:])
    }

    func clearPendingState() {
        inboxRoutingState.clearPendingState()
    }

    func cancelPendingDiscards() {
        pendingDiscards.removeAll()
        lastDiscardSummary = nil
    }

    func clearPendingImports() {
        cancelPendingDiscards()
        selectedPendingImportID = nil
        clearPendingState()
        _ = replacePendingImports([])
    }

    @discardableResult
    func removeSelectedPendingImport() -> UUID? {
        guard let selectedID = selectedPendingImportID else {
            return nil
        }
        let updated = inboxRepository.performTransaction { pendingImports in
            pendingImports.removeAll { $0.id == selectedID }
        }
        applyPendingImportsProjection(updated)
        clearRoutingData(for: selectedID)
        return selectedID
    }

    func addPendingDiscards(_ groups: [InboxPageDiscardGroup]) {
        for group in groups {
            if let index = pendingDiscards.firstIndex(where: { $0.id == group.id }) {
                pendingDiscards[index].files += group.files.filter { file in !pendingDiscards[index].files.contains { $0.path == file.path } }
            } else {
                pendingDiscards.append(group)
            }
        }
        if !groups.isEmpty { lastDiscardSummary = nil }
    }

    func trashPendingDiscards(
        trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) {
        let outcome = InboxPageDiscardPlanner.trash(pendingDiscards, trash: trash)
        pendingDiscards = outcome.remaining
        lastDiscardSummary = outcome.summary
    }

    func clearRoutingData(for pendingID: UUID) {
        inboxRoutingState.clearRoutingData(for: pendingID)
    }

    func replacePendingImports(_ imports: [SpinLabDomain.PendingImport], persist: Bool = true) -> [SpinLabDomain.PendingImport] {
        let updated = inboxRepository.replacePendingImports(imports, persist: persist)
        applyPendingImportsProjection(updated)
        return updated
    }

    func importFiles(
        from urls: [URL],
        inboxImportFilter: InboxImportFilterService,
        importPipeline: SpinLabImportPipeline,
        excludedOriginalFilePaths: Set<String>,
        excludedContentFingerprints: Set<String>
    ) -> [SpinLabDomain.PendingImport] {
        let managedFiles = inboxImportFilter.importMeasurementFiles(
            from: urls,
            allowedFileExtensions: importPipeline.supportedFileExtensions,
            ignoredFileExtensions: importPipeline.ignoredFileExtensions,
            excludedOriginalFilePaths: excludedOriginalFilePaths,
            excludedContentFingerprints: excludedContentFingerprints
        )
        let imported = importPipeline.importFiles(managedFiles)
        guard !imported.isEmpty else {
            return []
        }

        var nextPendingImports = pendingImports
        nextPendingImports.insert(contentsOf: imported, at: 0)
        refreshPendingDrawerMatches(for: imported.map(\.id))
        _ = replacePendingImports(nextPendingImports)
        selectedPendingImportID = imported.first?.id
        return imported
    }

    func startImportFiles(
        from urls: [URL],
        inboxImportFilter: InboxImportFilterService,
        importPipeline: SpinLabImportPipeline,
        excludedOriginalFilePaths: Set<String>,
        excludedContentFingerprints: Set<String>,
        excludedFileNames: Set<String>,
        onCompleted: @escaping @MainActor ([SpinLabDomain.PendingImport]) -> Void
    ) {
        importTask?.cancel()

        // Phase 1 (sync): fast scan (path/file-name dedupe only) and initialize progress immediately.
        print("[PERF][inbox] importFiles enumerate/start")
        let scannedURLs = inboxImportFilter.scanMeasurementSourceFiles(
            from: urls,
            allowedFileExtensions: importPipeline.supportedFileExtensions,
            ignoredFileExtensions: importPipeline.ignoredFileExtensions,
            excludedOriginalFilePaths: excludedOriginalFilePaths,
            excludedFileNames: excludedFileNames
        )
        print("[PERF][inbox] importFiles enumerate/end count=\(scannedURLs.count)")
        guard !scannedURLs.isEmpty else {
            return
        }

        importProgressState = ImportProgressState(
            isRunning: true,
            totalCount: scannedURLs.count,
            processedCount: 0,
            currentFileName: scannedURLs[0].lastPathComponent,
            failedCount: 0
        )

        // Phase 2 (async): fingerprint on detached utility task, then parse one file at a time.
        importTask = Task { @MainActor [weak self] in
            defer { self?.importProgressState = .init() }

            var accumulated: [SpinLabDomain.PendingImport] = []
            accumulated.reserveCapacity(scannedURLs.count)
            var seenContentFingerprints = Set(excludedContentFingerprints.map { $0.lowercased() })

            for url in scannedURLs {
                guard !Task.isCancelled, let self else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                self.importProgressState.currentFileName = url.lastPathComponent

                let fingerprint = await Task.detached(priority: .utility) {
                    inboxImportFilter.contentFingerprint(for: url)
                }.value
                guard !Task.isCancelled else { return }

                if let fingerprint {
                    let normalizedFingerprint = fingerprint.lowercased()
                    let inserted = seenContentFingerprints.insert(normalizedFingerprint).inserted
                    if !inserted {
                        self.importProgressState.processedCount += 1
                        continue
                    }
                }

                let file = ImportedMeasurementFile(
                    fileName: url.lastPathComponent,
                    sourceFileURL: url,
                    originalFileURL: url
                )

                let parsed = importPipeline.importFiles([file])
                if parsed.isEmpty {
                    self.importProgressState.failedCount += 1
                } else {
                    accumulated.append(contentsOf: parsed)
                }
                self.importProgressState.processedCount += 1
            }

            guard !Task.isCancelled, let self, !accumulated.isEmpty else { return }

            var next = self.pendingImports
            next.insert(contentsOf: accumulated, at: 0)
            self.refreshPendingDrawerMatches(for: accumulated.map(\.id))
            _ = self.replacePendingImports(next)
            self.selectedPendingImportID = accumulated.first?.id
            onCompleted(accumulated)
        }
    }

    func recomputeAllPendingParsedHints(
        recomputeParsedHints: (SpinLabDomain.PendingImport) -> SpinLabDomain.ParsedFilenameHints
    ) -> [SpinLabDomain.PendingImport] {
        let recomputedPendingImports = pendingImports.map { pending in
            var next = pending
            next.parsedHints = recomputeParsedHints(pending)
            return next
        }
        clearPendingState()
        _ = replacePendingImports(recomputedPendingImports)
        refreshPendingDrawerMatches()
        return recomputedPendingImports
    }

    func projectPendingImports(_ imports: [SpinLabDomain.PendingImport]) {
        applyPendingImportsProjection(imports)
    }

    func setupProjectionTask(onProjected: @escaping @MainActor () -> Void) {
        pendingImportsProjectionTask?.cancel()
        pendingImportsProjectionTask = Task { [weak self] in
            guard let self else { return }
            for await imports in inboxRepository.pendingImportsStream {
                await MainActor.run {
                    self.bufferedPendingImportsProjection = imports
                    self.schedulePendingImportsProjectionDrainIfNeeded(onProjected: onProjected)
                }
            }
        }
    }

    func refreshPendingDrawerMatches(for pendingIDs: [UUID]? = nil) {
        inboxRoutingState.refreshPendingDrawerMatches(
            pendingImports: pendingImports,
            for: pendingIDs
        )
        routingSnapshotRevision &+= 1
    }

    func pendingRoutingSnapshot(for pending: SpinLabDomain.PendingImport) -> SpinLabDomain.PendingRoutingSnapshot {
        inboxRoutingState.pendingRoutingSnapshot(for: pending)
    }

    func cachedPendingRoutingSnapshot(for pendingID: UUID) -> SpinLabDomain.PendingRoutingSnapshot? {
        _ = routingSnapshotRevision
        return inboxRoutingState.cachedPendingRoutingSnapshot(for: pendingID)
    }

    func matchedExistingLibraryDrawer(sampleInput: String) -> String? {
        inboxRoutingState.matchedExistingLibraryDrawer(sampleInput: sampleInput)
    }

    func pendingRoutePresentation(
        for pending: SpinLabDomain.PendingImport,
        substrateWarning: String?
    ) -> PendingRoutePresentation {
        _ = routingSnapshotRevision
        return inboxRoutingState.pendingRoutePresentation(
            for: pending,
            substrateWarning: substrateWarning
        )
    }

    func previewPendingRoutePresentation(
        for pending: SpinLabDomain.PendingImport,
        routingDraft: PendingRoutingDraft,
        sampleName: String,
        substrateWarning: String?
    ) -> PendingRoutePresentation {
        inboxRoutingState.previewPendingRoutePresentation(
            for: pending,
            routingDraft: routingDraft,
            sampleName: sampleName,
            substrateWarning: substrateWarning
        )
    }

    func pendingRoutePresentationByID(
        substrateWarning: (SpinLabDomain.PendingImport) -> String?
    ) -> [UUID: PendingRoutePresentation] {
        _ = routingSnapshotRevision
        return inboxRoutingState.pendingRoutePresentationByID(
            pendingImports: pendingImports,
            substrateWarning: substrateWarning
        )
    }

    func pendingRoutePlan(for pending: SpinLabDomain.PendingImport) -> SpinLabDomain.RoutePlan {
        inboxRoutingState.pendingRoutePlan(for: pending)
    }

    func previewPendingRoutingSnapshot(
        for pending: SpinLabDomain.PendingImport,
        routingDraft: PendingRoutingDraft,
        sampleName: String
    ) -> SpinLabDomain.PendingRoutingSnapshot {
        inboxRoutingState.previewPendingRoutingSnapshot(
            for: pending,
            routingDraft: routingDraft,
            sampleName: sampleName
        )
    }

    func pendingRouteStatus(for pending: SpinLabDomain.PendingImport) -> SpinLabDomain.RouteStatus {
        inboxRoutingState.pendingRouteStatus(for: pending)
    }

    func hasSavedRoutingDraft(for pending: SpinLabDomain.PendingImport) -> Bool {
        inboxRoutingState.hasSavedRoutingDraft(for: pending)
    }

    func routingDraft(for pending: SpinLabDomain.PendingImport) -> PendingRoutingDraft {
        inboxRoutingState.routingDraft(for: pending)
    }

    func routingDraftBaseline(for pending: SpinLabDomain.PendingImport) -> PendingRoutingDraft {
        inboxRoutingState.routingDraftBaseline(for: pending)
    }

    func isRoutingDraftDirty(_ draft: PendingRoutingDraft, for pending: SpinLabDomain.PendingImport) -> Bool {
        inboxRoutingState.isRoutingDraftDirty(draft, for: pending)
    }

    /// The routing draft of each item, read on the main actor before an apply runs.
    func routingDrafts(for pendingImports: [SpinLabDomain.PendingImport]) -> [UUID: PendingRoutingDraft] {
        Dictionary(pendingImports.map { ($0.id, routingDraft(for: $0)) }, uniquingKeysWith: { first, _ in first })
    }

    /// Saving or reverting a draft is an edit-confirm action of the audit log (specs/01); Apply records the
    /// confirmation itself (`ApplyCoordinator`).
    func recordDraftEdit(
        _ action: InboxDraftAuditRecorder.Action,
        pending: SpinLabDomain.PendingImport,
        draft: PendingImportConfirmationDraft,
        routingDraft: PendingRoutingDraft,
        libraryRootURL: URL?
    ) {
        draftAudit.record(
            action, pending: pending, draft: draft, routingDraft: routingDraft,
            targets: InboxDraftAuditRecorder.targets(draft: draft, routeTargets: pendingRoutePlan(for: pending).targets),
            libraryRootURL: libraryRootURL
        )
    }

    func saveRoutingDraft(_ draft: PendingRoutingDraft, for pendingID: UUID) {
        inboxRoutingState.saveRoutingDraft(
            draft,
            for: pendingID,
            pendingImports: pendingImports
        )
        routingSnapshotRevision &+= 1
    }

    func applyPending(processedIDs: [UUID]) {
        guard !processedIDs.isEmpty else {
            return
        }

        let processedSet = Set(processedIDs)
        let updated = inboxRepository.performTransaction { pendingImports in
            pendingImports.removeAll { processedSet.contains($0.id) }
        }
        applyPendingImportsProjection(updated)
        for pendingID in processedSet {
            clearRoutingData(for: pendingID)
        }
    }

    @discardableResult
    func refreshRoutingRuleMetadata(forceReload: Bool) -> RuleLoader.LoadResult {
        let loadResult = inboxRoutingState.refreshRoutingRuleMetadata(forceReload: forceReload)
        routingRuleVersion = loadResult.metadata.schemaVersion
        routingRuleSourceLabel = loadResult.metadata.sourceLabel
        routingRuleSourcePath = loadResult.metadata.sourcePath
        routingRuleFingerprint = loadResult.metadata.fingerprint
        routingRuleHashPrefix = loadResult.metadata.contentHashPrefix8
        return loadResult
    }

    func rebuildDrawerMatchCandidates(from samples: [LibrarySample]) {
        inboxRoutingState.rebuildDrawerMatchCandidates(from: samples)
    }

    func clearDrawerMatchCandidates() {
        inboxRoutingState.clearDrawerMatchCandidates()
    }

    private func applyPendingImportsProjection(_ imports: [SpinLabDomain.PendingImport]) {
        pendingImports = imports
        if let selectedPendingImportID,
           !imports.contains(where: { $0.id == selectedPendingImportID }) {
            self.selectedPendingImportID = imports.first?.id
        } else if selectedPendingImportID == nil {
            selectedPendingImportID = imports.first?.id
        }
    }

    @MainActor
    private func schedulePendingImportsProjectionDrainIfNeeded(onProjected: @escaping @MainActor () -> Void) {
        scheduleProjectionDrainIfNeeded(
            scheduledFlag: \.isPendingImportsProjectionDrainScheduled,
            bufferedValue: \.bufferedPendingImportsProjection,
            apply: { [weak self] imports in
                guard let self else { return }
                self.applyPendingImportsProjection(imports)
                onProjected()
            }
        )
    }

    @MainActor
    private func scheduleProjectionDrainIfNeeded<T>(
        scheduledFlag: ReferenceWritableKeyPath<InboxFeatureStore, Bool>,
        bufferedValue: ReferenceWritableKeyPath<InboxFeatureStore, T?>,
        apply: @escaping @MainActor (T) -> Void
    ) {
        guard !self[keyPath: scheduledFlag] else {
            return
        }
        self[keyPath: scheduledFlag] = true
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            if let value = self[keyPath: bufferedValue] {
                apply(value)
                self[keyPath: bufferedValue] = nil
            }
            self[keyPath: scheduledFlag] = false
        }
    }
}
