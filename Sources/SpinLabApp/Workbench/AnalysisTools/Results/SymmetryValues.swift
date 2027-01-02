import AnalysisSymmetry
import Foundation

/// The values the symmetry tool gets from SpinLab: R_AHE of one harmonic by one method, as `analyze run` gives it. The one place
/// that says which number of a Dataset that is, what half a turn does to it and what counts as one condition, for the analysis of
/// a Sample (`SymmetryOfSamples`) and for the check before a result is published (`AnalysisToolPublication`).
enum SymmetryValues {
    typealias Sweep = ThreeOmegaReadOnlyAnalysis.Sweep

    struct Kind: Equatable, Sendable {
        var harmonic: Int
        var method: String

        static let methods = ["HFE", "WA"]
        static let all = (1...3).flatMap { harmonic in methods.map { Kind(harmonic: harmonic, method: $0) } }

        /// A device is a Hall bar named by the angle of its current, so its Hall leads turn with it: half a turn changes the sign of the
        /// current and of the lead direction. The voltage of order n in the current then gets the factor (−1)^(n+1), in every crystal,
        /// for one state of the film in a field that does not turn with the device; HFE and WA keep it, being linear in the loop.
        var halfTurn: SymmetryInput.HalfTurn { harmonic % 2 == 1 ? .same : .opposite }

        /// `sweeps` are those of one Dataset. The 1ω value comes from the sweep of the lowest harmonic, and only when all used the same rows.
        func value(in sweeps: [Sweep]) -> Double? {
            if harmonic == 1 {
                guard Set(sweeps.map(\.omittedRows)).count == 1, let sweep = sweeps.min(by: { $0.harmonic < $1.harmonic }) else { return nil }
                return method == "HFE" ? sweep.rahe1omegaHFEOhm : sweep.rahe1omegaWAOhm
            }
            let sweep = sweeps.first { $0.harmonic == harmonic }
            return method == "HFE" ? sweep?.raheHFEOhm : sweep?.raheWAOhm
        }

        /// Why there is no value.
        func absence(in sweeps: [Sweep]) -> String {
            if harmonic == 1, Set(sweeps.map(\.omittedRows)).count > 1 { return "the harmonics of this Dataset used different rows, so there is no single 1ω value" }
            let sweep = harmonic == 1 ? sweeps.min { $0.harmonic < $1.harmonic } : sweeps.first { $0.harmonic == harmonic }
            return sweep?.absences.first { $0.quantity == "\(harmonic)ω \(method)" }?.reason ?? "the Dataset records no \(harmonic)ω signal"
        }
    }

    /// Measured alike, by the limits SpinLab compares devices with.
    static func sameCondition(_ a: Sweep, _ b: Sweep) -> Bool {
        let limits = ThreeOmegaSampleComparison.Settings()
        func close(_ x: Double, _ y: Double, _ part: Double) -> Bool { abs(x - y) <= part * max(abs(x), abs(y)) }
        let sameFrequency = switch (a.frequencyHz, b.frequencyHz) {
        case let (x?, y?): close(x, y, limits.frequencyRelativeTolerance)
        case (nil, nil): true
        default: false
        }
        return abs(a.temperatureK - b.temperatureK) <= limits.temperatureToleranceK
            && close(abs(a.currentRmsA), abs(b.currentRmsA), limits.currentRelativeTolerance) && sameFrequency
    }

    /// Datasets, each as its sweeps, in groups of one condition.
    static func conditions(_ datasets: [[Sweep]]) -> [[[Sweep]]] {
        let named = datasets.compactMap { sweeps in sweeps.min { $0.harmonic < $1.harmonic }.map { (first: $0, all: sweeps) } }
        return ThreeOmegaSampleComparison.clusterByCondition(named, settings: .init()) {
            .init(temperatureK: $0.first.temperatureK, currentA: abs($0.first.currentRmsA), frequencyHz: $0.first.frequencyHz, tieBreaker: $0.first.datasetID)
        }.map { $0.map(\.all) }
    }
}
