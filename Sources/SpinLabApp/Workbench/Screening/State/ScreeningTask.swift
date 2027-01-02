import CryptoKit
import Foundation
import SpinLabCore
import SpinLabScreening

/// A question the researcher wrote into the Research Plan for screening, on one line: a label, the topic it belongs to, the
/// question in their own words and the conditions that answer it, such as
/// `筛选 A（SRO 非线性输运）：一阶各角度近似相同，二阶或三阶随角度变。规则：higheronly(2w, 3w)`. Topic and rule may be left out.
/// Only the plan defines it: no command takes the question or writes the rule.
struct ScreeningTask: Codable, Equatable, Sendable {
    var label: String
    var question: String
    /// The topic as the researcher named it; nil when the line names none.
    var topic: String?
    /// The researcher's conditions, used whenever an agent names no others.
    var rule: String?

    static let form = "`筛选 A（topic）：question。规则：conditions` or `Screening A (topic): question. Rule: conditions`"

    static func all(inPlan markdown: String) -> [ScreeningTask] {
        let line = #/^[\s#>*\-]*(?:筛选任务|筛选|任务|screening)\s*([\p{L}\p{N}_\-]{1,20})\**\s*(?:[(（]\s*([^:：]+?)\s*[)）]\s*)?\**\s*[:：]\**\s*(.+?)[\s*]*$/#.ignoresCase()
        let ruled = #/^(.+?)[\s。．.;；,，]*(?:规则|\brule)\s*[:：]\s*(.+?)[\s`。．.;；]*$/#.ignoresCase()
        return markdown.split(whereSeparator: \.isNewline).compactMap { text in
            guard let match = try? line.wholeMatch(in: String(text)) else { return nil }
            var task = ScreeningTask(label: String(match.1), question: String(match.3), topic: match.2.map { String($0) })
            if let parts = try? ruled.wholeMatch(in: task.question) {
                (task.question, task.rule) = (String(parts.1), halfWidth(String(parts.2)))
            }
            return task
        }
    }

    /// Conditions as the engine reads them, also when they were typed with a Chinese keyboard.
    private static func halfWidth(_ text: String) -> String {
        let plain: [Character: Character] = ["（": "(", "）": ")", "，": ",", "、": ",", "％": "%", "　": " "]
        return String(text.filter { $0 != "`" }.map { plain[$0] ?? $0 }).trimmingCharacters(in: .whitespaces)
    }

    /// The topics the line can mean: the one with this id or title, or else every one whose title contains the name.
    func named(among topics: [(id: String, title: String)]) -> [String] {
        func words(_ text: String) -> String { text.lowercased().filter { !$0.isWhitespace } }
        guard let topic else { return [] }
        let exact = topics.filter { $0.id == topic || words($0.title) == words(topic) }
        return (exact.isEmpty ? topics.filter { words($0.title).contains(words(topic)) } : exact).map(\.id)
    }

    /// Whether these conditions are the researcher's rule; true when the line has none.
    func isRule(_ conditions: String) -> Bool {
        func words(_ text: String) -> String { text.lowercased().filter { !$0.isWhitespace } }
        return rule.map { words($0) == words(conditions) } ?? true
    }

    static func named(_ label: String, inPlan markdown: String) throws -> ScreeningTask {
        let tasks = all(inPlan: markdown)
        let found = tasks.filter { $0.label.lowercased() == label.lowercased() }
        guard let task = found.first else {
            let known = tasks.isEmpty ? "It has none" : "It has: " + tasks.map(\.label).joined(separator: ", ")
            throw AppError.validation("The Research Plan has no screening task \(label). \(known). Only the researcher adds one, as a line \(form) in the plan; tell them and stop")
        }
        guard found.count == 1 else { throw AppError.validation("The Research Plan has more than one screening task \(label). Only the researcher can change the plan; tell them and stop") }
        return task
    }
}

/// What an agent has tried for one task since its last published result. SpinLab writes it down when it shows a result, so
/// approving can only mean the result shown last.
struct ScreeningTaskRounds: Codable, Equatable, Sendable {
    struct Round: Codable, Equatable, Sendable {
        /// The id of the saved run (`ScreeningStore`).
        var run: String
        var shown: ResearchScreening.Round
    }

    var topicID: String
    var task: ScreeningTask
    var rounds: [Round] = []
    /// Set once approved and saved; the next screening starts a new list.
    var publishedUpdateID: String?
}

/// One file per topic and task under `tasks/` of the screening folder, never in the Library.
struct ScreeningTaskStore {
    var runs: ScreeningStore

    private func file(_ topicID: String, _ label: String) -> URL {
        let name = SHA256.hash(data: Data("\(topicID)|\(label.lowercased())".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return runs.folder.appending(path: "tasks/\(name).json")
    }

    func load(topicID: String, task: ScreeningTask) throws -> ScreeningTaskRounds? {
        let file = file(topicID, task.label)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(ScreeningTaskRounds.self, from: Data(contentsOf: file))
    }

    func save(_ rounds: ScreeningTaskRounds) throws {
        let file = file(rounds.topicID, rounds.task.label)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ScreeningRun.encode(rounds).write(to: file, options: .atomic)
    }
}

extension ScreeningTaskRounds {
    /// Adds the result an agent is about to be shown.
    mutating func add(_ report: ScreeningReport, reason: String?, at time: String) {
        rounds.append(.init(run: report.id, shown: .init(
            conditions: report.question, reason: reason, at: time, matches: report.matches.map(\.sample),
            cannotJudge: report.cannotJudge.count, nonMatches: report.nonMatches.count
        )))
    }

    /// The approved result as it is stored. `figures` are those SpinLab drew for it, from the Datasets of the matching groups
    /// only. A group that ended without a figure is said in the notes.
    func published(_ report: ScreeningReport, figures: [ResearchFigure], measured: [ResearchDatasetRef]) -> ResearchScreening {
        var screening = ResearchScreening(
            task: task.label, question: task.question, conditions: report.conditions, comparedWithin: report.comparedWithin, rounds: rounds.map(\.shown),
            matches: report.matches.map { match in
                .init(sampleUID: match.sampleUID, sample: match.sample, substrate: match.substrate, angles: match.angles, anglesRepeated: match.anglesRepeated,
                      caveats: match.caveats, measurements: match.groups.filter { $0.verdict == .yes }.map { Self.measurement($0, figures: figures.filter { $0.sampleUID == match.sampleUID }) })
            },
            cannotJudge: report.cannotJudge.map { .init(sampleUID: $0.sampleUID, sample: $0.sample, because: $0.because) },
            nonMatches: report.nonMatches.count, notes: report.notes, measured: measured, rule: task.rule
        )
        screening.notes += screening.matches.flatMap { match in
            match.measurements.filter(\.figures.isEmpty).map { "SpinLab could not draw a figure of \(match.sample) at \($0.at); its numbers stand." }
        }
        return screening
    }

    /// `figures` are those of the group's Sample. A figure belongs to the group whose sweeps it shows.
    private static func measurement(_ group: ScreeningSampleResult.Group, figures: [ResearchFigure]) -> ResearchScreening.Measurement {
        let (harmonics, rows) = ScreeningTable.rows(group)
        let datasets = Set(group.values.map(\.datasetID))
        return .init(
            at: ScreeningEngine.place(group), because: group.findings.map { "\($0.condition): \($0.verdict.rawValue), \($0.because)" },
            columns: harmonics.map { "R_AHE \($0)ω (Ω)" }, rows: rows.map { .init(angle: $0.angle, cells: $0.cells) },
            figures: figures.filter { !$0.datasets.isEmpty && $0.datasets.allSatisfy { datasets.contains($0.id) } }
                .sorted { ($0.harmonic ?? 0, $0.id) < ($1.harmonic ?? 0, $1.id) }.map(\.id)
        )
    }
}
