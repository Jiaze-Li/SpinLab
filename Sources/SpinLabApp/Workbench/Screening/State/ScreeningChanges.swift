import Foundation
import SpinLabScreening

/// What is different from the result of the same task that was published last.
struct ScreeningChanges: Codable, Equatable, Sendable {
    /// The update that holds the earlier result.
    var since: String
    var publishedAt: String
    /// The conditions of the earlier result, when they were others.
    var conditionsThen: [String]?
    var added: [String]
    /// Matches of then that are none now, each with today's reason.
    var gone: [String]
    var stayed: Int
    /// Matches of both with other numbers or other conditions measured.
    var otherNumbers: [String]
    /// 3ω and unnamed Datasets of the Library since then.
    var datasetsAdded: Int
    var datasetsRevised: Int
    var datasetsGone: Int

    init?(_ report: ScreeningReport, since update: ResearchUpdate, status: ResearchScreeningStatus?) {
        guard let before = update.screening else { return nil }
        since = update.id
        publishedAt = update.createdAt
        conditionsThen = before.conditions == report.conditions ? nil : before.conditions
        let then = Dictionary(before.matches.map { ($0.sampleUID, $0) }, uniquingKeysWith: { first, _ in first })
        added = report.matches.filter { then[$0.sampleUID] == nil }.map(\.sample)
        let now = Dictionary((report.matches + report.cannotJudge + report.nonMatches).map { ($0.sampleUID, $0) }, uniquingKeysWith: { first, _ in first })
        gone = before.matches.compactMap { match in
            guard let today = now[match.sampleUID] else { return "\(match.sample): not in the Library's 3ω measurements any more" }
            return today.verdict == .yes ? nil : "\(match.sample): \(today.verdict.rawValue) now. \(today.because.first ?? "")"
        }
        let both = report.matches.filter { then[$0.sampleUID] != nil }
        stayed = both.count
        otherNumbers = both.compactMap { match in
            func rows(_ at: [(String, [ResearchScreening.Measurement.Row])]) -> [String: [ResearchScreening.Measurement.Row]] {
                Dictionary(at, uniquingKeysWith: { first, _ in first })
            }
            let old = rows((then[match.sampleUID]?.measurements ?? []).map { ($0.at, $0.rows) })
            let new = rows(match.groups.filter { $0.verdict == .yes }.map { group in
                (ScreeningEngine.place(group), ScreeningTable.rows(group).rows.map { .init(angle: $0.angle, cells: $0.cells) })
            })
            let changed = Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }.sorted()
            return changed.isEmpty ? nil : "\(match.sample): \(changed.joined(separator: "; "))"
        }
        (datasetsAdded, datasetsRevised, datasetsGone) = (status?.added ?? 0, status?.revised ?? 0, status?.gone ?? 0)
    }
}
