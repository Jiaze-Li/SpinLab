import Foundation
import SpinLabCore
import SpinLabScreening

/// Every number a saved screening result has of the Samples asked for (`--detail`). Nothing is read or calculated again.
struct ScreeningDetail: Codable, Sendable {
    struct Sample: Codable, Sendable {
        var sample: String
        var sampleUID: String
        var substrate: String
        /// "yes", "no" or "cannotJudge".
        var verdict: String
        var because: [String]
        var conditions: [ScreeningSummary.Match.Condition]
        var caveats: [String]?
        var score: Double?
        var bucket: ScreeningBucket?
        var scoreBreakdown: HigherOrderScoreBreakdown?
    }

    var schema = "spinlab.screening-detail/v1"
    /// nil in the answer of `topics screen`.
    var run: String?
    var question: String
    var samples: [Sample]

    /// `names` are Samples by name, UID or Batch; with `temperatureK` only what was measured there.
    init(_ report: ScreeningReport, folder: URL, names: [String], temperatureK: Double?) throws {
        let all = report.matches + report.cannotJudge + report.nonMatches
        let tolerance = ThreeOmegaSampleComparison.Settings().temperatureToleranceK
        var chosen: [String: ScreeningSampleResult] = [:]
        for name in names {
            let found = all.filter { result in [result.sample, result.sampleUID, result.batchID].contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
            guard !found.isEmpty else { throw AppError.validation("\(name) is no Sample of this screening result; name it as the result or `analyze list` does") }
            for result in found { chosen[result.sampleUID] = result }
        }
        run = report.id
        question = report.question
        samples = all.filter { chosen[$0.sampleUID] != nil }.map { result in
            Sample(
                sample: result.sample, sampleUID: result.sampleUID, substrate: result.substrate, verdict: result.verdict.rawValue, because: result.because,
                conditions: result.groups.filter { group in temperatureK.map { abs(group.temperatureK - $0) <= tolerance } ?? true }.map { group in
                    var condition = ScreeningSummary.condition(group, folder: folder)
                    condition.verdict = group.verdict.rawValue
                    return condition
                },
                caveats: result.caveats, score: result.score, bucket: result.bucket, scoreBreakdown: result.scoreBreakdown
            )
        }
    }

    var withoutRun: ScreeningDetail {
        var out = self
        out.run = nil
        return out
    }
}
