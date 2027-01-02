import Foundation
import SpinLabCore

/// `topics draft --topic <id>`: the start of the next update of a topic, so that nothing of the last one is copied by hand. The
/// synthesis of the latest update stands in it, every item marked as not rechecked (`ResearchCarryOver`), with the current revision
/// of the Research Plan; title, summary, claims and evidence are empty and `topics submit` refuses them so. Read-only.
enum ResearchDraftCommand {
    static let usage = "--inbox-agent topics draft --topic <id> [--library <folder>] [--out <new draft.json>]"

    /// What is printed when the draft went to a file.
    struct Started: Codable, Equatable {
        var schema = "spinlab.research-draft-start/v1"
        var topicID: String
        /// The update the draft continues; nil for a topic without one.
        var baseline: String?
        /// The plan the draft is made for, and the one the baseline was made for.
        var planRevision: Int?
        var baselinePlanRevision: Int?
        var carriedOver: [String]
        var next = [
            "Look at the new data first. For an item you checked, replace the mark by what you looked at, as 已复查：<what>, or write a claim against it. SpinLab sets the mark again on every item that says nothing.",
            "Fill title, summary, author.name, claims and evidence, then run topics submit --draft. The Samples of the evidence are its selection.",
        ]
    }

    static func run(arguments: [String], index: Int, environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let words = try StrictArguments.parse(arguments, after: index, values: ["--topic", "--library", "--out"], usage: usage)
        guard let topicID = words["--topic"] else { throw AppError.validation("topics draft needs --topic <id>. Usage: \(usage)") }
        let (libraryRoot, output) = try InboxAgentCommandLine.libraryAndOutput(of: "topics draft", words: words, environment: environment)
        if let output, FileManager.default.fileExists(atPath: output.path) {
            throw AppError.validation("--out exists already. A draft somebody wrote in is not replaced; name a new file")
        }
        let service = ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: environment.lease)
        if let reason = service.layoutRefusal() { throw AppError.validation(reason) }
        guard let topic = try service.show(topicID: topicID) else { throw AppError.validation("Topic \(topicID) does not exist in this Library") }
        let plan = try ResearchPlanStore(rootURL: libraryRoot).read().revision
        let latest = topic.updates.last
        let draft = ResearchDraft(
            topic: .init(id: topicID, title: nil, question: nil), kind: .newMeasurement, title: "", summary: "", author: .init(kind: "agent", name: ""),
            claims: [], synthesis: ResearchCarryOver.carried(latest?.synthesis ?? .init()), evidence: [], planRevision: plan > 0 ? plan : nil
        )
        let encoder = ResearchTopicStore.makeEncoder()
        let data = try encoder.encode(draft)
        guard let output else { return (String(decoding: data, as: UTF8.self), 0) }
        try data.write(to: output, options: .withoutOverwriting)
        let started = Started(
            topicID: topicID, baseline: latest?.id, planRevision: draft.planRevision, baselinePlanRevision: latest?.planRevision,
            carriedOver: ResearchCarryOver.markedItems(draft.synthesis)
        )
        return (String(decoding: try encoder.encode(started), as: UTF8.self), 0)
    }
}
