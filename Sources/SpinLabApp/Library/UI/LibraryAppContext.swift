import Foundation
import SpinLabCore
import SpinLabDomain

/// What the Library area needs from the running app. App implements it; Library never names App's types.
@MainActor
protocol LibraryAppContext: AnyObject {
    var library: LibraryFeatureStore { get }
    var selectedArea: AppArea { get }
    var workflowDefinitions: [WorkflowDefinition] { get }
    /// The Workbench's workflow definitions, used when the app-level list is still empty.
    var workbenchWorkflowDefinitions: [WorkflowDefinition] { get }
    /// Changes whenever the Workbench saves AHE results, so the Library reloads what it shows.
    var aheResultPersistCount: Int { get }
    var isV2LibraryLayout: Bool { get }
    var v2LibraryRootURL: URL? { get }
    var heldPhoneSubmissions: [HeldPhoneSubmission] { get }
    var canReloadSampleRegistry: Bool { get }
    var autoPlotUnavailableReason: String? { get }
    /// The automatic-plot reports of this session, oldest first, and a counter that changes with them.
    var autoPlotReports: [AutoPlotReport] { get }
    var autoPlotReportVersion: Int { get }
    func latestAutoPlotReport(datasetID: String) -> AutoPlotReport?

    // Remembered Library view state (kept in the app's interaction snapshot).
    func libraryViewInteractionState() -> LibraryInteractionState
    func updateLibraryViewInteractionState(_ state: LibraryInteractionState, source: String)

    @discardableResult func navigate(to requested: AppRoutePath) -> NavigationOutcome
    func presentAlert(title: String, message: String)
    func exportAuditTrail(to destinationURL: URL) throws -> AppLogger.AuditTrailExportSummary

    // Library coordination
    func validateLibraryCacheOnAppear()
    func updateLibraryRoot(to url: URL)
    func syncLibraryFromRegistry()
    func syncLibraryBackup()
    func applyPreparedLibrarySyncReview()
    func applySelectedRegistryDiff(batchId: String?)
    func selectBrowserSample()
    func saveAndContinuePendingLibrarySelectionChange()
    func discardAndContinuePendingLibrarySelectionChange()
    func loadSampleRegistry(from url: URL)
    func reloadSampleRegistry()
    @discardableResult func createNativeSample(draft: CreateNativeSampleDraft) -> CreateNativeSampleOutcome
    @discardableResult func saveSampleNotes(sample: LibrarySample, notes: String) -> Bool
    @discardableResult func saveBatchGrowthEdits(_ updatedBatch: LibraryBatch) -> Bool
    func evaluateSampleEmptyCheck(sample: LibrarySample) -> LibrarySampleEmptyCheckResult
    @discardableResult func moveSampleToTrash(_ sample: LibrarySample) -> Bool
    @discardableResult func restoreSampleFromTrash(_ sample: LibrarySample) -> Bool
    @discardableResult func permanentlyDeleteTrashedSample(_ sample: LibrarySample) -> Bool
    @discardableResult func emptyTrash() -> Bool
    func pickUpPhoneSamples(manual: Bool)
    @discardableResult func confirmHeldPhoneSubmission(_ held: HeldPhoneSubmission, mergedNotes: String?) -> String?
    func discardHeldPhoneSubmission(_ held: HeldPhoneSubmission)

    // Growth
    func growthRulesResult() -> Result<GrowthRules, Error>
    func growthFormDefinition(typeID: String, rules: GrowthRules) -> GrowthFormDefinition?
    func loadGrowthRecord(batchID: String) -> GrowthBatchRecord?
    func growthParticipantStates(_ growth: LibraryGrowth, batchID: String) -> [String: GrowthParticipantState]
    @discardableResult func createNativeSamplesWithGrowth(
        drafts: [CreateNativeSampleDraft], growth: FirstGrowthRequest, rules: GrowthRules
    ) -> CreateSamplesWithGrowthOutcome
    func appendGrowth(_ submission: GrowthAppendSubmission, rules: GrowthRules) -> Result<GrowthCommitReceipt, GrowthCommitError>
    func editGrowth(_ submission: GrowthEditSubmission, rules: GrowthRules) -> Result<GrowthCommitReceipt, GrowthCommitError>
    func registryPrefill(forBatch batchID: String) -> RegistryPrefill?

    // Results and formal plots
    func libraryResultContext() -> (service: LibraryResultService, rootURL: URL)?
    func refreshLibraryAfterResultChange()
    func loadFormalPlotSummaries(sampleUID: String?) -> Result<[FormalPlotSummary], Error>
    func formalPlotThumbnail(plotID: String) -> Data?
    func planFormalPlotDeletion(plotID: String) -> Result<PermanentDeletionPlan, Error>
    func commitFormalPlotDeletion(plotID: String, plan: PermanentDeletionPlan) -> Result<PermanentDeletionResult, Error>
    func exportFormalPlotPDF(plotID: String, suggestedName: String) -> String?
    @discardableResult func openFormalPlotInWorkbench(plotID: String) -> String?

    // Automatic AFM plots
    func loadAutoPlotPreset() async -> Result<AFMAutoPlotPresetLoad, Error>
    func applyAutoPlotPreset(_ draft: AFMAutoPlotPreset) async -> Result<AFMAutoPlotPreset, Error>
    func setAutoPlotEnabled(_ enabled: Bool) async -> Result<AFMAutoPlotPreset, Error>
    func autoPlotDraftFromWorkbench() -> AFMAutoPlotPreset?
    func runAutoPlot(datasetID: String)

    /// Automatic 3ω plots (#452) of the open standard Library, or nil when none is open.
    var threeOmegaAutoPlotPresets: (any AutoPlotPresetEditing)? { get }

    // Standard (V2) Library assets
    func loadV2SourceGroups(for sample: LibrarySample) -> Result<[SampleSourceGroup], Error>
    func loadV2SourceStatuses(for sample: LibrarySample) -> [String: SourceStatusSummary]
    func loadV2MappingChoices(sourceID: String, fileName: String) -> [CorrectionProfileChoice]
    func loadV2AFMDataset(datasetID: String) -> Result<LoadedDataset<CanonicalAFMDataset>, Error>
    func loadV2CorrectionState(sourceID: String, datasetID: String) -> Result<DatasetCorrectionState, Error>
    func loadV2SourceContext(sourceID: String) -> (context: SourceContextRecord?, channels: [EffectiveChannel]?, scienceLocked: Bool)
    func amendV2SourceContext(sourceID: String, changes: SourceContextAmendment) -> Result<SourceAmendmentReceipt, Error>
    func previewV2Correction(_ request: DatasetCorrectionRequest, fileName: String) -> Result<DatasetCorrectionPreview, Error>
    func applyV2Correction(
        _ request: DatasetCorrectionRequest, fileName: String, operationID: String
    ) -> Result<DatasetCorrectionReceipt, Error>
    func restandardizeV2Source(
        sourceID: String, sample: LibrarySample, mappingProfileID: String?
    ) -> Result<StandardizationResult, Error>
    func planV2AssetDeletion(target: LibraryAssetService.AssetDeletionTarget) -> Result<PermanentDeletionPlan, Error>
    @discardableResult func commitV2AssetDeletion(
        target: LibraryAssetService.AssetDeletionTarget, plan: PermanentDeletionPlan, operationPrefix: String
    ) -> Result<PermanentDeletionResult, Error>
    var v2ActiveSamplesByBatch: [(batchId: String, samples: [LibrarySample])] { get }
    func planV2PermanentSampleDeletion(samples: [LibrarySample]) -> Result<PermanentDeletionPlan, Error>
    @discardableResult func commitV2PermanentSampleDeletion(
        plan: PermanentDeletionPlan, operationPrefix: String, successMessage: (PermanentDeletionResult) -> String
    ) -> Bool
}

/// One workflow's automatic-plot preset as the Library sheet edits it (#452). The values are the workflow's
/// own (taken from its Workbench page), so the Library only sees an overview and an opaque draft.
@MainActor
protocol AutoPlotPresetEditing {
    /// The applied preset, nil when none was applied; an unreadable file is an error that says why.
    func load() async -> Result<AutoPlotPresetOverview?, Error>
    /// The Workbench page's current settings; nothing is applied until `apply`.
    func draftFromWorkbench() -> AutoPlotPresetDraft?
    func apply(_ draft: AutoPlotPresetDraft, enabled: Bool) async -> Result<AutoPlotPresetOverview, Error>
    func setEnabled(_ enabled: Bool) async -> Result<AutoPlotPresetOverview, Error>
}
