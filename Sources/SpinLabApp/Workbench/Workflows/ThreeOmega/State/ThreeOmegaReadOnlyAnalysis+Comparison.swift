import Foundation
import SpinLabDomain

/// The comparison part of the read-only 3ω report (#646, #1013): values of one Sample's devices under one condition, each with
/// where it was measured, and what they differ by. The groups are `ThreeOmegaSampleComparison`'s; nothing is judged here.
extension ThreeOmegaReadOnlyAnalysis {
    struct Comparison: Codable, Equatable, Sendable {
        var sampleUID: String
        /// 1 is the 1ω control; 2 or more is that harmonic.
        var harmonic: Int
        var extraction: String
        /// False for a failed input or a pooled control omitted because the harmonic row selections disagree.
        var complete: Bool
        var comparableGroups: [Group]
        /// At least two angles at one temperature and current, but no frequency is recorded: not confirmed to be one condition.
        var frequencyUnconfirmedGroups: [Group]
        var notComparableGroups: [Group]
        var excludedFromAngleView: [String]
        /// Sweeps without a value by this method, with the reason. The other method never stands in.
        var missingFits: [String]
        var notes: [String]
        /// Why there is no comparable group; nil when there is one.
        var noComparisonReason: String?
    }

    struct Group: Codable, Equatable, Sendable {
        var temperatureK: Double
        var currentRmsA: Double
        var frequencyHz: Double?
        /// The smallest and the largest of the points' largest |field|: different numbers mean different field ranges.
        var largestFieldMinT: Double?
        var largestFieldMaxT: Double?
        var points: [Point]
        /// Devices measured more than once here.
        var repeats: [Repeat]
        /// Every two devices of the group.
        var differences: [Difference]
    }

    struct Point: Codable, Equatable, Sendable {
        var device: String
        var deviceAngleDeg: Double?
        var valueOhm: Double
        /// The sweep's Dataset (the same ID as in `sweeps`) and its own grouping conditions.
        var datasetID: String
        var datasetRevision: Int
        var temperatureEvidence: ThreeOmegaStandardReader.TemperatureEvidence
        var temperatureK: Double
        var currentRmsA: Double
        var frequencyHz: Double?
        var fieldMinT: Double?
        var fieldMaxT: Double?
        var halfLoops: Int
        /// Of this comparison's harmonic.
        var phaseState: ThreeOmegaPhaseCheck.State
        var phaseRatio: Double?
        var phasePoints: Int?
        var phaseTotalPoints: Int?
        var phaseReason: String?
        var warnings: [String]
    }

    struct Repeat: Codable, Equatable, Sendable {
        var device: String
        var count: Int
        var lowestOhm: Double
        var highestOhm: Double
        var spreadOhm: Double
    }

    /// `to` minus `from`. With repeats the range over every pair of sweeps; nothing is averaged.
    struct Difference: Codable, Equatable, Sendable {
        var from: String
        var to: String
        var pairs: Int
        var lowestOhm: Double
        var highestOhm: Double
        /// `Methods.relativeDifference`; nil when both values are zero.
        var relativeLowest: Double?
        var relativeHighest: Double?
        var oppositeSignPairs: Int
    }

    static func compare(
        sampleUID: String, sweeps: [(Sweep, ThreeOmegaFieldSweepResult)], complete: Bool, declared: Set<Int>
    ) -> [Comparison] {
        // A single pooled control is meaningful only when all orders used the same Dataset rows.
        // Keep each paired control in sweeps even when it cannot be pooled.
        var rowsByDataset: [String: [Int]] = [:]
        var conflicts = Set<String>()
        for (sweep, _) in sweeps where sweep.controlPhase != nil {
            if let previous = rowsByDataset.updateValue(sweep.omittedRows, forKey: sweep.datasetID),
               previous != sweep.omittedRows { conflicts.insert(sweep.datasetID) }
        }
        let conflictNotes = conflicts.sorted().map {
            "\($0): different rows used across harmonics. See each sweep for its paired 1ω control."
        }
        var seen = Set<String>()
        let first = sweeps.filter { !conflicts.contains($0.0.datasetID) && seen.insert($0.0.datasetID).inserted }
        let orders = Set(sweeps.map(\.0.harmonic)).union(declared.filter { $0 >= 2 }).sorted()
        return ([1] + orders).flatMap { n -> [Comparison] in
            let omitted = n == 1 ? conflictNotes : []
            let chosen = n == 1 ? first : sweeps.filter { $0.0.harmonic == n }
            let sweepByRef = Dictionary(chosen.map { ($0.1.stableSourceRef, $0.0) }, uniquingKeysWith: { a, _ in a })
            let ingestion = ThreeOmegaIngestionResult(
                fieldSweeps: chosen.map(\.1), rtResult: nil, device: "", deviceMode: "single", devices: [], iRmsValues: [:], warnings: []
            )
            let plot: ThreeOmegaPlotComputation.Plot = n == 1 ? .rahe1omegaVsDevice : .rahe3omegaVsDevice
            return [ThreeOmegaV3Method.highField, .window].map { method in
                var methods = ThreeOmegaPlotComputation.Methods()
                methods.rahe1omegaVsDevice = method
                methods.rahe3omegaVsDevice = method
                let result = ThreeOmegaPlotComputation.sampleComparison(plot, ingestion: ingestion, methods: methods)
                func groups(_ list: [ThreeOmegaSampleComparison.Group]) -> [Group] {
                    list.map { group($0, repeats: result.repeatsByGroup[$0] ?? [], harmonic: n, sweepByRef: sweepByRef) }
                }
                let confirmed = result.comparableGroups.filter(\.isFrequencyConfirmed)
                let unconfirmed = result.comparableGroups.filter { !$0.isFrequencyConfirmed }
                let reason: String? = !confirmed.isEmpty ? nil
                    : !omitted.isEmpty ? "no comparable group after separating controls with different rows"
                    : chosen.isEmpty ? "no sweep of this harmonic was analysed"
                    : !unconfirmed.isEmpty ? "the excitation frequency is not recorded, so no sweeps are confirmed to share one"
                    : result.notComparableGroups.isEmpty ? "no sweep gave a value by this method"
                    : "no temperature, current and frequency was measured on two devices with a readable angle"
                return Comparison(
                    sampleUID: sampleUID, harmonic: n, extraction: method == .highField ? "HFE" : "WA", complete: complete && omitted.isEmpty,
                    comparableGroups: groups(confirmed), frequencyUnconfirmedGroups: groups(unconfirmed),
                    notComparableGroups: groups(result.notComparableGroups),
                    excludedFromAngleView: result.excludedFromAngleView.map { "\($0.device): \($0.reason)" },
                    missingFits: result.missingFitItems.map { item in
                        let place = [
                            "\(item.device) at \(item.temperatureK) K", ThreeOmegaSampleComparison.currentText(item.currentA),
                            ThreeOmegaSampleComparison.frequencyText(item.frequencyHz),
                        ].joined(separator: ", ")
                        return "\(place) [\(sweepByRef[item.sourceRef]?.datasetID ?? item.sourceRef)]: \(item.reason)"
                    },
                    notes: omitted + (chosen.isEmpty ? [] : ThreeOmegaPlotComputation.comparisonNotes(plot, ingestion: ingestion, methods: methods)),
                    noComparisonReason: reason
                )
            }
        }
    }

    private static func group(
        _ g: ThreeOmegaSampleComparison.Group, repeats: [ThreeOmegaSampleComparison.Repeat], harmonic n: Int, sweepByRef: [String: Sweep]
    ) -> Group {
        let points = g.points.compactMap { p in sweepByRef[p.sourceRef].map { point(p, of: $0, harmonic: n) } }
        let largest = points.compactMap { p in p.fieldMinT.flatMap { low in p.fieldMaxT.map { max(abs(low), abs($0)) } } }
        return Group(
            temperatureK: g.temperatureK, currentRmsA: g.currentA, frequencyHz: g.frequencyHz,
            largestFieldMinT: largest.min(), largestFieldMaxT: largest.max(), points: points,
            repeats: repeats.map {
                Repeat(device: $0.device, count: $0.count, lowestOhm: $0.lowest, highestOhm: $0.highest, spreadOhm: $0.absoluteSpread)
            },
            differences: g.deviceDifferences.map {
                Difference(from: $0.from, to: $0.to, pairs: $0.pairs, lowestOhm: $0.lowest, highestOhm: $0.highest,
                           relativeLowest: $0.relativeLowest, relativeHighest: $0.relativeHighest, oppositeSignPairs: $0.oppositeSignPairs)
            }
        )
    }

    private static func point(_ p: ThreeOmegaSampleComparison.Point, of sweep: Sweep, harmonic n: Int) -> Point {
        let phase = n == 1 ? sweep.controlPhase : sweep.phase
        return Point(
            device: p.device, deviceAngleDeg: p.angle, valueOhm: p.value, datasetID: sweep.datasetID, datasetRevision: sweep.datasetRevision,
            temperatureEvidence: sweep.temperatureEvidence,
            temperatureK: p.temperatureK, currentRmsA: p.currentA, frequencyHz: p.frequencyHz, fieldMinT: sweep.fieldMinT, fieldMaxT: sweep.fieldMaxT,
            halfLoops: sweep.halfLoops, phaseState: phase?.state ?? .notChecked, phaseRatio: phase?.ratio,
            phasePoints: phase?.points, phaseTotalPoints: phase?.totalPoints, phaseReason: phase?.reason,
            // The reader's phase warning is about the analysed harmonic, so it does not follow the 1ω control.
            warnings: sweep.warnings.filter { n != 1 || !$0.contains(ThreeOmegaStandardReader.phaseDiagnosticMark) }
        )
    }
}
