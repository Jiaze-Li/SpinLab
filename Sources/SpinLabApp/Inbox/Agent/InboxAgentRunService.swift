import Foundation

/// The one-step run (#601): preview a batch, judge whether it may run without the researcher, and then either stop
/// once with every problem, or archive and import it through the confirmed-run path and move the checked input files
/// to the Trash. No plotting. It reuses the preview, the confirmed run and the input cleanup; it adds only the gate
/// (`InboxAgentAutoGate`) and the trial record (`InboxAgentTrialLedger`).
///
/// - Trial (needs confirmation): a run without `confirm` writes nothing to the archive, the Library or the input
///   folder; it records the batch's first judgment and stops. `confirm` with the digest of the plan the researcher saw
///   runs that plan if a fresh preview still has it, and records whether it matched the judgment.
/// - Auto: a batch judged `autoApply` runs at once; any other batch stops with nothing written.
struct InboxAgentRunService {
    struct Request {
        var preview: InboxAgentPreviewService.Request
        /// The plan digest the researcher (or an agent on their behalf) confirmed, from an earlier stop.
        var confirm: String?
    }

    var applier: InboxAgentApplyService
    var store: InboxAgentTrialStore
    var now: () -> Date = Date.init

    func run(_ request: Request) throws -> InboxAgentRunResult {
        var ledger = try store.load()
        let input = InboxAgentArchivePlanner.canonical(request.preview.inputRoot).path
        let preview = applier.previewService.preview(request.preview)
        let judgment = InboxAgentAutoGate.judge(preview)
        let mode = ledger.mode
        var result = InboxAgentRunResult(
            state: "stopped", mode: mode, consecutiveMatches: ledger.consecutiveMatches, threshold: InboxAgentTrialLedger.threshold,
            planDigest: preview.planDigest, judgment: judgment, confirmation: nil, preview: preview, apply: nil, summary: ""
        )

        if let confirmed = request.confirm {
            guard ledger.pending[input] != nil else {
                result.state = "refused"
                result.detail = "This batch has no recorded judgment yet. Run it once without --confirm, show the plan, then confirm its planDigest."
                return finish(result, ledger: ledger)
            }
            guard confirmed == preview.planDigest else {
                result.state = "stale"
                result.detail = "The batch changed since that plan was shown (the digest differs). Nothing was written. Show the new plan and confirm its planDigest."
                return finish(result, ledger: ledger)
            }
            let applied = applier.apply(.init(preview: request.preview, confirmedPlan: preview, cleanInput: true, moveInputToTrash: true))
            result.apply = applied
            guard applied.state != "stale", applied.state != "refused" else {
                result.state = applied.state
                result.detail = applied.detail
                return finish(result, ledger: ledger)
            }
            let matched = ledger.recordConfirmation(input: input, planDigest: preview.planDigest, at: now()) ?? false
            try store.save(ledger)
            result.confirmation = matched ? "match" : "mismatch"
            result.state = applied.state == "done" ? "applied" : "partial"
            return finish(result, ledger: ledger)
        }

        if mode == "auto", judgment.autoApply {
            let applied = applier.apply(.init(preview: request.preview, confirmedPlan: preview, cleanInput: true, moveInputToTrash: true))
            result.apply = applied
            switch applied.state {
            case "done", "partial":
                ledger.recordAutoApplied(planDigest: preview.planDigest, at: now())
                try store.save(ledger)
                result.state = applied.state == "done" ? "applied" : "partial"
            default:
                result.state = applied.state
                result.detail = applied.detail
            }
            return finish(result, ledger: ledger)
        }

        ledger.recordJudgment(input: input, planDigest: preview.planDigest, decision: judgment.decision, at: now())
        try store.save(ledger)
        result.state = mode == "auto" ? "stopped" : "needsConfirmation"
        return finish(result, ledger: ledger)
    }

    private func finish(_ result: InboxAgentRunResult, ledger: InboxAgentTrialLedger) -> InboxAgentRunResult {
        var result = result
        result.mode = ledger.mode
        result.consecutiveMatches = ledger.consecutiveMatches
        result.summary = InboxAgentRunResult.paragraph(result)
        return result
    }
}

/// What a one-step run did (`spinlab.inbox-agent.run/v1`). Paths are relative, as in the preview.
struct InboxAgentRunResult: Codable, Equatable {
    static let schemaName = "spinlab.inbox-agent.run/v1"

    var schema: String = Self.schemaName
    /// "needsConfirmation" (trial: nothing written, confirm the plan), "stopped" (auto mode, the batch is not ready:
    /// nothing written), "applied", "partial" (run the same command again or preview again, see `apply`), "stale" or
    /// "refused" (nothing written).
    var state: String
    /// The mode after this run: "needsConfirmation" or "auto".
    var mode: String
    var consecutiveMatches: Int
    var threshold: Int
    var planDigest: String
    /// Whether this batch would run on its own, and every reason it would not.
    var judgment: InboxAgentAutoGate.Judgment
    /// With a confirmation: "match" or "mismatch" against the batch's first judgment.
    var confirmation: String?
    var detail: String? = nil
    var preview: InboxAgentPreview
    var apply: InboxAgentApplyResult?
    /// One paragraph a person can read.
    var summary: String

    static func paragraph(_ r: InboxAgentRunResult) -> String {
        let counts = r.preview.counts
        let batch = "\(counts.measurements) measurement(s), \(counts.files) file(s)"
        let modeText = r.mode == "auto"
            ? "Auto mode is on (\(r.consecutiveMatches) consecutive matching batches)."
            : "Mode: needs confirmation (\(r.consecutiveMatches) of \(r.threshold) consecutive matching batches before auto mode)."
        let problems = r.judgment.problems
        let problemText = problems.isEmpty ? "" : " Problems (\(problems.count)): "
            + problems.prefix(5).map { "\($0.subject): \($0.detail)" }.joined(separator: "; ")
            + (problems.count > 5 ? "; and \(problems.count - 5) more (see judgment.problems)." : ".")
        let would = r.judgment.autoApply ? "would run on its own" : "would stop for a person"
        var text: String
        switch r.state {
        case "needsConfirmation":
            text = "Batch of \(batch) checked; nothing was written. It \(would)." + problemText
                + " To run this plan, confirm it with --confirm \(r.planDigest)."
        case "stopped":
            text = "Batch of \(batch) stopped; nothing was written, because it is not entirely ready." + problemText
                + " Fix what is listed (or answer the questions) and run again; confirming it with --confirm counts as a correction and turns auto mode off."
        case "applied", "partial":
            let a = r.apply
            let lib = a?.library
            let moved = a?.cleanup?.movedToTrash ?? 0
            let kept = a?.cleanup?.kept ?? 0
            text = (r.state == "applied" ? "Batch of \(batch) done" : "Batch of \(batch) partly done")
                + ": \(a?.archive.added ?? 0) file(s) added to the personal archive (\(a?.archive.alreadyPresent ?? 0) already there), "
                + "\(lib?.stored ?? 0) Source(s) stored in the Library (\(lib?.alreadyStored ?? 0) already there), "
                + "\(moved) input file(s) moved to the Trash, \(kept) kept."
            if let confirmation = r.confirmation {
                text += confirmation == "match" ? " The confirmation matched the automatic judgment." : " The confirmation did not match the automatic judgment, so the count starts again from 0."
            }
            if r.state == "partial" { text += " " + (a?.detail ?? "Run it again to finish what is missing.") }
        default:
            text = "Batch of \(batch): \(r.state). " + (r.detail ?? "Nothing was written.")
        }
        return text + " " + modeText
    }
}
