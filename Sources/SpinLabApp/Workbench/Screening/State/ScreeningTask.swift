import CryptoKit
import Foundation
import SpinLabCore

/// A question the researcher wrote into the Research Plan for screening, on one line: a label and the question in their own
/// words, such as `筛选 A：一阶各角度近似相同，二阶或三阶随角度变` or `Screening A: …`. Only the plan defines it: no command
/// takes the question, so an agent can choose the conditions but not what is asked.
struct ScreeningTask: Codable, Equatable, Sendable {
    var label: String
    var question: String

    static let form = "`筛选 A：…` or `Screening A: …`"

    static func all(inPlan markdown: String) -> [ScreeningTask] {
        let pattern = #/^[\s#>*\-]*(?:筛选任务|筛选|任务|screening)\s*([\p{L}\p{N}_\-]{1,20})\**\s*[:：]\**\s*(.+?)[\s*]*$/#.ignoresCase()
        return markdown.split(whereSeparator: \.isNewline).compactMap { line in
            guard let match = try? pattern.wholeMatch(in: String(line)) else { return nil }
            return ScreeningTask(label: String(match.1), question: String(match.2))
        }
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
    mutating func add(_ report: ScreeningRun.Report, reason: String?, at time: String) {
        rounds.append(.init(run: report.id, shown: .init(
            conditions: report.question, reason: reason, at: time, matches: report.matches.map(\.sample),
            cannotJudge: report.cannotJudge.count, nonMatches: report.nonMatches.count
        )))
    }

    /// The approved result as it is stored. `figures` are those SpinLab drew for it, from the Datasets of the matching groups
    /// only. A group that ended without a figure is said in the notes.
    func published(_ report: ScreeningRun.Report, figures: [ResearchFigure], measured: [ResearchDatasetRef]) -> ResearchScreening {
        var screening = ResearchScreening(
            task: task.label, question: task.question, conditions: report.conditions, comparedWithin: report.comparedWithin, rounds: rounds.map(\.shown),
            matches: report.matches.map { match in
                .init(sampleUID: match.sampleUID, sample: match.sample, substrate: match.substrate, angles: match.angles, anglesRepeated: match.anglesRepeated,
                      caveats: match.caveats, measurements: match.groups.filter { $0.verdict == .yes }.map { Self.measurement($0, figures: figures.filter { $0.sampleUID == match.sampleUID }) })
            },
            cannotJudge: report.cannotJudge.map { .init(sampleUID: $0.sampleUID, sample: $0.sample, because: $0.because) },
            nonMatches: report.nonMatches.count, notes: report.notes, measured: measured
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
