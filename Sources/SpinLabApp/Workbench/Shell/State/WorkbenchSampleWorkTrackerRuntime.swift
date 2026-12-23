import Foundation
import SpinLabDomain

/// Owns the loading state of the Sample Work Tracker and the 3ω batch overview.
@MainActor
@Observable
final class WorkbenchSampleWorkTrackerRuntime {
    private(set) var summaries: [SampleWorkSummary] = []
    /// 3ω coverage facts by Sample key, read from the Library with each refresh; never stored.
    private(set) var coverageBySample: [String: ThreeOmegaCoverageFacts] = [:]
    /// Scoped 2ω / 3ω batch-screening overview computed from standard Datasets; never stored.
    private(set) var threeOmegaOverview = ThreeOmegaBatchOverview.Snapshot(
        activeScope: .merged, scopeChoices: [], rows: []
    )
    private(set) var recentImportSourceIDs: Set<String> = []
    private var recentImportRootPath: String?
    private var activeImportQueueOpen: Bool = false
    private var requestedThreeOmegaScope: ThreeOmegaBatchOverview.ScopeKind?
    private(set) var isRefreshing: Bool = false
    private(set) var lastRefreshAt: Date? = nil
    private(set) var lastErrorMessage: String? = nil

    private let hitsProvider: @Sendable () async throws -> [WorkflowMeasurementSearchHit]
    private let workflowColumnsProvider: @Sendable () -> [BuildSampleWorkSummariesUseCase.WorkflowColumn]
    private let chartLinkedBasenamesForSample: @Sendable (String) async throws -> Set<String>
    private let coverageProvider: @Sendable () async -> [ThreeOmegaCoverageFacts]
    private let overviewProvider: @Sendable (Set<String>, ThreeOmegaBatchOverview.ScopeKind?) async -> ThreeOmegaBatchOverview.Snapshot
    private let libraryRootPathProvider: @MainActor () -> String?
    private let recentImportDefaults: UserDefaults

    /// Counts refreshes; a slow coverage read of an older refresh must not overwrite a newer one's facts.
    @ObservationIgnored
    private var refreshGeneration = 0
    @ObservationIgnored
    private var pendingRefreshAfterCurrent = false

    @ObservationIgnored
    var refreshTask: Task<Void, Never>?

    init(
        hitsProvider: @escaping @Sendable () async throws -> [WorkflowMeasurementSearchHit],
        workflowColumnsProvider: @escaping @Sendable () -> [BuildSampleWorkSummariesUseCase.WorkflowColumn],
        chartLinkedBasenamesForSample: @escaping @Sendable (String) async throws -> Set<String>,
        coverageProvider: @escaping @Sendable () async -> [ThreeOmegaCoverageFacts] = { [] },
        overviewProvider: @escaping @Sendable (Set<String>, ThreeOmegaBatchOverview.ScopeKind?) async -> ThreeOmegaBatchOverview.Snapshot = { _, _ in
            ThreeOmegaBatchOverview.Snapshot(activeScope: .merged, scopeChoices: [], rows: [])
        },
        libraryRootPathProvider: @escaping @MainActor () -> String? = { nil },
        recentImportDefaults: UserDefaults = .standard
    ) {
        self.hitsProvider = hitsProvider
        self.workflowColumnsProvider = workflowColumnsProvider
        self.chartLinkedBasenamesForSample = chartLinkedBasenamesForSample
        self.coverageProvider = coverageProvider
        self.overviewProvider = overviewProvider
        self.libraryRootPathProvider = libraryRootPathProvider
        self.recentImportDefaults = recentImportDefaults
    }

    private func recentImportStorageKey(for rootPath: String) -> String {
        "spinlab.workbench.recentImportSourceIDs.\(rootPath)"
    }

    private func syncRecentImportFromPersistence() {
        guard let rootPath = libraryRootPathProvider(), !rootPath.isEmpty else { return }
        if recentImportRootPath == rootPath { return }
        recentImportRootPath = rootPath
        activeImportQueueOpen = false
        let saved = recentImportDefaults.stringArray(forKey: recentImportStorageKey(for: rootPath)) ?? []
        recentImportSourceIDs = Set(saved)
    }

    private func persistRecentImport() {
        guard let rootPath = recentImportRootPath ?? libraryRootPathProvider(), !rootPath.isEmpty else { return }
        recentImportRootPath = rootPath
        recentImportDefaults.set(recentImportSourceIDs.sorted(), forKey: recentImportStorageKey(for: rootPath))
    }

    func recordRecentImport(sourceIDs: Set<String>, queueStillHasPending: Bool = false) {
        guard !sourceIDs.isEmpty else { return }
        syncRecentImportFromPersistence()
        if activeImportQueueOpen {
            recentImportSourceIDs.formUnion(sourceIDs)
        } else {
            recentImportSourceIDs = sourceIDs
        }
        activeImportQueueOpen = queueStillHasPending
        persistRecentImport()
        requestedThreeOmegaScope = .activeRound
        refresh(userInitiated: true)
    }

    func setThreeOmegaScope(_ scope: ThreeOmegaBatchOverview.ScopeKind) {
        syncRecentImportFromPersistence()
        guard requestedThreeOmegaScope != scope || threeOmegaOverview.activeScope != scope else { return }
        requestedThreeOmegaScope = scope
        let generation = refreshGeneration
        let recent = recentImportSourceIDs
        Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let snapshot = await self.overviewProvider(recent, scope)
            guard generation == self.refreshGeneration else { return }
            self.threeOmegaOverview = snapshot
        }
    }

    func refresh(userInitiated: Bool = false) {
        if isRefreshing {
            if userInitiated { pendingRefreshAfterCurrent = true }
            return
        }
        isRefreshing = true
        pendingRefreshAfterCurrent = false
        lastErrorMessage = nil
        refreshGeneration += 1
        let generation = refreshGeneration

        let useCase = BuildSampleWorkSummariesUseCase(
            chartLinkedBasenamesForSample: chartLinkedBasenamesForSample
        )

        refreshTask = Task(priority: userInitiated ? .userInitiated : nil) { [weak self] in
            guard let self else { return }
            do {
                let hits = try await hitsProvider()
                let columns = workflowColumnsProvider()
                let refreshedAt = Date()
                let result = try await useCase.execute(.init(
                    hits: hits,
                    workflowColumns: columns,
                    refreshedAt: refreshedAt
                ))
                self.summaries = result
                self.lastRefreshAt = refreshedAt
                self.isRefreshing = false
                // Facts are extra information: they arrive after the summaries and never block or fail them.
                let facts = await coverageProvider()
                guard generation == self.refreshGeneration else { return }
                self.coverageBySample = Dictionary(
                    facts.map { ($0.sampleKey.trimmingCharacters(in: .whitespacesAndNewlines), $0) },
                    uniquingKeysWith: { first, _ in first }
                )
                self.syncRecentImportFromPersistence()
                let overview = await overviewProvider(self.recentImportSourceIDs, self.requestedThreeOmegaScope)
                guard generation == self.refreshGeneration else { return }
                self.threeOmegaOverview = overview
                if self.pendingRefreshAfterCurrent {
                    self.pendingRefreshAfterCurrent = false
                    self.refresh(userInitiated: true)
                }
            } catch {
                self.lastErrorMessage = error.localizedDescription
                self.isRefreshing = false
                // #586: the 3ω screening reads the Library on its own, so it shows its own load failure
                // (and recovers on retry) instead of keeping a stale or empty list.
                let overview = await overviewProvider(self.recentImportSourceIDs, self.requestedThreeOmegaScope)
                guard generation == self.refreshGeneration else { return }
                self.threeOmegaOverview = overview
                if self.pendingRefreshAfterCurrent {
                    self.pendingRefreshAfterCurrent = false
                    self.refresh(userInitiated: true)
                }
            }
        }
    }
}
