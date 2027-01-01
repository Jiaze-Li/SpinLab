import Foundation
import SpinLabDomain

/// The published result of one screening task of a topic (#1115), an optional part of a Research Update. `analyze screen`
/// found it, an agent looked at it and approved it, and SpinLab wrote every field: a draft file may not carry one. An update
/// with a screening needs no claim, and takes over the synthesis of the update before it, so the topic reads as before.
struct ResearchScreening: Codable, Equatable, Sendable {
    /// One question the agent put to the engine for this task, oldest first; the last one is the published result.
    struct Round: Codable, Equatable, Sendable {
        var conditions: String
        /// Why the conditions were changed; nil for the first round.
        var reason: String?
        var at: String
        var matches: [String]
        var cannotJudge: Int
        var nonMatches: Int
    }

    struct Match: Codable, Equatable, Sendable {
        var sampleUID: String
        var sample: String
        var substrate: String
        /// The most angles compared under one condition, and how many of them were measured more than once.
        var angles: Int
        var anglesRepeated: Int
        /// What to keep in mind about the match, as the run says it; nil when there is nothing.
        var caveats: [String]?
        var measurements: [Measurement]
    }

    /// One temperature, current and frequency at which a Sample meets the conditions.
    struct Measurement: Codable, Equatable, Sendable {
        struct Row: Codable, Equatable, Sendable {
            var angle: String
            var cells: [String]
        }
        var at: String
        /// What each condition said, with the number that decided.
        var because: [String]
        var columns: [String]
        var rows: [Row]
        /// Figures of this update.
        var figures: [String]
    }

    struct Other: Codable, Equatable, Sendable {
        var sampleUID: String
        var sample: String
        var because: [String]
    }

    /// The label and the question as the researcher wrote them in the Research Plan (`planRevision` of the update).
    var task: String
    var question: String
    /// Every condition of the last round with the settings it used.
    var conditions: [String]
    var comparedWithin: String
    var rounds: [Round]
    var matches: [Match]
    var cannotJudge: [Other]
    var nonMatches: Int
    var notes: [String]
    /// What the Library held to look at (`screenedDatasets`): when that list is another one now, the result may be out of date.
    var measured: [ResearchDatasetRef]
    /// The researcher's conditions for this task as the plan gave them; nil when it gave none. The last round shows what was used.
    var rule: String?
}

/// An approved screening result with its figures, to be saved right before the update that builds on it: both or neither.
struct ResearchScreeningSave: Sendable {
    var draft: ResearchDraft
    var figuresFolder: URL?
}

/// A screening task the Research Plan gives a topic, for `topics show`: an agent that works on the topic finds here which
/// question and conditions are the researcher's, and whether their result is there.
struct ResearchScreeningTask: Codable, Equatable, Sendable {
    var label: String
    var question: String
    var rule: String?
    /// `notScreened`, `current`, `changed` (the measurements changed since) or `ruleChanged` (the plan has another rule now).
    var state: String
    /// The newest result of this question, and whether it was found with the rule.
    var updateID: String?
    var usedRule: Bool?
    var next: String
}

/// Whether the Library still holds what a published screening looked at.
struct ResearchScreeningStatus: Codable, Equatable, Sendable {
    var updateID: String
    /// `current` or `changed`.
    var state: String
    var added: Int
    var revised: Int
    var gone: Int
}

extension ResearchTopicService {
    /// The Datasets a screening can look at, with their revisions: those of 3ω and those whose type nobody confirmed.
    func screenedDatasets() throws -> [ResearchDatasetRef] {
        try assets.listMeasurementCatalog(includeSourceOnly: false, rootURL: rootURL).datasets
            .filter { $0.workflowID == nil || WorkflowKey.threeOmega.matches($0.workflowID) }
            .map { .init(id: $0.datasetID, revision: $0.revision) }.sorted { $0.id < $1.id }
    }

    /// nil when no update is a screening result. Nothing is screened again here.
    func screeningStatuses(of updates: [ResearchUpdate]) throws -> [ResearchScreeningStatus]? {
        let screened = updates.compactMap { update in update.screening.map { (id: update.id, measured: $0.measured) } }
        guard !screened.isEmpty else { return nil }
        func revisions(_ refs: [ResearchDatasetRef]) -> [String: Int?] { Dictionary(refs.map { ($0.id, $0.revision) }, uniquingKeysWith: { first, _ in first }) }
        let now = revisions(try screenedDatasets())
        return screened.map { item in
            let then = revisions(item.measured)
            let revised = now.filter { then[$0.key] != nil && then[$0.key] != $0.value }.count
            let (added, gone) = (now.keys.filter { then[$0] == nil }.count, then.keys.filter { now[$0] == nil }.count)
            return .init(updateID: item.id, state: added + revised + gone == 0 ? "current" : "changed", added: added, revised: revised, gone: gone)
        }
    }

    /// What a screening needs in place of a claim.
    static func screeningProblems(_ screening: ResearchScreening, draft: ResearchDraft, set: ResearchFigureSet?) -> [String] {
        var problems: [String] = []
        if !draft.claims.isEmpty || !draft.evidence.isEmpty { problems.append("A screening result has no claims and no evidence of its own.") }
        if screening.task.isEmpty || screening.question.isEmpty || screening.rounds.isEmpty { problems.append("A screening result needs its task, its question and at least one round.") }
        let figures = Set((set?.figures ?? []).map(\.id))
        for id in screening.matches.flatMap(\.measurements).flatMap(\.figures) where !figures.contains(id) {
            problems.append("The screening names figure \(id), which is not in the figure set.")
        }
        return problems
    }
}
