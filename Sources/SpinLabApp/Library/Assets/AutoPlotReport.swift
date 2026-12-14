import Foundation

/// What the user can see about one automatic attempt.
struct AutoPlotReport: Identifiable, Equatable, Sendable {
    /// The workflow that made the attempt (`afm`, `3w`).
    let workflowID: String
    /// What was plotted: the Dataset for AFM; one device or one Sample for 3ω.
    let subjectID: String
    let revision: Int?
    let sampleUID: String?
    /// Short name of the subject for the report list ("3ω device 30deg"); nil for a plain Dataset.
    let label: String?
    let result: AutoPlotRunResult
    let finishedAt: Date
    var id: String { "\(workflowID)|\(subjectID)#\(revision.map(String.init) ?? "now")" }

    /// The line shown in the report list.
    var displayText: String { label.map { "\($0): \(result.displayText)" } ?? result.displayText }
}

/// Final state of one automatic-plot attempt for one subject.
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
        case .alreadyPublished: return "An automatic plot was already saved for these measurements."
        case let .skipped(reason): return "Skipped: \(reason)"
        case let .failed(reason, _): return "Failed: \(reason)"
        case let .cancelled(reason): return "Not made: \(reason)"
        }
    }
}

extension AutoPlotRunResult {
    /// Nothing more will happen for this attempt without new data or a user action.
    var isFinal: Bool {
        switch self {
        case .published, .alreadyPublished, .skipped: return true
        case let .failed(_, retryable): return !retryable
        case .cancelled: return false
        }
    }
}
