import Foundation
import SpinLabDomain

/// The doubts of a preview, each asked once for every measurement it affects (#528: "同一歧义只问一次").
struct InboxAgentQuestionBook {
    private(set) var questions: [InboxAgentPreview.Question] = []
    private var usedAnswerIDs = Set<String>()

    /// Asks `question` for `measurement`, unless an answer settles it. Returns the answer that settled it.
    mutating func ask(
        _ question: InboxAgentPreview.Question, for measurement: inout InboxAgentPreview.Measurement,
        answers: InboxAgentAnswers?, isValid: (InboxAgentAnswers.Answer) -> Bool = { _ in true }
    ) -> InboxAgentAnswers.Answer? {
        var question = question
        if let answer = answers?.answer(for: question.id) {
            if answer.skip == true, question.accepts.contains("skip") {
                usedAnswerIDs.insert(question.id)
                return answer
            }
            if isValid(answer) {
                usedAnswerIDs.insert(question.id)
                return answer
            }
            usedAnswerIDs.insert(question.id)
            question.why += " The answer given does not fit: it names nothing in the Library or the Rules Book."
        }
        if !measurement.id.isEmpty, !measurement.questionIDs.contains(question.id) {
            measurement.questionIDs.append(question.id)
        }
        if let index = questions.firstIndex(where: { $0.id == question.id }) {
            if !measurement.id.isEmpty, !questions[index].measurementIDs.contains(measurement.id) {
                questions[index].measurementIDs.append(measurement.id)
            }
        } else {
            if !measurement.id.isEmpty { question.measurementIDs = [measurement.id] }
            questions.append(question)
        }
        return nil
    }

    func unusedAnswers(_ answers: InboxAgentAnswers?) -> [String] {
        guard let answers else { return [] }
        return Array(Set(answers.answers.map(\.question)).subtracting(usedAnswerIDs)).sorted()
    }
}

extension InboxAgentPreviewService {
    typealias QuestionBook = InboxAgentQuestionBook

    func askAboutTarget(
        _ book: inout QuestionBook, about measurement: inout InboxAgentPreview.Measurement, pending: SpinLabDomain.PendingImport,
        snapshot: SpinLabDomain.PendingRoutingSnapshot, library: LoadedLibrary, answers: InboxAgentAnswers?
    ) {
        if askedAboutChannels(&book, about: &measurement, pending: pending, snapshot: snapshot, library: library, answers: answers) {
            // Settled there, sample by sample.
        } else if let question = sampleQuestion(for: measurement, snapshot: snapshot, library: library) {
            let answer = book.ask(question, for: &measurement, answers: answers) { answer in
                answer.sampleUID.flatMap { library.sample(uid: $0) } != nil
            }
            if answer?.skip == true {
                measurement.status = "skipped"
            } else if let uid = answer?.sampleUID, let sample = library.sample(uid: uid) {
                measurement.sample.match = "answered"
                measurement.sample.source = "answer"
                measurement.sample.rule = nil
                measurement.sample.sampleUID = uid
                measurement.sample.libraryDisplayName = sample.displayName
            }
        }
        let definitions = draftBuilder.workflowDefinitions
        let known = measurement.workflow.value.flatMap { draftBuilder.canonicalWorkflowID(from: $0) } != nil
        guard !known else { return }
        let question = InboxAgentPreview.Question(
            id: "workflow:\(measurement.folder)", kind: "workflowUnknown", subject: measurement.folder,
            why: measurement.workflow.value == nil
                ? "No Rules Book rule names the measurement type of these files."
                : "The measurement type \(measurement.workflow.value ?? "") is not one the Rules Book defines.",
            measurementIDs: [], accepts: ["workflowID", "originalOnly", "skip"],
            candidates: definitions.map { InboxAgentPreview.Candidate(value: $0.id, label: $0.displayName) }
        )
        let answer = book.ask(question, for: &measurement, answers: answers) { answer in
            answer.workflowID.flatMap { draftBuilder.canonicalWorkflowID(from: $0) } != nil
        }
        if answer?.skip == true {
            measurement.status = "skipped"
        } else if let id = answer?.workflowID.flatMap { draftBuilder.canonicalWorkflowID(from: $0) } {
            measurement.workflow = .init(value: id, source: "answer", rule: nil)
            measurement.originalOnly = answer?.originalOnly == true ? true : nil
        }
    }

    func askAboutArchive(_ book: inout QuestionBook, about measurement: inout InboxAgentPreview.Measurement, answers: InboxAgentAnswers?) {
        switch measurement.personalArchive.plan {
        case "noArchiveRoot":
            _ = book.ask(
                .init(id: InboxAgentArchivePlanner.rootQuestionID + (measurement.personalArchive.detail == nil ? "" : ":" + (measurement.personalArchive.prefix ?? "batch")),
                      kind: "archiveRoot", subject: "personal archive root",
                      why: measurement.personalArchive.detail.map { $0 + " The measurement has no archive location. Set the folder in the Library settings, or run the preview again with --archive-root." }
                          ?? "No personal archive root was given, so no archive destination can be planned. Run the preview again with --archive-root.",
                      measurementIDs: [], accepts: [], candidates: []),
                for: &measurement, answers: answers
            )
        case "blocked":
            _ = book.ask(
                .init(id: InboxAgentArchivePlanner.rootQuestionID, kind: "archiveRoot", subject: "personal archive root",
                      why: measurement.personalArchive.detail ?? "The personal archive root cannot be used.",
                      measurementIDs: [], accepts: [], candidates: []),
                for: &measurement, answers: answers
            )
        case "conflict":
            let answer = book.ask(
                .init(id: "archive-conflict:\(measurement.personalArchive.destination ?? measurement.folder)", kind: "archiveConflict",
                      subject: measurement.personalArchive.destination ?? measurement.folder,
                      why: (measurement.personalArchive.detail ?? "") + " Neither file is changed; answering skip leaves those files out of the archive copy.",
                      measurementIDs: [], accepts: ["skip"], candidates: []),
                for: &measurement, answers: answers
            )
            if answer?.skip == true {
                measurement.personalArchive.plan = "copySkippingConflicts"
            }
        default:
            break
        }
    }

    private func sampleQuestion(
        for measurement: InboxAgentPreview.Measurement, snapshot: SpinLabDomain.PendingRoutingSnapshot, library: LoadedLibrary
    ) -> InboxAgentPreview.Question? {
        let target = measurement.sample
        switch target.match {
        case "notInLibrary":
            let key = target.name ?? ""
            let near = candidates(near: key, batch: target.batch, library: library)
            return .init(
                id: "sample:\(key.lowercased())", kind: "sampleNotInLibrary", subject: key,
                why: near.isEmpty
                    ? "The file names sample \(key), and no active Library sample matches it."
                    : "The file names sample \(key), and the names do not point to exactly one active Library sample. The listed samples share its batch.",
                measurementIDs: [], accepts: ["sampleUID", "skip"], candidates: near
            )
        case "severalInLibrary":
            let key = target.name ?? ""
            let samples = (target.candidateSampleUIDs ?? []).compactMap { library.sample(uid: $0) }
            return .init(
                id: "sample:\(key.lowercased())", kind: "sampleSeveralInLibrary", subject: key,
                why: "The file names sample \(key), and \(samples.count) active Library samples fit it. SpinLab does not pick one.",
                measurementIDs: [], accepts: ["sampleUID", "skip"],
                candidates: samples.compactMap { sample in sample.sampleUID.map { InboxAgentPreview.Candidate(value: $0, label: sample.displayName) } }
                    .sorted { $0.label < $1.label }
            )
        case "unknown":
            return .init(
                id: "sample-unknown:\(measurement.folder)", kind: "sampleUnknown", subject: measurement.folder,
                why: "No Rules Book rule finds a sample in these file names.",
                measurementIDs: [], accepts: ["sampleUID", "skip"], candidates: []
            )
        case "ambiguous":
            let samples = Set(snapshot.scopes.compactMap(\.matchedDrawer)).compactMap { library.sample(id: $0) }
            return .init(
                id: "sample-ambiguous:\(measurement.analysisInput)", kind: "sampleAmbiguous", subject: measurement.analysisInput,
                why: "Different parts of this file match different Library samples.",
                measurementIDs: [], accepts: ["sampleUID", "skip"],
                candidates: samples.compactMap { sample in sample.sampleUID.map { InboxAgentPreview.Candidate(value: $0, label: sample.displayName) } }
                    .sorted { $0.label < $1.label }
            )
        default:
            return nil
        }
    }

    func candidates(near key: String, batch: String?, library: LoadedLibrary) -> [InboxAgentPreview.Candidate] {
        let needle = key.lowercased()
        let batchNeedle = batch?.lowercased()
        let close = library.samples.filter { sample in
            let name = sample.displayName.lowercased()
            return (!needle.isEmpty && (name.contains(needle) || needle.contains(name)))
                || (batchNeedle.map { !$0.isEmpty && sample.batchId.lowercased() == $0 } ?? false)
        }
        return close.compactMap { sample in sample.sampleUID.map { InboxAgentPreview.Candidate(value: $0, label: sample.displayName) } }
            .sorted { $0.label < $1.label }
            .prefix(8).map { $0 }
    }

    // MARK: - Summary

    static func status(of measurement: InboxAgentPreview.Measurement, input: InboxAgentPreview.FileEntry) -> String {
        if measurement.status == "skipped" { return "skipped" }
        if input.state != "local" { return input.state }
        if measurement.library.plan == "duplicateInBatch" { return "duplicateInBatch" }
        if !measurement.questionIDs.isEmpty { return "needsAnswer" }
        if measurement.library.plan == "reuseExistingSource" { return "alreadyInLibrary" }
        return "ready"
    }

    static func counts(
        _ measurements: [InboxAgentPreview.Measurement], otherFiles: [InboxAgentPreview.FileEntry], fileCount: Int,
        questions: [InboxAgentPreview.Question], unreadable: [String] = []
    ) -> InboxAgentPreview.Counts {
        var counts = InboxAgentPreview.Counts()
        counts.measurements = measurements.count
        counts.files = fileCount
        counts.questions = questions.count
        for measurement in measurements {
            switch measurement.status {
            case "ready": counts.ready += 1
            case "needsAnswer": counts.needsAnswer += 1
            case "alreadyInLibrary": counts.alreadyInLibrary += 1
            case "duplicateInBatch": counts.duplicateInBatch += 1
            case "skipped", "incomplete": counts.skipped += 1
            default: break
            }
        }
        let files = measurements.flatMap(\.files) + otherFiles
        counts.discarded = files.filter { $0.discard != nil }.count
        counts.notDownloaded = files.filter { $0.state == "notDownloaded" }.count
        counts.unreadable = files.filter { $0.state == "unreadable" }.count + unreadable.count
        return counts
    }

    static func notes(
        measurements: [InboxAgentPreview.Measurement], otherFiles: [InboxAgentPreview.FileEntry], unreadable: [String] = []
    ) -> [String] {
        var notes = [
            "Read-only preview: nothing was copied, imported, moved or changed.",
            "Answers in an answers file hold for this batch only; none is saved as a rule.",
            "Run the confirmed plan with --inbox-agent apply, which can only add files to the personal archive. SpinLab cannot stop the local Agent's own shell from writing files directly.",
        ]
        for item in measurements where item.status == "incomplete" {
            notes.append("\(item.analysisInput) — \(item.library.detail ?? "Incomplete measurement"). Files left in place.")
        }
        if otherFiles.contains(where: { $0.discard != nil }) {
            notes.append("Stray logs marked discard are not archived or stored; a confirmed run moves them to the Trash.")
        }
        let placeholders = (measurements.flatMap(\.files) + otherFiles).filter { $0.state == "notDownloaded" }.count
        if placeholders > 0 {
            notes.append("\(placeholders) file(s) are cloud placeholders. They were not downloaded or read, and are not treated as missing.")
        }
        if !unreadable.isEmpty {
            notes.append("\(unreadable.count) folder(s) or file(s) in the input folder could not be read (see unreadable). What is inside is not in this plan, is never deleted, and the folders above them are kept.")
        }
        return notes
    }

    /// What the plan decides, hashed with sorted keys: the same inputs and answers give the same digest,
    /// and a run that already stored or archived part of the batch does not change it.
    static func digest(of preview: InboxAgentPreview) -> String {
        struct File: Encodable { var path, role, state: String; var sha256, archivePath, discard: String? }
        struct Item: Encodable {
            var id, analysisInput, measurementName, decision, archive: String
            var archiveDestination, archivePrefix, archiveRootID, workflow, sampleUID, sampleName: String?
            var channels: [String]?
            var originalOnly: Bool?
            var files: [File]
            var conditions: [String: String]
        }
        struct Plan: Encodable {
            var rulesBook, libraryState, archiveState: String
            var libraryID: String?
            var items: [Item]
            var otherFiles: [File]
            var unplaced: [String]
            var unreadable: [String]
            var cleanup: [InboxAgentPreview.CleanupEntry]
            var openQuestions: [String]
        }
        func file(_ entry: InboxAgentPreview.FileEntry) -> File {
            File(path: entry.path, role: entry.role, state: entry.state, sha256: entry.sha256, archivePath: entry.archivePath, discard: entry.discard)
        }
        let items = preview.measurements.map { m in
            Item(
                id: m.id, analysisInput: m.analysisInput, measurementName: m.measurementName, decision: decision(of: m),
                archive: ["copy", "alreadyArchived"].contains(m.personalArchive.plan) ? "archive" : m.personalArchive.plan,
                archiveDestination: m.personalArchive.destination, archivePrefix: m.personalArchive.prefix,
                archiveRootID: m.personalArchive.rootID, workflow: m.workflow.value,
                sampleUID: m.sample.sampleUID, sampleName: m.sample.name,
                channels: m.sample.channelTargets?.map { "\($0.sampleUID):\($0.channels.joined(separator: ","))" },
                originalOnly: m.originalOnly, files: m.files.map(file),
                conditions: m.conditions.compactMapValues(\.value)
            )
        }
        let plan = Plan(
            rulesBook: preview.rulesBook, libraryState: preview.library.state, archiveState: preview.archive.state,
            libraryID: preview.library.libraryID, items: items, otherFiles: preview.otherFiles.map(file),
            unplaced: preview.unplacedFiles, unreadable: preview.unreadable, cleanup: preview.inputCleanup,
            openQuestions: preview.questions.map(\.id).sorted()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(plan) else { return "" }
        return AssetHashing.sha256Hex(data)
    }

    /// What a confirmed run does with a measurement: "apply" (archive it and store it in SpinLab, or
    /// confirm it is already there), "archiveOnly" (the same bytes are stored once, from another
    /// measurement of this batch), "skip" (including incomplete measurements) or "wait" (it still needs an answer or the file itself).
    static func decision(of measurement: InboxAgentPreview.Measurement) -> String {
        switch measurement.status {
        case "ready", "alreadyInLibrary": return "apply"
        case "duplicateInBatch": return "archiveOnly"
        case "skipped", "incomplete": return "skip"
        default: return "wait"
        }
    }
}
