import Foundation

/// What `analyze screen` prints: the whole list with the numbers of every match and one reason for every other Sample. All
/// other numbers are in the saved run it names.
struct ScreeningSummary: Codable, Sendable {
    struct Match: Codable, Sendable {
        struct Condition: Codable, Sendable {
            var at: String
            /// What each condition said, including an alternative that was not met.
            var findings: [String]
            /// One line per angle with R_AHE in ohm of every harmonic; repeats are separated by "/".
            var ohmByAngle: [String]
            var figures: [String]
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

    init(_ report: ScreeningRun.Report, page: URL) {
        let folder = page.deletingLastPathComponent()
        run = report.id
        state = report.state
        question = report.question
        conditions = report.conditions
        comparedWithin = report.comparedWithin
        counts = report.counts
        matches = report.matches.map { match in
            Match(sample: match.sample, sampleUID: match.sampleUID, substrate: match.substrate, angles: match.angles, anglesRepeated: match.anglesRepeated,
                  conditions: match.groups.filter { $0.verdict == .yes }.map { group in
                      let (harmonics, rows) = ScreeningTable.rows(group)
                      return .init(
                          at: ScreeningEngine.place(group), findings: group.findings.map { "\($0.condition): \($0.verdict.rawValue), \($0.because)" },
                          ohmByAngle: rows.map { row in "\(row.angle): " + zip(harmonics, row.cells).map { "\($0)ω \($1)" }.joined(separator: ", ") },
                          figures: group.figures.map { folder.appending(path: $0).path }
                      )
                  }, caveats: match.caveats, score: match.score, bucket: match.bucket, scoreBreakdown: match.scoreBreakdown)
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

    var withoutRun: ScreeningSummary {
        var out = self
        (out.run, out.page, out.repeatWith) = (nil, nil, nil)
        return out
    }
}
