import Foundation
import Observation

@MainActor
@Observable
final class ConditionConversionGateState {
    var pendingPlan: PendingConditionConversionPlan?
    var isRunning: Bool = false

    /// Surfaces any migration-blocking error and attaches the pending conversion plan
    /// (including blocked plans, so the confirmation sheet opens to explain why conversion stopped).
    func apply(openOutcome: LibraryOpenOutcome, onError: (String) -> Void) {
        if let failure = openOutcome.errorMessage { onError(failure) }
        pendingPlan = openOutcome.pendingConditionConversion
    }

    func confirm(onError: (String) -> Void, onComplete: () -> Void) {
        guard let plan = pendingPlan else { return }
        isRunning = true
        defer { isRunning = false }
        if let failure = LibraryOpenTasks.confirmConditionConversion(plan: plan) {
            onError(failure)
        } else {
            pendingPlan = nil
            onComplete()
        }
    }
}
