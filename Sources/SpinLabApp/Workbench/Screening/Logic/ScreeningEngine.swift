import Foundation

/// Asks one question of the groups of each Sample. The same groups and the same question always give the same answer. It knows
/// no condition and no measurement type.
enum ScreeningEngine {
    struct Sample: Sendable {
        var uid: String
        var name: String
        var batchID: String
        var substrate: String
        /// Ordered by temperature, current and frequency.
        var groups: [ScreeningGroup]
        /// Measurements of this Sample that could not be read, with the reason.
        var unread: [String]
    }

    /// A Sample is a match when one group meets the whole question. It is a non-match only when everything needed was there:
    /// with a group that cannot be judged or a file that could not be read it is `cannotJudge`.
    static func judge(_ sample: Sample, question: ScreeningQuestion) -> ScreeningSampleResult {
        let groups = sample.groups.map { group -> ScreeningSampleResult.Group in
            let answer = question.judge(group, of: sample.groups)
            return .init(temperatureK: group.temperatureK, currentRmsA: group.currentRmsA, frequencyHz: group.frequencyHz,
                         verdict: answer.verdict, findings: answer.findings, values: group.values)
        }
        func untested(_ group: ScreeningSampleResult.Group) -> Bool {
            group.verdict == .cannotJudge && group.findings.contains(where: \.nothingToCompare)
        }
        let tested = groups.contains { !untested($0) } ? groups.filter { !untested($0) } : groups
        let verdict: ScreeningVerdict = tested.contains { $0.verdict == .yes } ? .yes
            : tested.isEmpty || !sample.unread.isEmpty || tested.contains { $0.verdict == .cannotJudge } ? .cannotJudge : .no

        let deciding = tested.filter { $0.verdict == verdict }
        var because = deciding.map { group -> String in
            let said = group.findings.filter { verdict == .yes || $0.verdict == verdict }.map(\.because)
            return "\(place(group)): \(said.joined(separator: "; "))"
        }
        if groups.isEmpty, sample.unread.isEmpty { because.append("no value was extracted") }
        if verdict != .yes { because += sample.unread }
        let support = (deciding.isEmpty ? tested : deciding).map(angles).max { $0 < $1 } ?? (0, 0)
        return ScreeningSampleResult(
            sampleUID: sample.uid, sample: sample.name, batchID: sample.batchID, substrate: sample.substrate, verdict: verdict,
            because: because, angles: support.0, anglesRepeated: support.1, groups: groups,
            caveats: verdict == .yes ? caveats(deciding) : nil
        )
    }

    /// A difference below this many errors is weak evidence.
    private static let weakBelowErrors = 3.0

    private static func caveats(_ matches: [ScreeningSampleResult.Group]) -> [String]? {
        let sizes = matches.flatMap(\.findings).compactMap(\.differenceInErrors)
        guard let largest = sizes.max() else { return nil }
        var out: [String] = []
        if Set(matches.map { $0.temperatureK.rounded() }).count == 1 { out.append("one temperature only") }
        if largest < weakBelowErrors { out.append(String(format: "weak evidence: the difference is %.1f times its error", largest)) }
        return out.isEmpty ? nil : out
    }

    /// The better supported first: more angles, then more of them repeated, then by name.
    static func ordered(_ results: [ScreeningSampleResult]) -> [ScreeningSampleResult] {
        results.sorted { (-$0.angles, -$0.anglesRepeated, $0.sample, $0.sampleUID) < (-$1.angles, -$1.anglesRepeated, $1.sample, $1.sampleUID) }
    }

    static func place(_ group: ScreeningSampleResult.Group) -> String {
        var parts = [String(format: "%.4g K", group.temperatureK), String(format: "%.3g mA", group.currentRmsA * 1000)]
        parts.append(group.frequencyHz.map { String(format: "%.4g Hz", $0) } ?? "frequency not recorded")
        return parts.joined(separator: ", ")
    }

    /// Angles with a value, and those with values from more than one Dataset.
    private static func angles(_ group: ScreeningSampleResult.Group) -> (Int, Int) {
        let byAngle = Dictionary(grouping: group.values.filter { $0.angleDeg != nil && $0.value != nil }, by: { $0.angleDeg ?? 0 })
        return (byAngle.count, byAngle.values.filter { Set($0.map(\.datasetID)).count > 1 }.count)
    }
}
