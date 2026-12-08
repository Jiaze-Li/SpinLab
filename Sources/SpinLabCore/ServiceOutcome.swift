import Foundation

package enum WorkflowOutcome<Success> {
    case success(Success)
    case failure(AppError)
}

package enum ReloadWorkflowOutcome<Success> {
    case unavailable
    case forward(URL)
    case success(Success)
    case failure(AppError)
}
