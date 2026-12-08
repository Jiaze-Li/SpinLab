import Foundation
import CryptoKit
import Observation
import SwiftUI
import SpinLabCore
import SpinLabDomain

@MainActor
@Observable
final class SpinLabAppState {

    // MARK: - Public stored properties

    var selectedArea: AppArea = .inbox {
        didSet { persistInteractionSnapshotIfReady(source: "selectedAreaChange") }
    }
    var inbox: InboxFeatureStore { inboxFeatureStore }
    var registry: RegistryFeatureStore { registryFeatureStore }
    var library: LibraryFeatureStore { libraryFeatureStore }
    var publish: PublishFeatureStore { publishFeatureStore }
    var workbench: WorkbenchFeatureStore { workbenchFeatureStore }
    var rulesPanel: RulesManagementStore { rulesPanelStore }
    var workflowDefinitions: [WorkflowDefinition] = []
    var activeAlert: AppAlertState?
    private(set) var appStateRevision: Int = 0
    var applyProgressState: ApplyProgressState = .init()
    let workflow: WorkflowKey

    // MARK: - Internal stored properties (cross-file extension access)

    let importPipeline: SpinLabImportPipeline
    let archivedRecordResolverService: ArchivedRecordResolverService
    let analysisModule: AnalysisModuleExtension
    let viewExtension: ViewExtension
    let libraryArchiveScan: LibraryArchiveScanService
    var sampleRegistry: SampleRegistryIndexing
    let inboxFeatureStore: InboxFeatureStore
    var registryFeatureStore: RegistryFeatureStore
    let libraryFeatureStore: LibraryFeatureStore
    let publishFeatureStore: PublishFeatureStore
    let workbenchFeatureStore: WorkbenchFeatureStore
    let appLogger = AppLogger.shared
    let interactionSnapshotCoordinator: InteractionSnapshotCoordinator
    var hasRestoredInteractionSnapshot = false
    @ObservationIgnored
    var isRulesWindowOpen = false
    @ObservationIgnored
    var hasPendingRulesUpdatedAlert = false
    var lastLibraryCacheValidationRootPath: String?
    var lastLibraryCacheValidationAt: Date?
    var phonePickupInFlight = false
    /// Phone Growth submissions waiting for the user's confirmation or discard (they stay in the cloud queue).
    var heldPhoneSubmissions: [HeldPhoneSubmission] = []
    let dataActor: any SpinLabDataActing
    let registryLifecycleService = RegistryLifecycleService()
    @ObservationIgnored
    var contentFingerprintCache: [String: String] = [:]
    @ObservationIgnored
    var isInteractionSnapshotFlushPending = false
    @ObservationIgnored
    var libraryImportedOriginalPathsCache: (rootPath: String, batchesFingerprint: String, paths: Set<String>)?
    let registryCoordinator = RegistryCoordinator()
    @ObservationIgnored
    lazy var registryFacade = RegistryFacade(
        libraryArchiveScan: libraryArchiveScan,
        registryLifecycleService: registryLifecycleService,
        registryCoordinator: registryCoordinator,
        dataActor: dataActor,
        appLogger: appLogger,
        currentLibrarySettings: { [weak self] in
            self?.libraryFeatureStore.librarySettings ?? .default
        },
        resolveRegistrySourceURL: { [weak self] in
            self?.resolveRegistrySourceURL()
        },
        onApplyRegistryContext: { [weak self] context in
            self?.applyLoadedRegistryContext(context)
        },
        onPresentError: { [weak self] error, title in
            self?.present(error: error, title: title)
        },
        onForwardLoad: { [weak self] url in
            self?.loadSampleRegistry(from: url)
        }
    )
    @ObservationIgnored
    lazy var inboxFacade = InboxFacade(
        inboxWorkflowService: inboxWorkflowService,
        inboxStore: inboxFeatureStore,
        inboxImportFilter: inboxImportFilter,
        importPipeline: importPipeline,
        existingImportedOriginalPaths: { [weak self] in
            self?.existingImportedOriginalPaths() ?? []
        },
        existingImportedContentFingerprints: { [weak self] in
            self?.existingImportedContentFingerprints() ?? []
        },
        existingImportedFileNames: { [weak self] in
            self?.existingImportedFileNames() ?? []
        },
        syncInboxWorkspaceToPendingImports: { [weak self] in
            self?.syncInboxWorkspaceToPendingImports()
        },
        persistInteractionSnapshotIfReady: { [weak self] in
            self?.persistInteractionSnapshotIfReady()
        },
        selectFirstImportedPendingAndFocusInbox: { [weak self] pendingID in
            guard let self else { return }
            self.selectedPendingImportID = pendingID
            self.selectedArea = .inbox
        },
        refreshRoutingRuleMetadata: { [weak self] in
            self?.refreshRoutingRuleMetadata(forceReload: true)
        },
        readInboxWorkspace: { [weak self] in
            self?.interactionValue(\.inboxWorkspaceByPendingID) ?? [:]
        },
        writeInboxWorkspace: { [weak self] workspace in
            self?.updateInteractionValue(\.inboxWorkspaceByPendingID, to: workspace, source: "inboxWorkspaceWrite")
        },
        recomputedParsedHints: { [weak self] pending in
            self?.recomputedParsedHints(for: pending) ?? pending.parsedHints
        },
        conditionDefinitions: { [weak self] in
            self?.workbenchFeatureStore.conditionDefinitionOptions ?? []
        },
        pendingDisplayDraft: { [weak self] pending in
            self?.pendingDisplayDraft(for: pending) ?? PendingImportConfirmationDraft(
                batchName: "",
                sampleName: "",
                measurementName: pending.fileName,
                workflowID: "",
                conditionValues: [:],
                selectedExistingProjectName: PendingImportConfirmationDraft.noProjectOption,
                newProjectName: ""
            )
        },
        bumpAppStateRevision: { [weak self] in
            self?.bumpAppStateRevision()
        },
        applySelected: { [weak self] in
            self?.performApplySelectedPendingImport()
        },
        applyAll: { [weak self] in
            self?.performApplyAllPendingImports()
        }
    )
    let libraryPreviewComputationService = LibraryPreviewComputationService()
    let libraryMutationService = LibraryMutationService()
    let coordinator = AppCoordinator()
    let applyCoordinator = ApplyCoordinator()
    let afmAutoPlotRunner = AFMAutoPlotRunner()
    let inboxArchiveApplyService = InboxArchiveApplyService()
    @ObservationIgnored
    lazy var archivedRecordDomainContext: SpinLabDomainContext = ArchivedRecordDomainContextAdapter(
        normalizedValueProvider: { [weak self] value in
            self?.normalized(value)
        },
        metadataValueProvider: { [weak self] lookup, keys in
            self?.archivedRecordResolverService.metadataValue(in: lookup, keys: keys)
        },
        canonicalProjectProvider: { [weak self] name in
            self?.workbenchFeatureStore.canonicalProject(named: name)
        },
        canonicalBatchProvider: { [weak self] name in
            self?.workbenchFeatureStore.canonicalBatch(named: name)
        },
        canonicalSampleProvider: { [weak self] name in
            self?.workbenchFeatureStore.canonicalSample(named: name)
        },
        canonicalDeviceProvider: { [weak self] name, sampleID in
            self?.workbenchFeatureStore.canonicalDevice(named: name, sampleID: sampleID)
        },
        canonicalMeasurementProvider: { [weak self] path in
            self?.workbenchFeatureStore.canonicalMeasurement(forSourcePath: path)
        },
        canonicalDatasetProvider: { [weak self] path in
            self?.workbenchFeatureStore.canonicalDataset(forSourcePath: path)
        },
        measurementNotesProvider: { [weak self] pending, draft, lookup in
            self?.archivedRecordResolverService.measurementNotes(
                for: pending,
                draft: draft,
                registryLookup: lookup
            ) ?? ""
        },
        defaultResultSummaryProvider: { [weak self] measurement in
            self?.analysisModule.defaultResultSummary(for: measurement) ?? ""
        }
    )

    // MARK: - Private stored properties

    private let persistence: SpinLabPersistence
    private let inboxRepository: InboxRepository
    private let libraryRepository: LibraryRepository
    private let inboxImportFilter: InboxImportFilterService
    private let saveLibrarySampleEditsUseCase = SaveLibrarySampleEditsUseCase()
    let rulesBookSettings: RulesBookSettings
    let isIsolatedLaunch: @Sendable () -> Bool
    let phoneAccessTokenProvider: @Sendable () -> any PhoneAccessTokenProviding
    let makePendingSampleTransport: @Sendable (PhoneAccessToken) -> any PendingSampleTransport
    let makePhoneOperationTransport: @Sendable (PhoneAccessToken) -> any PhoneOperationTransport
    private let inboxWorkflowService = InboxWorkflowService()
    @ObservationIgnored
    private lazy var rulesPanelStore: RulesManagementStore = {
        RulesManagementStore(
            onRulesSaved: { [weak self] in
                self?.refreshAfterRulesBookChange()
            },
            onSectionSaved: { [weak self] section in
                // The flag is read at save time, so tests, previews and isolated launches never publish.
                self?.publishFeatureStore.rulesSectionSaved(section)
            },
            rulesBookPaths: self.rulesBookSettings.rulesBookPaths
        )
    }()

    // MARK: - Init

    init(
        workflowBundle: WorkflowBundle = WorkflowRegistry.shared.defaultBundle(),
        environment: AppEnvironment = .live(),
        rulesBookSettings: RulesBookSettings,
        librarySettingsStore: LibrarySettingsStore = LibrarySettingsStore()
    ) {
        self.persistence = environment.persistence
        self.inboxRepository = InboxRepository(persistence: environment.persistence)
        self.libraryRepository = LibraryRepository(persistence: environment.persistence)
        self.workflow = workflowBundle.workflowExtension.workflow
        self.importPipeline = workflowBundle.importPipeline
        self.analysisModule = workflowBundle.analysisModule
        self.viewExtension = workflowBundle.viewExtension
        self.inboxImportFilter = environment.inboxImportFilter
        self.libraryArchiveScan = environment.libraryArchiveScan
        self.archivedRecordResolverService = ArchivedRecordResolverService(registrySubstrateRules: environment.registrySubstrateRules)
        self.rulesBookSettings = rulesBookSettings
        self.isIsolatedLaunch = environment.isIsolatedLaunch
        self.phoneAccessTokenProvider = environment.phoneAccessTokenProvider
        self.makePendingSampleTransport = environment.makePendingSampleTransport
        self.makePhoneOperationTransport = environment.makePhoneOperationTransport
        self.inboxFeatureStore = InboxFeatureStore(
            inboxRepository: self.inboxRepository,
            routingCapabilities: environment.routingCapabilities,
            ruleRuntime: environment.ruleRuntime
        )
        self.registryFeatureStore = RegistryFeatureStore()
        self.libraryFeatureStore = LibraryFeatureStore(librarySettingsStore: librarySettingsStore)
        self.publishFeatureStore = PublishFeatureStore(publisher: environment.webLibraryPublisher)
        let interactionMemory = InteractionMemoryStore(persistence: environment.persistence)
        self.interactionSnapshotCoordinator = InteractionSnapshotCoordinator(interactionMemory: interactionMemory)
        self.dataActor = environment.dataActor

        var sampleRegistry = environment.sampleRegistry

        if !sampleRegistry.isLoaded, let currentRegistryURL = environment.libraryArchiveScan.currentSampleRegistryFileURL() {
            sampleRegistry = XLSXPrefixSampleRegistryIndex.fromFileURL(currentRegistryURL, previewRowCount: 10)
        }
        self.sampleRegistry = sampleRegistry

        // Idempotent: the production entry point (SpinLabApp.init) already runs this before
        // constructing AppEnvironment.live() so rule-dependent environment objects are never
        // built from an unconfigured/fallback RuleLoader. Repeated here so every other caller
        // of this initializer (tests, previews, convenience inits) gets the same guarantee.
        rulesBookSettings.prepareAndConfigureRuleLoader()

        self.workbenchFeatureStore = WorkbenchFeatureStore(
            libraryRepository: self.libraryRepository,
            dataActor: environment.dataActor,
            workflowDefinitionStore: environment.workflowDefinitionStore
        )
        self.workflowDefinitions = self.workbenchFeatureStore.workflowDefinitions
        self.workbenchFeatureStore.onDefinitionsChanged = { [weak self] definitions in
            self?.workflowDefinitions = definitions
        }

        publishFeatureStore.selectedLibraryRootPath = { [weak self] in self?.libraryFeatureStore.librarySettings.rootPath }
        publishFeatureStore.selectedWebRepoPath = { [weak self] in self?.libraryFeatureStore.librarySettings.webLibraryRepoPath }

        libraryFeatureStore.configureFacade(
            mutationService: libraryMutationService,
            saveEditsUseCase: saveLibrarySampleEditsUseCase,
            appLogger: appLogger,
            resolveRegistrySourceURL: { [weak self] in
                self?.resolveRegistrySourceURL()
            },
            applyExistingIndex: { [weak self] index in
                self?.applyExistingIndex(index)
            },
            refreshActionablePreviewGroups: { [weak self] diff, baseline in
                self?.refreshActionablePreviewGroups(precomputedDiff: diff, baselineIndex: baseline)
            },
            commitLibraryMutation: { [weak self] rootURL, previewIndex in
                self?.commitLibraryMutation(rootURL: rootURL, previewIndex: previewIndex)
            },
            loadExistingDrawers: { [weak self] in
                self?.loadExistingDrawers()
            },
            presentError: { [weak self] error, title in
                self?.present(error: error, title: title)
            },
            persistInteractionSnapshot: { [weak self] in
                self?.persistInteractionSnapshotIfReady()
            },
            reloadSampleRegistry: { [weak self] in
                self?.reloadSampleRegistry()
            }
        )

        load()
        let initialLibrarySettings = libraryFeatureStore.librarySettings
        if let rootPath = initialLibrarySettings.rootPath, !rootPath.isEmpty {
            workbenchFeatureStore.analysisVault.configurePersistence(libraryRootPath: rootPath)
        }
        workbenchFeatureStore.trackerLibrarySettings = initialLibrarySettings
        workbenchFeatureStore.setLiveLibrarySettingsProvider { [weak self] in
            self?.libraryFeatureStore.librarySettings ?? .default
        }
        setupRepositoryProjectionTasks()
        migrateManagedMeasurementPathsToOriginalIfPossible()
        libraryArchiveScan.clearManagedMeasurementCopies()
        registryFeatureStore.applyPresentation(
            registryCoordinator.makePresentation(
                sampleRegistry: sampleRegistry,
                registryLifecycleService: registryLifecycleService
            )
        )
        refreshRoutingRuleMetadata(forceReload: false)
        wireNameConflictChecker()
        loadExistingDrawers()
        restoreInteractionSnapshot()
        notifyIfRoutingRulesChanged()
        refreshPendingDrawerMatches()
        libraryFeatureStore.refreshLibraryBackupMessage(formatSyncDate: { Self.syncStatusTimeFormatter.string(from: $0) })
        interactionSnapshotCoordinator.markReady()
        persistInteractionSnapshotIfReady(source: "appLaunchSettle")
        wireAutoPlotRecovery()
    }

    convenience init(
        workflowBundle: WorkflowBundle = WorkflowRegistry.shared.defaultBundle(),
        environment: AppEnvironment = .live()
    ) {
        self.init(
            workflowBundle: workflowBundle,
            environment: environment,
            rulesBookSettings: RulesBookSettings()
        )
    }

    convenience init(
        workflowBundle: WorkflowBundle = WorkflowRegistry.shared.defaultBundle(),
        persistence: SpinLabPersistence = LocalJSONPersistence(),
        inboxImportFilter: InboxImportFilterService = InboxImportFilterService(),
        libraryArchiveScan: LibraryArchiveScanService = LibraryArchiveScanService(),
        sampleRegistry: SampleRegistryIndexing = XLSXPrefixSampleRegistryIndex.fromEnvironment(previewRowCount: 10),
        registrySubstrateRules: any RegistrySubstrateRuleProviding = RegistrySubstrateRuleBook(),
        routingCapabilities: RoutingCapabilities = .live,
        ruleRuntime: any RuleRuntimeCapability = DefaultRuleRuntimeCapability()
    ) {
        self.init(
            workflowBundle: workflowBundle,
            environment: AppEnvironment(
                persistence: persistence,
                inboxImportFilter: inboxImportFilter,
                libraryArchiveScan: libraryArchiveScan,
                sampleRegistry: sampleRegistry,
                registrySubstrateRules: registrySubstrateRules,
                routingCapabilities: routingCapabilities,
                ruleRuntime: ruleRuntime,
                dataActor: SpinLabDataActor()
            )
        )
    }

    // MARK: - App state revision

    func bumpAppStateRevision() {
        appStateRevision &+= 1
    }

    func refreshAfterRulesBookChange() {
        // Canonical RuleLoader cache may already be fresh (e.g. RulesManagementStore.persist
        // reloads it before invoking onRulesSaved). loadCached() reuses that cache when its
        // content hash still matches disk, and only re-parses when it doesn't (e.g. after
        // configureRulesBook() invalidates the cache). Avoids re-parsing the rules book twice
        // for a single save.
        _ = RuleLoader.shared.loadCached()
        libraryFeatureStore.syncBatchPrefixesFromRulesBook()
        refreshRoutingRuleMetadata(forceReload: false)
        recomputeAllPendingParsedHints()
        workbenchFeatureStore.reloadWorkflowDefinitionsAfterRulesChange()
    }

    func configureRulesBook(at url: URL) {
        rulesBookSettings.configure(url: url)
        rulesBookSettings.prepareAndConfigureRuleLoader()
        rulesPanelStore.updateRulesBookPaths(rulesBookSettings.rulesBookPaths)
        refreshAfterRulesBookChange()
    }
}
