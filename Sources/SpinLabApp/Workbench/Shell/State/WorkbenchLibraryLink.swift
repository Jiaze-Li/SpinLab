import Foundation
import Observation
import SpinLabDomain

/// A workflow's one link to the Library: the root its current data came from, and the charts already
/// saved for its Samples.
///
/// Each workflow has its own root on purpose. After the user switches Library, an analysis made
/// before the switch still belongs to the Library it was read from until that workflow searches again.
@MainActor
@Observable
final class WorkbenchLibraryLink {
    /// Set by the Shell on a search, by a pack restore or by a reopened Plot; empty before that.
    var rootPath: String = ""
    /// Session-only result for this workflow. Pack restore never supplies a save outcome.
    fileprivate(set) var persistenceOutcome: PersistenceOutcome?
    /// Saved charts grouped by canonical input-files key.
    private(set) var relatedChartsGrouped: [String: [WorkbenchResultReference]] = [:]
    @ObservationIgnored private(set) var relatedChartsTask: Task<Void, Never>?
    @ObservationIgnored private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    deinit {
        relatedChartsTask?.cancel()
    }

    /// Reloads the related charts, cancelling a load in flight. No Samples or no reachable Library: none.
    func refreshRelatedCharts(sampleKeys: [String]) {
        relatedChartsTask?.cancel()
        relatedChartsTask = nil
        guard !sampleKeys.isEmpty, !rootPath.isEmpty, fileManager.fileExists(atPath: rootPath) else {
            relatedChartsGrouped = [:]
            return
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        relatedChartsTask = Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                LoadRelatedChartsUseCase().execute(sampleKeys: sampleKeys, libraryRootURL: rootURL)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.relatedChartsGrouped = result
        }
    }

    func clearRelatedCharts() {
        relatedChartsTask?.cancel()
        relatedChartsTask = nil
        relatedChartsGrouped = [:]
    }

    /// The saved charts made from exactly the input files of `payload`; nil when there are none.
    func relatedCharts(for payload: WorkbenchPlotPayload?) -> [WorkbenchResultReference]? {
        let inputFiles = payload?.series.compactMap(\.sourceRef) ?? []
        guard !inputFiles.isEmpty,
              let charts = relatedChartsGrouped[InputFilesCanonicalKey.make(from: inputFiles)],
              !charts.isEmpty else { return nil }
        return charts
    }
}

/// A workflow store that reaches the Library through its `WorkbenchLibraryLink`.
@MainActor
protocol WorkbenchLibraryLinked: AnyObject {
    var libraryLink: WorkbenchLibraryLink { get }
}

extension WorkbenchLibraryLinked {
    var persistenceOutcome: PersistenceOutcome? { libraryLink.persistenceOutcome }

    func applyPersistenceOutcome(_ outcome: PersistenceOutcome) {
        libraryLink.persistenceOutcome = outcome
    }

    func resetPersistenceOutcome() {
        libraryLink.persistenceOutcome = nil
    }

    var lastLibraryRootPath: String {
        get { libraryLink.rootPath }
        set { libraryLink.rootPath = newValue }
    }

    var libraryRootURL: URL? {
        lastLibraryRootPath.isEmpty ? nil : URL(fileURLWithPath: lastLibraryRootPath)
    }

    /// Keeps the current root; without one, takes the vault's, so that saving works after a pack
    /// restore without a search.
    func adoptLibraryRootIfUnset(from vault: AnalysisVault?) {
        if lastLibraryRootPath.isEmpty, let root = vault?.libraryRootPath {
            lastLibraryRootPath = root
        }
    }
}
