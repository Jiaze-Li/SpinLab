import Foundation

/// A whole-site publish that stopped on a problem a person has to look at.
struct WebPublishHold: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case removals, export, validate, check, conflict, publish
    }

    var kind: Kind
    var summary: String
    var removals: WebPublishRemovals?
    /// The Library and Rules Book content that was held; the same content is not tried again by itself.
    var stamp: String
    var heldAt: Date
    /// When the researcher was notified; nil while that is still due.
    var notifiedAt: Date?

    /// nil when the outcome needs nobody: it worked, or the publish did not start (another one is running).
    init?(outcome: PublishOutcome, stamp: String, now: Date) {
        switch outcome {
        case let .held(removals):
            self.init(kind: .removals, summary: removals.summary, removals: removals, stamp: stamp, heldAt: now)
        case let .failed(stage, summary):
            guard let kind = Kind(rawValue: stage.rawValue) else { return nil }
            self.init(kind: kind, summary: summary, removals: nil, stamp: stamp, heldAt: now)
        case .idle, .running, .noChanges, .pushedToRemote:
            return nil
        }
    }

    private init(kind: Kind, summary: String, removals: WebPublishRemovals?, stamp: String, heldAt: Date) {
        self.kind = kind
        self.summary = summary
        self.removals = removals
        self.stamp = stamp
        self.heldAt = heldAt
    }

    /// The same problem again: it keeps its start time and is not notified twice.
    func isSameProblem(as other: WebPublishHold) -> Bool {
        kind == other.kind && removals?.fingerprint == other.removals?.fingerprint
    }

    /// How long the problem has to last before the researcher is notified. A push that fails is usually a lost
    /// connection and goes out by a later try; one that still fails after a day (an expired sign-in) needs a person.
    var notifyAfter: TimeInterval { kind == .publish ? 24 * 3600 : 0 }

    var title: String {
        switch kind {
        case .removals: return "Web page update held: published content would disappear"
        case .export: return "Web page update stopped: the Library could not be exported"
        case .validate: return "Web page update stopped: the exported data did not pass validation"
        case .check: return "Web page update stopped: the page check did not pass"
        case .conflict: return "Web page update stopped: the Web Repository has a conflict"
        case .publish: return "Web page update not sent: the push to GitHub failed"
        }
    }
}

/// What is known about the whole-site publish of one Library to one Web Repository.
struct WebPublishState: Codable, Equatable, Sendable {
    static let schemaName = "spinlab.web-publish-state/v1"

    var schema = WebPublishState.schemaName
    var libraryRoot: String
    var webRepo: String
    /// The Library and Rules Book content the web page was last built from; nil when that is not known.
    var publishedStamp: String?
    var publishedAt: Date?
    var hold: WebPublishHold?
}
