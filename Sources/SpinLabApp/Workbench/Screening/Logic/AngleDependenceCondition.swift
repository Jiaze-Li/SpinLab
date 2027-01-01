import Foundation
import SpinLabCore

/// `flat(1w)` and `varies(3w)`: whether R_AHE of one harmonic is about the same on the devices of every angle.
///
/// The rule. An angle spans all its values; repeats and several devices at one angle widen it and are never averaged. The
/// difference between the angles is then at least the largest gap between the spans of two angles and at most the whole range,
/// both in percent of the largest magnitude. `varies` holds when it is at least the limit, `flat` when it is at most the limit;
/// when the limit lies inside what the repeats allow, it cannot be judged. An angle that was measured but has no value of this
/// harmonic can be the one that differs, so without it nobody can say that all angles agree.
struct AngleDependenceCondition: ScreeningCondition {
    static let forms = [
        (name: "flat", usage: "flat(1w, 10%) = R_AHE differs by at most 10% between the angles"),
        (name: "varies", usage: "varies(3w, 30%) = R_AHE differs by at least 30% between the angles"),
    ]
    static let usualLimitPercent = ["flat": 10.0, "varies": 30.0]

    private let name: String
    private let harmonic: Int
    private let limitPercent: Double
    private let method: String

    init(name: String, arguments: [String]) throws {
        var arguments = arguments
        self.name = name
        method = ScreeningConditions.method(from: &arguments)
        harmonic = try ScreeningConditions.harmonic(arguments.first, in: name)
        var limit = Self.usualLimitPercent[name] ?? 0
        if arguments.count == 2 {
            guard arguments[1].hasSuffix("%"), let stated = Double(arguments[1].dropLast()), stated > 0, stated <= 200 else {
                throw AppError.validation("\(name) takes its limit in percent, for example \(name)(\(harmonic)w, 20%)")
            }
            limit = stated
        } else if arguments.count > 2 {
            throw AppError.validation("\(name) takes a harmonic and a limit in percent, for example \(name)(\(harmonic)w, 20%)")
        }
        limitPercent = limit
    }

    var text: String { "\(name)(\(harmonic)w, \(String(format: "%g", limitPercent))%, \(method))" }

    func judge(_ group: ScreeningGroup, of _: [ScreeningGroup]) -> ScreeningFinding {
        let asked = group.values.filter { $0.quantity == "R_AHE" && $0.harmonic == harmonic && $0.method == method && $0.angleDeg != nil }
        var finding = ScreeningFinding(
            condition: text, verdict: .cannotJudge,
            because: "\(harmonic)ω is not recorded"
        )
        func key(_ value: ScreeningValue) -> Int { Int(((value.angleDeg ?? 0) * 10).rounded()) }
        let measured = Set(group.values.filter { $0.angleDeg != nil }.map(key))
        guard measured.count >= 2 else {
            finding.because = measured.isEmpty ? "no angle can be read from the device names" : "only one angle was measured under one condition"
            finding.nothingToCompare = true
            return finding
        }
        guard !asked.isEmpty else { return finding }
        let values = Dictionary(grouping: asked.filter { $0.value != nil }, by: key).mapValues { $0.compactMap(\.value) }
        let missing = measured.subtracting(values.keys).sorted()
        guard values.count >= 2 else {
            finding.because = "\(harmonic)ω has a \(method) value at fewer than two angles"
            return finding
        }
        let spans = values.values.map { ($0.min() ?? 0, $0.max() ?? 0) }
        let largest = spans.map { max(abs($0.0), abs($0.1)) }.max() ?? 0
        guard largest > 0 else {
            finding.because = "\(harmonic)ω is zero at every angle"
            return finding
        }
        let highestStart = spans.map(\.0).max() ?? 0, lowestEnd = spans.map(\.1).min() ?? 0
        let atLeast = max(0, highestStart - lowestEnd) / largest * 100
        let atMost = ((spans.map(\.1).max() ?? 0) - (spans.map(\.0).min() ?? 0)) / largest * 100
        let size = atMost - atLeast < 0.05 ? String(format: "%.1f%%", atMost) : String(format: "%.1f%% to %.1f%% (repeats)", atLeast, atMost)
        finding.because = "\(harmonic)ω differs by \(size) between the angles"

        let wantsDifference = name == "varies"
        let holds = wantsDifference ? atLeast >= limitPercent : atMost <= limitPercent
        let fails = wantsDifference ? atMost < limitPercent : atLeast > limitPercent
        // What is left to say when every angle that has a value agrees, and one has none.
        let needsEveryAngle = wantsDifference ? fails : holds
        if needsEveryAngle, !missing.isEmpty {
            finding.because = "\(harmonic)ω has no \(method) value at \(missing.map { String(format: "%g°", Double($0) / 10) }.joined(separator: ", "))"
        } else {
            finding.verdict = holds ? .yes : fails ? .no : .cannotJudge
            if finding.verdict == .cannotJudge { finding.because += ", so the limit lies within the repeats" }
        }
        return finding
    }
}
