import Foundation

/// What `topics show` prints: where the topic stands, without the figures, the coverage and the measurements of every update.
/// The whole topic is in the file of `--out` (`ResearchTopicShow`), one update is `ResearchUpdateBrief`.
struct ResearchTopicBrief: Codable, Equatable, Sendable {
    struct Update: Codable, Equatable, Sendable {
        var id: String
        var title: String
        var kind: ResearchUpdateKind
        var createdAt: String
        var planRevision: Int?
        /// The label of the screening task whose result this update is.
        var screening: String?
        /// The ids of the analysis tool results it only adds, without a judgement.
        var addsResults: [String]?
    }

    /// A claim the synthesis names, with its words.
    struct Claim: Codable, Equatable, Sendable {
        /// `<update>/<claim>`.
        var ref: String
        var text: String
        var state: ResearchClaimState?
        var scope: String?
        var limits: [String]
        /// That nobody looked at it again when the latest update was saved, or what was looked at.
        var note: String?
        /// The claims of later updates that revise or overturn it.
        var revisedBy: [String]?
    }

    struct Conflict: Codable, Equatable, Sendable {
        var text: String
        var claims: [String]
    }

    /// The synthesis of the latest update.
    struct Standing: Codable, Equatable, Sendable {
        var known: [Claim]
        var uncertain: [Claim]
        var conflicts: [Conflict]
        var next: [String]
    }

    var schema = "spinlab.research-topic-brief/v1"
    var library: String?
    var topicID: String
    var title: String
    var question: String
    /// Oldest first; the last one is the baseline of the next round.
    var updates: [Update]
    var standing: Standing
    /// How many of the Datasets behind the evidence are still as they were used.
    var datasetsCurrent: Int
    /// Those that were revised or are gone.
    var datasetsChanged: [ResearchDatasetStatus]
    /// The newest result of each screening task.
    var screenings: [ResearchScreeningStatus]?
    var screeningTasks: [ResearchScreeningTask]?
    var screeningTasksUnread: String?
    var more: String

    init(_ shown: ResearchTopicShow) {
        library = shown.library
        (topicID, title, question) = (shown.topic.id, shown.topic.title, shown.topic.question)
        updates = shown.updates.map {
            .init(id: $0.id, title: $0.title, kind: $0.kind, createdAt: $0.createdAt, planRevision: $0.planRevision, screening: $0.screening?.task,
                  addsResults: $0.onlyAddsResults ? $0.toolResults?.map(\.id) : nil)
        }
        func name(_ ref: ResearchClaimRef) -> String { "\(ref.updateID ?? "")/\(ref.claimID)" }
        func claim(_ ref: ResearchClaimRef) -> Claim {
            let found = shown.updates.first { $0.id == ref.updateID }?.claims.first { $0.id == ref.claimID }
            let later = shown.updates.flatMap { update in
                update.claims.filter { claim in
                    [.revises, .overturns].contains(claim.change) && claim.against.contains { $0.updateID == ref.updateID && $0.claimID == ref.claimID }
                }.map { "\(update.id)/\($0.id)" }
            }
            return Claim(
                ref: name(ref), text: found?.text ?? "this claim is not in the topic", state: found?.state, scope: found?.scope, limits: found?.limits ?? [], note: ref.note,
                revisedBy: later.isEmpty ? nil : later
            )
        }
        let synthesis = shown.updates.last?.synthesis ?? .init()
        standing = .init(
            known: synthesis.known.map(claim), uncertain: synthesis.uncertain.map(claim),
            conflicts: synthesis.conflicts.map { .init(text: $0.text, claims: $0.claims.map(name)) }, next: synthesis.next
        )
        datasetsCurrent = Set(shown.datasets.filter { $0.state == "current" }.map(\.datasetID)).count
        datasetsChanged = shown.datasets.filter { $0.state != "current" }
        let newest = Dictionary(shown.updates.compactMap { update in update.screening.map { ("\($0.task)|\($0.question)", update.id) } }, uniquingKeysWith: { _, later in later })
        screenings = shown.screenings?.filter { Set(newest.values).contains($0.updateID) }
        (screeningTasks, screeningTasksUnread) = (shown.screeningTasks, shown.screeningTasksUnread)
        more = "topics show --topic \(shown.topic.id) --update <id> gives the claims and evidence of one update; --out <file> writes the whole topic."
    }
}

/// One update to read: its claims, evidence and synthesis, without figures, coverage and the list of what was measured.
struct ResearchUpdateBrief: Codable, Equatable, Sendable {
    var schema = "spinlab.research-update-brief/v1"
    var update: ResearchUpdate
    var figures: Int
    var coverageByState: [String: Int]
    var leftOut = "figures, coverage, samples, the list of inputs and the Datasets a screening looked at; topics show --out <file> has them"

    init(_ whole: ResearchUpdate) {
        update = whole
        figures = whole.figures.count
        coverageByState = Dictionary(grouping: whole.coverage, by: \.state.rawValue).mapValues(\.count)
        (update.figures, update.coverage, update.samples, update.inputs.items) = ([], [], [], [])
        for index in update.evidence.indices { update.evidence[index].figures = [] }
        update.screening?.measured = []
        for index in (update.screening?.matches ?? []).indices {
            for at in (update.screening?.matches[index].measurements ?? []).indices { update.screening?.matches[index].measurements[at].figures = [] }
        }
    }
}

extension ResearchTopicShow {
    /// Every Dataset an update used, drew or screened.
    var usedDatasetIDs: Set<String> {
        var ids: Set<String> = []
        for update in updates {
            ids.formUnion(update.evidence.flatMap(\.datasets).map(\.id))
            ids.formUnion((update.toolResults ?? []).flatMap { $0.datasets ?? [] }.map(\.id))
            ids.formUnion(update.figures.flatMap(\.datasets).map(\.id))
            ids.formUnion(update.inputs.items.compactMap(\.datasetID))
            ids.formUnion((update.screening?.measured ?? []).map(\.id))
        }
        return ids
    }
}
