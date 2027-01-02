import AnalysisCommon
import Foundation
import SpinLabCore

/// The values an analysis gets from SpinLab: R_AHE of one harmonic by one method, as `analyze run` gives it. The one place that says
/// which number of a Dataset that is and what counts as the same condition, for the analysis of a Sample (`AnalysisOfSamples`) and
/// for the check before a result is published (`AnalysisToolPublication`).
enum AnalysisValues {
    typealias Sweep = ThreeOmegaReadOnlyAnalysis.Sweep

    static let quantity = "R_AHE", unit = "Ω", methods = ["HFE", "WA"]

    /// `sweeps` are those of one Dataset. The 1ω value comes from the sweep of the lowest harmonic, and only when all used the same rows.
    static func value(_ harmonic: Int, _ method: String, in sweeps: [Sweep]) -> Double? {
        if harmonic == 1 {
            guard Set(sweeps.map(\.omittedRows)).count == 1, let sweep = first(sweeps) else { return nil }
            return method == "HFE" ? sweep.rahe1omegaHFEOhm : sweep.rahe1omegaWAOhm
        }
        let sweep = sweeps.first { $0.harmonic == harmonic }
        return method == "HFE" ? sweep?.raheHFEOhm : sweep?.raheWAOhm
    }

    /// Why there is no value.
    static func absence(_ harmonic: Int, _ method: String, in sweeps: [Sweep]) -> String {
        if harmonic == 1, Set(sweeps.map(\.omittedRows)).count > 1 { return "the harmonics of this Dataset used different rows, so there is no single 1ω value" }
        let sweep = harmonic == 1 ? first(sweeps) : sweeps.first { $0.harmonic == harmonic }
        return sweep?.absences.first { $0.quantity == "\(harmonic)ω \(method)" }?.reason ?? "the Dataset records no \(harmonic)ω signal"
    }

    static func first(_ sweeps: [Sweep]) -> Sweep? { sweeps.min { $0.harmonic < $1.harmonic } }

    /// Measured alike but for the condition the analysis follows, by the limits SpinLab compares devices with.
    static func sameCondition(_ a: Sweep, _ b: Sweep, but axis: AnalysisAxis) -> Bool {
        let limits = ThreeOmegaSampleComparison.Settings()
        func close(_ x: Double, _ y: Double, _ part: Double) -> Bool { abs(x - y) <= part * max(abs(x), abs(y)) }
        let sameFrequency = switch (a.frequencyHz, b.frequencyHz) {
        case let (x?, y?): close(x, y, limits.frequencyRelativeTolerance)
        case (nil, nil): true
        default: false
        }
        let rest = axis == .angle ? abs(a.temperatureK - b.temperatureK) <= limits.temperatureToleranceK : a.device == b.device
        return rest && close(abs(a.currentRmsA), abs(b.currentRmsA), limits.currentRelativeTolerance) && sameFrequency
    }

    /// Datasets, each as its sweeps, in groups that differ in nothing but the condition the analysis follows.
    static func series(_ datasets: [[Sweep]], along axis: AnalysisAxis) -> [[[Sweep]]] {
        let named = datasets.compactMap { sweeps in first(sweeps).map { (first: $0, all: sweeps) } }
        let devices = axis == .angle ? [named] : Dictionary(grouping: named, by: \.first.device).sorted { $0.key < $1.key }.map(\.value)
        return devices.flatMap { named in
            ThreeOmegaSampleComparison.clusterByCondition(named, settings: .init()) {
                .init(temperatureK: axis == .angle ? $0.first.temperatureK : 0, currentA: abs($0.first.currentRmsA), frequencyHz: $0.first.frequencyHz, tieBreaker: $0.first.datasetID)
            }.map { $0.map(\.all) }
        }
    }
}
