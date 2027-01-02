import Foundation
import SpinLabScreening

/// What a screening command prints: the answer as one page to read, with one line for every match. All numbers of one Sample are
/// a question of their own (`ScreeningDetail`); the whole list is in the saved run and in the file of `--out` (`ScreeningSummary`).
struct ScreeningDigest: Codable, Equatable, Sendable {
    /// Samples that share the reason why nobody can judge them.
    struct Reason: Codable, Equatable, Sendable {
        var because: String
        var samples: [String]
    }

    /// With a score: the matches just above the limit and the others just below it.
    struct NearTheLimit: Codable, Equatable, Sendable {
        var justIn: [String]
        var justOut: [String]
    }

    var schema = "spinlab.screening-digest/v1"
    /// nil in the answer of `topics screen`: a task is approved by its name, not by an id.
    var run: String?
    var state: String
    var question: String
    var conditions: [String]
    var comparedWithin: String
    var counts: [String: Int]
    /// Samples by `ScreeningBucket`, when the conditions sort them.
    var buckets: [String: Int]?
    /// Every match, the better supported first, with the numbers that decided at its clearest condition.
    var matches: [String]
    var nearTheLimit: NearTheLimit?
    var cannotJudge: [Reason]
    var notes: [String]
    /// Open this to read the run.
    var page: String?
    var repeatWith: String?
    /// How to ask for the numbers of one Sample.
    var more: String

    private static let reasonLimit = 12
    private static let nearby = 3

    /// `page` is nil where the run is not named.
    init(_ report: ScreeningReport, page: URL?, more: String) {
        run = page == nil ? nil : report.id
        state = report.state
        question = report.question
        conditions = report.conditions
        comparedWithin = report.comparedWithin
        counts = report.counts
        let sorted = Dictionary(grouping: (report.matches + report.cannotJudge + report.nonMatches).compactMap(\.bucket), by: \.rawValue).mapValues(\.count)
        buckets = sorted.isEmpty ? nil : sorted
        matches = report.matches.map(Self.line)
        let (lowest, highest) = (report.matches.filter { $0.score != nil }.suffix(Self.nearby), report.nonMatches.filter { $0.score != nil }.prefix(Self.nearby))
        nearTheLimit = lowest.isEmpty && highest.isEmpty ? nil : .init(justIn: lowest.reversed().map(Self.scored), justOut: highest.map(Self.scored))
        cannotJudge = Self.reasons(report.cannotJudge)
        notes = report.notes
        self.page = page?.path
        repeatWith = page == nil ? nil : "--inbox-agent analyze screen --run \(report.id)"
        self.more = more
    }

    private static func scored(_ result: ScreeningSampleResult) -> String {
        "\(result.sample): \(String(format: "%.1f", result.score ?? 0))"
    }

    private static func line(_ result: ScreeningSampleResult) -> String {
        let met = result.groups.filter { $0.verdict == .yes }
        var parts = [result.substrate.isEmpty ? result.sample : "\(result.sample) (\(result.substrate))"]
        if let score = result.score { parts.append(String(format: "score %.1f", score)) }
        parts.append("\(result.angles) angles, \(result.anglesRepeated) repeated")
        parts.append(met.count == 1 ? "1 condition" : "\(met.count) conditions")
        func weight(_ group: ScreeningSampleResult.Group) -> (Double, Double) {
            (group.findings.compactMap(\.score).max() ?? 0, group.findings.compactMap(\.differenceInErrors).max() ?? 0)
        }
        if let clearest = met.max(by: { weight($0) < weight($1) }) {
            parts.append("\(ScreeningEngine.place(clearest)): " + clearest.findings.filter { $0.verdict == .yes }.map(\.because).joined(separator: "; "))
        }
        return (parts + (result.caveats ?? [])).joined(separator: " | ")
    }

    /// The reason without its temperature and current, so that Samples with the same one stand together.
    private static func reasons(_ results: [ScreeningSampleResult]) -> [Reason] {
        var order: [String] = []
        var samples: [String: [String]] = [:]
        for result in results {
            let text: String
            if result.because.contains(where: { $0.hasPrefix(ScreeningRun.unreadPrefix) }) {
                text = "a measurement could not be read"
            } else {
                let first = result.because.first ?? "nothing was measured"
                text = first.range(of: ": ").map { String(first[$0.upperBound...]) } ?? first
            }
            if samples[text] == nil { order.append(text) }
            samples[text, default: []].append(result.sample)
        }
        let all = order.map { Reason(because: $0, samples: samples[$0] ?? []) }.enumerated()
            .sorted { ($1.element.samples.count, $0.offset) < ($0.element.samples.count, $1.offset) }.map { $0.element }
        guard all.count > reasonLimit else { return all }
        return all.prefix(reasonLimit) + [Reason(because: "other reasons", samples: all.dropFirst(reasonLimit).flatMap(\.samples))]
    }
}
