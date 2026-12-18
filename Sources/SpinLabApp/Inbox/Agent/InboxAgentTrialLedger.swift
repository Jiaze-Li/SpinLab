import Foundation
import SpinLabCore

/// The machine record of the auto-apply trial (#601, Jack's decision 2). Every batch first needs the researcher's
/// confirmation while the app records whether running it automatically would have been right. After `threshold`
/// consecutive batches whose confirmed run matches the automatic judgment exactly, auto mode is on; any later
/// corrected batch turns it off and the count starts again from 0.
///
/// "Matches exactly": the first judgment recorded for the batch (its input folder) was `autoApply`, and the plan the
/// researcher confirmed is that same plan (same digest: applied as previewed, no answers or other edits). A `stop`
/// judgment that is confirmed unchanged, or any edit, is a mismatch. The mode is derived from the count alone.
struct InboxAgentTrialLedger: Codable, Equatable {
    static let schemaName = "spinlab.inbox-agent.trial/v1"
    static let threshold = 10
    static let historyLimit = 200

    var schema: String = Self.schemaName
    var consecutiveMatches = 0
    /// The first judgment of each batch that has not been confirmed yet, by its input folder.
    var pending: [String: Pending] = [:]
    /// The latest events, newest last (at most `historyLimit`).
    var history: [Event] = []

    struct Pending: Codable, Equatable {
        var planDigest: String
        /// "autoApply" or "stop".
        var decision: String
        var recordedAt: Date
    }

    struct Event: Codable, Equatable {
        var at: Date
        /// "match", "mismatch", "autoApplied" or "reset".
        var kind: String
        var planDigest: String?
        var detail: String
    }

    /// "needsConfirmation" (trial) or "auto".
    var mode: String { consecutiveMatches >= Self.threshold ? "auto" : "needsConfirmation" }

    /// Keeps the first judgment of a batch: a later preview of the same folder (with answers, or after edits) never
    /// replaces it, so confirming the edited plan counts as a correction.
    mutating func recordJudgment(input: String, planDigest: String, decision: String, at date: Date) {
        if pending[input] == nil { pending[input] = .init(planDigest: planDigest, decision: decision, recordedAt: date) }
    }

    /// Records the researcher's confirmation of the plan `planDigest` for the batch in `input`; returns whether it
    /// matched the automatic judgment. nil when the batch has no recorded judgment.
    mutating func recordConfirmation(input: String, planDigest: String, at date: Date) -> Bool? {
        guard let first = pending.removeValue(forKey: input) else { return nil }
        let matched = first.decision == "autoApply" && first.planDigest == planDigest
        if matched {
            consecutiveMatches += 1
            append(.init(at: date, kind: "match", planDigest: planDigest, detail: "Confirmed as judged: it would have run on its own."))
        } else {
            consecutiveMatches = 0
            let why = first.planDigest != planDigest
                ? "The confirmed plan differs from the one first judged (answers or other edits)."
                : "The batch was judged not ready to run on its own."
            append(.init(at: date, kind: "mismatch", planDigest: planDigest, detail: why + " The count starts again from 0."))
        }
        return matched
    }

    mutating func recordAutoApplied(planDigest: String, at date: Date) {
        append(.init(at: date, kind: "autoApplied", planDigest: planDigest, detail: "Ran without confirmation in auto mode."))
    }

    /// A batch corrected after it ran (or any reason to stop trusting the judgment): back to needs-confirmation.
    mutating func reset(reason: String, at date: Date) {
        consecutiveMatches = 0
        append(.init(at: date, kind: "reset", planDigest: nil, detail: reason))
    }

    private mutating func append(_ event: Event) {
        history.append(event)
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
    }
}

/// Where the trial record is kept: `inbox_agent_trial.json` next to the Library settings (in an isolated launch, its
/// config folder). A record that cannot be read is never treated as a fresh one silently: the run refuses.
struct InboxAgentTrialStore {
    static let fileName = "inbox_agent_trial.json"
    let url: URL

    static func live() -> InboxAgentTrialStore {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
        return .init(url: AppInternalPaths.userDataDirectory(in: appSupport).appending(path: fileName))
    }

    func load() throws -> InboxAgentTrialLedger {
        guard FileManager.default.fileExists(atPath: url.path) else { return InboxAgentTrialLedger() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let ledger: InboxAgentTrialLedger
        do {
            ledger = try decoder.decode(InboxAgentTrialLedger.self, from: Data(contentsOf: url))
        } catch {
            throw AppError.validation("The Inbox Agent trial record \(Self.fileName) cannot be read (\(error.localizedDescription)). Nothing was run.")
        }
        guard ledger.schema == InboxAgentTrialLedger.schemaName else {
            throw AppError.validation("The Inbox Agent trial record is not a \(InboxAgentTrialLedger.schemaName) file. Nothing was run.")
        }
        return ledger
    }

    func save(_ ledger: InboxAgentTrialLedger) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(ledger).write(to: url, options: .atomic)
    }
}
