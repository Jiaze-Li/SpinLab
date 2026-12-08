import Foundation

/// What the user can see about one automatic attempt.
struct AutoPlotReport: Identifiable, Equatable, Sendable {
    let datasetID: String
    let revision: Int?
    let sampleUID: String?
    let result: AutoPlotRunResult
    let finishedAt: Date
    var id: String { "\(datasetID)#\(revision.map(String.init) ?? "now")" }
}

/// Final state of one automatic-plot attempt for one Dataset.
enum AutoPlotRunResult: Equatable, Sendable {
    case published(plotID: String)
    /// A committed publish already exists for this Dataset revision (the plot may since have been deleted).
    case alreadyPublished
    /// Deterministically not done: nothing wrong, the reason is shown to the user.
    case skipped(String)
    case failed(String, retryable: Bool)
    /// The preset, Library session or Dataset changed before commit; nothing was written.
    case cancelled(String)

    var isSuccess: Bool {
        switch self {
        case .published, .alreadyPublished: return true
        default: return false
        }
    }

    /// The one-line status shown to the user for this result.
    var displayText: String {
        switch self {
        case .published: return "Plot saved automatically."
        case .alreadyPublished: return "An automatic plot was already saved for this measurement."
        case let .skipped(reason): return "Skipped: \(reason)"
        case let .failed(reason, _): return "Failed: \(reason)"
        case let .cancelled(reason): return "Not made: \(reason)"
        }
    }
}
