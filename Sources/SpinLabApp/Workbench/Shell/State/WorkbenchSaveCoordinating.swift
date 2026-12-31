import Foundation

/// Common orchestration protocol for the async save-to-library flow.
///
/// All three save use cases run off the main actor, then apply the result,
/// trace, workflow hook, message and completion on the main actor in order.
/// Workflow-specific behaviour (guard messages, override clearing, persistCount)
/// stays in each store. The coordinator owns only the shared async machinery.
@MainActor
protocol WorkbenchSaveCoordinating: WorkbenchLibraryLinked {
    var saveMessage: String? { get set }
    var currentRunTrace: WorkbenchRunTraceProjection? { get set }
    func refreshRelatedCharts()
    /// Called on MainActor after outcome is applied but before saveMessage and
    /// refreshRelatedCharts. Default is a no-op.
    /// AHE overrides to clear pending overrides and increment persistCount.
    func didCompleteSave(outcome: PersistenceOutcome)
}

extension WorkbenchSaveCoordinating {
    func didCompleteSave(outcome: PersistenceOutcome) {}

    func executeRSMSave(input: SaveRSMChartInput, onComplete: (() -> Void)?) {
        runSave(onComplete: onComplete) { SaveRSMChartToLibraryUseCase().execute(input: input) }
    }

    func executeAFMSave(input: SaveAFMChartInput, onComplete: (() -> Void)?) {
        runSave(onComplete: onComplete) { SaveAFMChartToLibraryUseCase().execute(input: input) }
    }

    func executeSave(input: SaveActiveChartInput, onComplete: (() -> Void)?) {
        runSave(onComplete: onComplete) { SaveActiveChartToLibraryUseCase().execute(input: input) }
    }

    private func runSave(onComplete: (() -> Void)?, operation: @escaping @Sendable () -> PersistenceOutcome) {
        Task { [weak self] in
            guard let self else { return }
            let outcome = await Task.detached(priority: .userInitiated, operation: operation).value
            self.applyPersistenceOutcome(outcome)
            self.currentRunTrace = outcome.trace
            self.didCompleteSave(outcome: outcome)
            switch outcome {
            case .success:
                self.saveMessage = "Saved to Library."
                self.refreshRelatedCharts()
            case .partial(_, let err):
                self.saveMessage = "Chart saved; metric error: \(err)"
                self.refreshRelatedCharts()
            case .failure(let err):
                self.saveMessage = "Save failed: \(err)"
            }
            onComplete?()
        }
    }
}
