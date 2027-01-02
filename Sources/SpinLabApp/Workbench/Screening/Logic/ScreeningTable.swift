import Foundation

/// The values of one group as a table: one row per angle, one column per harmonic, every repeat kept.
package enum ScreeningTable {
    package static func rows(_ group: ScreeningSampleResult.Group) -> (harmonics: [Int], rows: [(angle: String, cells: [String])]) {
        let harmonics = Set(group.values.map(\.harmonic)).sorted()
        let byAngle = Dictionary(grouping: group.values, by: { $0.angleDeg })
        let rows = byAngle.keys.sorted { ($0 ?? .infinity) < ($1 ?? .infinity) }.map { angle -> (angle: String, cells: [String]) in
            let there = byAngle[angle] ?? []
            return (angle: angle.map { String(format: "%g°", $0) } ?? "angle not readable", cells: harmonics.map { cell(there, harmonic: $0) })
        }
        return (harmonics, rows)
    }

    /// HFE; where it does not exist, that is said and WA is shown as WA.
    private static func cell(_ values: [ScreeningValue], harmonic: Int) -> String {
        let here = values.filter { $0.harmonic == harmonic }
        guard !here.isEmpty else { return "not recorded" }
        return here.filter { $0.method == "HFE" }.map { hfe in
            if let value = hfe.value { return ScreeningConditions.number(value) }
            let wa = here.first { $0.method == "WA" && $0.datasetID == hfe.datasetID && $0.device == hfe.device }?.value
            return "no HFE" + (wa.map { " (WA \(ScreeningConditions.number($0)))" } ?? "")
        }.joined(separator: " / ")
    }
}
