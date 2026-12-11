import Foundation
import Observation

@MainActor
@Observable
final class ConditionConversionGateState {
    var pendingPlan: PendingConditionConversionPlan?
    var isRunning: Bool = false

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
