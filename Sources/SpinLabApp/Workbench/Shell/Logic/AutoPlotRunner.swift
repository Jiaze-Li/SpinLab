import Foundation
import Observation
import SpinLabCore

/// One attempt the runner makes: what to plot and which import intent (if any) it belongs to.
struct AutoPlotWorkItem: Sendable, Hashable {
    let workflowID: String
    /// What is plotted: a Dataset (AFM), one device or one Sample (3ω). Single flight per subject and revision.
    let subjectID: String
    /// AFM: the Dataset revision the intent was created for; nil = "as it is now".
    let revision: Int?
    let sampleUID: String?
    /// The preset version persisted with the import; nil for an explicit user run.
    let intentVersion: String?
    var label: String? = nil
    /// Follow-up rows this attempt helps fulfil (workflows that plot per Sample close them when done).
    var followupIDs: [String] = []
}

/// One workflow's part in automatic plotting. The runner only sequences attempts and keeps the reports;
/// what is plotted, how and from which preset is the workflow's own. Each workflow reaches its plot
/// through its Workbench computation and saves it through the formal Plot path (no second pipeline).
protocol AutoPlotWorkflowRunning: Sendable {
    var workflowID: String { get }
    /// The attempts for committed imports whose persisted intent is this workflow's. Runs off the main actor.
    func workItems(for triggers: [AutoPlotTrigger], rootURL: URL, service: LibraryAssetService) -> [AutoPlotWorkItem]
    /// Unfinished intents for the applied preset, re-evaluated when a writable Library opens. Off the main actor.
    func pendingWorkItems(rootURL: URL, service: LibraryAssetService) -> [AutoPlotWorkItem]
    /// One attempt; never throws, every outcome is a result the user can read.
    func run(_ item: AutoPlotWorkItem, rootURL: URL, service: LibraryAssetService) async -> AutoPlotRunResult
    /// Called after a batch of this workflow's attempts, with their results.
    func finish(_ results: [(item: AutoPlotWorkItem, result: AutoPlotRunResult)], rootURL: URL, service: LibraryAssetService)
}

extension AutoPlotWorkflowRunning {
    func finish(_ results: [(item: AutoPlotWorkItem, result: AutoPlotRunResult)], rootURL: URL, service: LibraryAssetService) {}
}

/// Runs automatic plots in the background, one at a time, after an import has committed, for every
/// workflow that plugs in. It owns no storage: intents live in the Library (persisted with the ingest),
/// receipts in `asset_operations`. Failures never touch the import that triggered them.
@MainActor
@Observable
final class AutoPlotRunner {
    private(set) var reports: [AutoPlotReport] = []
    /// Bumped on every report change, including a retry that replaces a report with the same id.
    private(set) var reportVersion = 0
    private(set) var pendingCount = 0
    /// Called on the main actor after at least one plot was published, so lists can refresh.
    @ObservationIgnored var onPublished: (() -> Void)?

    /// Tests inject a service bound to their own write lease.
    @ObservationIgnored var makeService: (LibraryStore) -> LibraryAssetService = { LibraryAssetService(libraryStore: $0) }
    @ObservationIgnored private let workflows: [String: any AutoPlotWorkflowRunning]
    @ObservationIgnored private var chain: Task<Void, Never>?
    @ObservationIgnored private var inFlight = Set<String>()
    private static let reportLimit = 200

    init(workflows: [any AutoPlotWorkflowRunning]) {
        self.workflows = Dictionary(workflows.map { ($0.workflowID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Entry points

    /// After an ingest committed: the attempts each workflow derives from the persisted intents.
    func enqueue(triggers: [AutoPlotTrigger], libraryStore: LibraryStore) {
        let service = makeService(libraryStore)
        let byRoot = Dictionary(grouping: triggers, by: \.rootURL)
        for rootURL in byRoot.keys.sorted(by: { $0.path < $1.path }) {
            let forRoot = byRoot[rootURL] ?? []
            let byWorkflow = Dictionary(grouping: forRoot, by: \.intent.effectiveWorkflowID)
            for workflowID in byWorkflow.keys.sorted() {
                guard let workflow = workflows[workflowID] else { continue }
                let batch = byWorkflow[workflowID] ?? []
                submit(rootURL: rootURL, service: service, silentSuccess: false, count: batch.count) {
                    workflow.workItems(for: batch, rootURL: rootURL, service: service)
                }
            }
        }
    }

    /// When a writable Library has been opened: re-evaluate unfinished intents for the applied presets.
    func recover(rootURL: URL, libraryStore: LibraryStore) {
        let service = makeService(libraryStore)
        for workflowID in workflows.keys.sorted() {
            guard let workflow = workflows[workflowID] else { continue }
            submit(rootURL: rootURL, service: service, silentSuccess: true, count: 1) {
                workflow.pendingWorkItems(rootURL: rootURL, service: service)
            }
        }
    }

    /// Explicit user action for one existing AFM Dataset, using the applied preset as it is now.
    func rerun(datasetID: String, rootURL: URL, libraryStore: LibraryStore) {
        let item = AutoPlotWorkItem(
            workflowID: AFMAutoPlotPreset.workflowID, subjectID: datasetID, revision: nil, sampleUID: nil, intentVersion: nil
        )
        submit(rootURL: rootURL, service: makeService(libraryStore), silentSuccess: false, count: 1) { [item] in [item] }
    }

    /// Returns once everything queued so far has finished.
    func waitUntilIdle() async {
        while let current = chain {
            await current.value
            if chain == current { break }
        }
    }

    /// The latest report of one subject (an AFM Dataset ID, or a workflow's device/Sample subject).
    func latestReport(datasetID: String) -> AutoPlotReport? {
        reports.last { $0.subjectID == datasetID }
    }

    // MARK: Internals

    private func submit(
        rootURL: URL, service: LibraryAssetService, silentSuccess: Bool, count: Int,
        items makeItems: @escaping @Sendable () -> [AutoPlotWorkItem]
    ) {
        pendingCount += count
        let previous = chain
        chain = Task { [weak self] in
            await previous?.value
            let items = await Task.detached(priority: .utility) { makeItems() }.value
            self?.pendingCount -= count
            guard !items.isEmpty else { return }
            await self?.execute(items, rootURL: rootURL, service: service, silentSuccess: silentSuccess)
        }
    }

    private func execute(_ items: [AutoPlotWorkItem], rootURL: URL, service: LibraryAssetService, silentSuccess: Bool) async {
        let rootPath = LibraryWriteLease.canonicalPath(of: rootURL)
        var done: [String: [(item: AutoPlotWorkItem, result: AutoPlotRunResult)]] = [:]
        for item in items {
            guard let workflow = workflows[item.workflowID] else { continue }
            let key = "\(rootPath)|\(item.workflowID)|\(item.subjectID)|\(item.revision.map(String.init) ?? "now")"
            guard inFlight.insert(key).inserted else { continue }   // single flight per intent
            let result = await workflow.run(item, rootURL: rootURL, service: service)
            inFlight.remove(key)
            done[item.workflowID, default: []].append((item, result))
            if silentSuccess, result == .alreadyPublished { continue }
            record(AutoPlotReport(
                workflowID: item.workflowID, subjectID: item.subjectID, revision: item.revision, sampleUID: item.sampleUID,
                label: item.label, result: result, finishedAt: Date()
            ))
            if case .published = result { onPublished?() }
        }
        for (workflowID, results) in done {
            guard let workflow = workflows[workflowID] else { continue }
            await Task.detached(priority: .utility) { workflow.finish(results, rootURL: rootURL, service: service) }.value
        }
    }

    private func record(_ report: AutoPlotReport) {
        reportVersion += 1
        reports.removeAll { $0.id == report.id }
        reports.append(report)
        if reports.count > Self.reportLimit { reports.removeFirst(reports.count - Self.reportLimit) }
    }
}
