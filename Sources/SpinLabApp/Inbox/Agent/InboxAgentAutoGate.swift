import Foundation

/// Whether a preview may run without the researcher (#601, Jack's decision 1): only when the whole batch is `ready`,
/// with no problem, warning, conflict or new sample anywhere. Anything uncertain stops the whole batch, and every
/// reason is listed at once, so one report settles it. It only reads the preview.
enum InboxAgentAutoGate {
    struct Judgment: Codable, Equatable {
        /// "autoApply" (the batch would run without asking) or "stop".
        var decision: String
        var problems: [Problem]

        var autoApply: Bool { decision == "autoApply" }
    }

    struct Problem: Codable, Equatable {
        /// What kind of doubt: "empty", "library", "archive", "measurement", "warning", "sample", "question",
        /// "answer", "unusedAnswer", "otherFile", "unreadable" or "inputCleanup".
        var kind: String
        /// The measurement's analysis input, the input path or question it is about, or "batch".
        var subject: String
        var detail: String
    }

    /// `keepsInput`: the run copies and never empties the input folder (the relay), so what stays there is no problem, and
    /// a measurement that is stored already only has to be confirmed.
    /// `acceptsAnswers`: the answers are the researcher's own, given for this folder, so they settle what they answer.
    static func judge(_ preview: InboxAgentPreview, keepsInput: Bool = false, acceptsAnswers: Bool = false) -> Judgment {
        var problems: [Problem] = []
        func add(_ kind: String, _ subject: String, _ detail: String) { problems.append(.init(kind: kind, subject: subject, detail: detail)) }

        // Discarded files (#638) never stop a batch by themselves.
        let incomplete = Set(preview.measurements.filter { $0.status == "incomplete" }.flatMap { $0.files.map(\.path) })
        let measurements = preview.measurements.filter { $0.status != "incomplete" }
        if measurements.isEmpty {
            add("empty", "batch", "The input folder holds no measurement to import.")
        }
        if preview.library.state != "ready" {
            add("library", "batch", "The Library is \(preview.library.state)" + (preview.library.detail.map { ": \($0)" } ?? "."))
        } else if let detail = preview.library.detail {
            add("library", "batch", detail)
        }
        let inPlace = keepsInput && preview.archive.state == "inputIsArchive"
        if preview.archive.state != "given" && !inPlace {
            add("archive", "batch", "The personal archive is \(preview.archive.state), so the batch cannot be archived and moved out of the input folder.")
        }
        for m in measurements {
            let subject = m.analysisInput
            if acceptsAnswers, m.status == "skipped" { continue }
            let isStored = keepsInput && m.status == "alreadyInLibrary" && m.library.plan == "reuseExistingSource"
            if m.status != "ready", !isStored {
                add("measurement", subject, "Its status is \(m.status), not ready" + (m.library.detail.map { ": \($0)" } ?? "."))
            }
            // The researcher named the sample with these warnings in the same preview, so they are settled too.
            let namedByResearcher = acceptsAnswers && (m.sample.match == "answered" || m.sample.source == "answer")
            for warning in m.warnings where !namedByResearcher { add("warning", subject, warning.message) }
            if namedByResearcher {
                // Settled.
            } else if m.sample.match != "matched" || m.sample.source == "answer" {
                add("sample", subject, "Its sample is \(m.sample.match) (\(m.sample.name ?? "no name")), not one Library sample found by the rules.")
            } else if m.routeStatus != "library-matched" {
                add("sample", subject, "The Inbox route needs review (\(m.routeStatus)).")
            }
            if m.workflow.source == "answer", !acceptsAnswers { add("answer", subject, "Its measurement type was settled by an answer, not by a rule.") }
            if m.personalArchive.segments.map({ [$0.typeFolder, $0.sampleFolder, $0.deviceFolder].contains { $0.source == "answer" } }) == true, !acceptsAnswers {
                add("answer", subject, "Its archive folder was settled by an answer, not by a rule.")
            }
            if m.library.plan != "newSource", !isStored {
                add("library", subject, "Its Library plan is \(m.library.plan)" + (m.library.detail.map { ": \($0)" } ?? "."))
            }
            if !["copy", "alreadyArchived"].contains(m.personalArchive.plan) && !(inPlace && m.personalArchive.plan == "inputIsArchive") {
                add("archive", subject, "Its archive plan is \(m.personalArchive.plan)" + (m.personalArchive.detail.map { ": \($0)" } ?? "."))
            }
        }
        for question in preview.questions {
            add("question", question.id, question.why)
        }
        for answer in preview.unusedAnswers {
            add("unusedAnswer", answer, "This answer matches no question of the batch.")
        }
        for path in preview.unplacedFiles {
            add("otherFile", path, "It has no archive destination and would stay in the input folder.")
        }
        for path in preview.unreadable {
            add("unreadable", path, "It cannot be read, so what it holds is not known.")
        }
        for entry in preview.inputCleanup where !keepsInput && !incomplete.contains(entry.path) && !["clean", "discard"].contains(entry.action) {
            add("inputCleanup", entry.path, "It would stay in the input folder: \(entry.reason ?? "no reason given").")
        }
        return Judgment(decision: problems.isEmpty ? "autoApply" : "stop", problems: problems)
    }
}
