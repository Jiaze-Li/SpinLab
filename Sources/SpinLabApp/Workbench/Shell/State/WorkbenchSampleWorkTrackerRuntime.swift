import Foundation
import SpinLabDomain

@MainActor
@Observable
final class WorkbenchSampleWorkTrackerRuntime {
    private(set) var summaries: [SampleWorkSummary] = []
    /// 3ω coverage facts by Sample key, read from the Library with each refresh; never stored.
    private(set) var coverageBySample: [String: ThreeOmegaCoverageFacts] = [:]
    private(set) var isRefreshing: Bool = false
    private(set) var lastRefreshAt: Date? = nil
    private(set) var lastErrorMessage: String? = nil

    private let hitsProvider: @Sendable () async throws -> [WorkflowMeasurementSearchHit]
    private let workflowColumnsProvider: @Sendable () -> [BuildSampleWorkSummariesUseCase.WorkflowColumn]
    private let chartLinkedBasenamesForSample: @Sendable (String) async throws -> Set<String>
    private let coverageProvider: @Sendable () async -> [ThreeOmegaCoverageFacts]

    /// Counts refreshes; a slow coverage read of an older refresh must not overwrite a newer one's facts.
    @ObservationIgnored
    private var refreshGeneration = 0

    @ObservationIgnored
    var refreshTask: Task<Void, Never>?

    init(
        hitsProvider: @escaping @Sendable () async throws -> [WorkflowMeasurementSearchHit],
        workflowColumnsProvider: @escaping @Sendable () -> [BuildSampleWorkSummariesUseCase.WorkflowColumn],
        chartLinkedBasenamesForSample: @escaping @Sendable (String) async throws -> Set<String>,
        coverageProvider: @escaping @Sendable () async -> [ThreeOmegaCoverageFacts] = { [] }
    ) {
        self.hitsProvider = hitsProvider
        self.workflowColumnsProvider = workflowColumnsProvider
        self.chartLinkedBasenamesForSample = chartLinkedBasenamesForSample
        self.coverageProvider = coverageProvider
    }

    func refresh(userInitiated: Bool = false) {
        guard !isRefreshing else { return }
        isRefreshing = true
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
            } catch {
                self.lastErrorMessage = error.localizedDescription
                self.isRefreshing = false
            }
        }
    }
}
