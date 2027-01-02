import Foundation
import SpinLabScreening

/// The file `--out` of a screening command: the whole list with the numbers of every match and the reasons for every other Sample.
/// All other numbers are in the saved run it names. What the command prints is `ScreeningDigest`.
struct ScreeningSummary: Codable, Sendable {
    struct Match: Codable, Sendable {
        struct Condition: Codable, Sendable {
            var at: String
            /// Set where groups that do not match stand in the list too (`ScreeningDetail`).
            var verdict: String?
            /// What each condition said, including an alternative that was not met.
            var findings: [String]
            /// One line per angle with R_AHE in ohm of every harmonic; repeats are separated by "/".
            var ohmByAngle: [String]
            /// The Datasets behind those numbers, so that evidence can name them. Repeats of an angle stand in the order of their numbers.
            var datasets: [Sweep]
            var figures: [String]
        }
        struct Sweep: Codable, Equatable, Sendable {
            var angle: String
            var device: String
            var datasetID: String
        }
        var sample: String
        var sampleUID: String
        var substrate: String
        var angles: Int
        var anglesRepeated: Int
        var conditions: [Condition]
        var caveats: [String]?
        var score: Double?
        var bucket: ScreeningBucket?
        var scoreBreakdown: HigherOrderScoreBreakdown?
    }

    struct Other: Codable, Equatable, Sendable {
        var sample: String
        var sampleUID: String
        var because: [String]
        var score: Double?
        var bucket: ScreeningBucket?
        var scoreBreakdown: HigherOrderScoreBreakdown?
    }

    var schema = "spinlab.screening-summary/v1"
    /// nil in the answer of `topics screen`: a task is approved by its name, not by an id.
    var run: String?
    var state: String
    var question: String
    var conditions: [String]
    var comparedWithin: String
    var counts: [String: Int]
    var matches: [Match]
    var cannotJudge: [Other]
    var nonMatches: [Other]
    var notes: [String]
    /// Open this to read the run.
    var page: String?
    var repeatWith: String?

    init(_ report: ScreeningReport, page: URL) {
        let folder = page.deletingLastPathComponent()
        run = report.id
        state = report.state
        question = report.question
        conditions = report.conditions
        comparedWithin = report.comparedWithin
        counts = report.counts
        matches = report.matches.map { match in
            Match(sample: match.sample, sampleUID: match.sampleUID, substrate: match.substrate, angles: match.angles, anglesRepeated: match.anglesRepeated,
                  conditions: match.groups.filter { $0.verdict == .yes }.map { Self.condition($0, folder: folder) }, caveats: match.caveats, score: match.score, bucket: match.bucket, scoreBreakdown: match.scoreBreakdown)
        }
        func others(_ results: [ScreeningSampleResult]) -> [Other] {
            results.map {
                Other(sample: $0.sample, sampleUID: $0.sampleUID, because: $0.because,
                      score: $0.score, bucket: $0.bucket, scoreBreakdown: $0.scoreBreakdown)
            }
        }
        cannotJudge = others(report.cannotJudge)
        nonMatches = others(report.nonMatches)
        notes = report.notes
        self.page = page.path
        repeatWith = "--inbox-agent analyze screen --run \(report.id)"
    }

    /// One group with its numbers; `folder` is that of the run, where its figures are.
    static func condition(_ group: ScreeningSampleResult.Group, folder: URL) -> Match.Condition {
        let (harmonics, rows) = ScreeningTable.rows(group)
        return .init(
            at: ScreeningEngine.place(group), findings: group.findings.map { "\($0.condition): \($0.verdict.rawValue), \($0.because)" },
            ohmByAngle: rows.map { row in "\(row.angle): " + zip(harmonics, row.cells).map { "\($0)ω \($1)" }.joined(separator: ", ") },
            datasets: sweeps(group), figures: group.figures.map { folder.appending(path: $0).path }
        )
    }

    /// One line per device and Dataset, in the order of the rows and repeats of `ohmByAngle`.
    private static func sweeps(_ group: ScreeningSampleResult.Group) -> [Match.Sweep] {
        var seen: Set<String> = []
        let values = group.values.filter { seen.insert("\($0.device)|\($0.datasetID)").inserted }
        return values.enumerated().sorted { ($0.element.angleDeg ?? .infinity, $0.offset) < ($1.element.angleDeg ?? .infinity, $1.offset) }.map { _, value in
            .init(angle: value.angleDeg.map { String(format: "%g°", $0) } ?? "angle not readable", device: value.device, datasetID: value.datasetID)
        }
    }

    var withoutRun: ScreeningSummary {
        var out = self
        (out.run, out.page, out.repeatWith) = (nil, nil, nil)
        return out
    }
}
