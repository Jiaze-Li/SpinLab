import Foundation
import SpinLabCore

/// `above(1w, 0.1)` and `below(1w, 0.1)`: R_AHE of at least one sweep has a magnitude above (below) this many ohm.
struct ValueLimitCondition: ScreeningCondition {
    static let forms = [
        (name: "above", usage: "above(1w, 0.1) = R_AHE of some device is larger than 0.1 ohm in magnitude"),
        (name: "below", usage: "below(1w, 0.1) = R_AHE of some device is smaller than 0.1 ohm in magnitude"),
    ]

    private let name: String
    private let harmonic: Int
    private let limit: Double
    private let method: String

    init(name: String, arguments: [String]) throws {
        var arguments = arguments
        self.name = name
        method = ScreeningConditions.method(from: &arguments)
        harmonic = try ScreeningConditions.harmonic(arguments.first, in: name)
        guard arguments.count == 2, let limit = Double(arguments[1]), limit.isFinite, limit >= 0 else {
            throw AppError.validation("\(name) needs a harmonic and a number of ohm, for example \(name)(1w, 0.1)")
        }
        self.limit = limit
    }

    var text: String { "\(name)(\(harmonic)w, \(String(format: "%g", limit)), \(method))" }

    func judge(_ group: ScreeningGroup, of _: [ScreeningGroup]) -> ScreeningFinding {
        let asked = group.values.filter { $0.quantity == "R_AHE" && $0.harmonic == harmonic && $0.method == method }
        let magnitudes = asked.compactMap(\.value).map { abs($0) }
        var finding = ScreeningFinding(
            condition: text, verdict: .cannotJudge,
            because: "\(harmonic)ω is not recorded"
        )
        guard let extreme = name == "above" ? magnitudes.max() : magnitudes.min() else {
            if !asked.isEmpty { finding.because = "\(harmonic)ω has no \(method) value" }
            return finding
        }
        let holds = name == "above" ? extreme > limit : extreme < limit
        if !holds, magnitudes.count < asked.count {
            finding.because = "\(harmonic)ω has no \(method) value in every sweep"
            return finding
        }
        finding.verdict = holds ? .yes : .no
        finding.because = "\(harmonic)ω: \(name == "above" ? "largest" : "smallest") |R_AHE| is \(ScreeningConditions.number(extreme)) Ω"
        return finding
    }
}
