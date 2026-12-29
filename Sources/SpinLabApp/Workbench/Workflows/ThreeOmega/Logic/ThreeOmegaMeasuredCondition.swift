import Foundation

/// One measured condition (temperature, excitation current and frequency) of a Sample in the batch figures, grouped once for
/// all harmonics together. A figure records its condition (`ResearchConditionGroup`), so a reader puts the 1ω, 2ω and 3ω
/// figures of one condition in one row without grouping anything itself.
struct ThreeOmegaMeasuredCondition: Sendable {
    typealias Figures = ThreeOmegaStandardFigureSet
    typealias Comparison = ThreeOmegaSampleComparison

    /// Index of the temperature in `SampleFacts.clusters`.
    var cluster: Int
    /// Every loop of the condition, all harmonics.
    var sweeps: [Figures.Sweep]
    var group: ResearchConditionGroup

    /// The condition with the loops of one harmonic only.
    func only(harmonic: Int) -> Self { Self(cluster: cluster, sweeps: sweeps.filter { $0.harmonic == harmonic }, group: group) }

    /// The number (from 1) of each Dataset of a device measured more than once under this condition, in Dataset ID order.
    /// Counted over all harmonics together: one sweep has one number even when a harmonic of another is missing.
    var repeatNumbers: [String: Int] {
        Dictionary(grouping: sweeps, by: \.device).values.reduce(into: [:]) { numbers, own in
            let ids = Set(own.map(\.datasetID)).sorted()
            guard ids.count > 1 else { return }
            for (index, id) in ids.enumerated() { numbers[id] = index + 1 }
        }
    }

    /// A condition with the lowest temperature, current and frequency of its clusters. The comparison counts its tolerances
    /// from the lowest value, so grouping these again never joins two conditions of a Sample that it kept apart.
    private struct Found {
        var sample: String
        var condition: ThreeOmegaMeasuredCondition
        var temperatureK: Double
        var currentA: Double
        var frequencyHz: Double?
        var order: String
    }

    /// The conditions of each Sample by its uid. Only the column temperature looks at the other Samples: which loops belong
    /// together, and so what can be compared, never depends on what else was measured.
    static func all(of samples: [Figures.SampleFacts], settings: Comparison.Settings) -> [String: [ThreeOmegaMeasuredCondition]] {
        var found: [Found] = []
        for facts in samples {
            var own: [Found] = []
            for (index, reads) in facts.clusters.enumerated() {
                own += conditions(at: index, reads: reads, sample: facts.sample.uid, settings: settings)
            }
            setExcitation(of: &own, settings: settings)
            found += own
        }
        setColumns(of: &found, settings: settings)
        return Dictionary(grouping: found, by: \.sample).mapValues { $0.map(\.condition) }
    }

    /// The conditions at one temperature of one Sample.
    private static func conditions(at index: Int, reads: [Figures.DatasetRead], sample: String, settings: Comparison.Settings) -> [Found] {
        let temperatures = reads.compactMap(\.temperatureK)
        let sweeps = reads.filter { $0.device != nil }.flatMap { read in Figures.standardHarmonics.compactMap { read.outcome($0).sweep } }
        let currents = Comparison.clusterByCondition(sweeps, settings: settings) {
            .init(temperatureK: 0, currentA: $0.currentRmsA, frequencyHz: nil, tieBreaker: $0.datasetID)
        }
        return currents.flatMap { current in
            Comparison.clusterByCondition(current, settings: settings) {
                .init(temperatureK: 0, currentA: 0, frequencyHz: $0.frequencyHz, tieBreaker: $0.datasetID)
            }.map { sweeps in
                Found(
                    sample: sample,
                    condition: Self(cluster: index, sweeps: sweeps, group: .init(temperatureK: Figures.mean(temperatures), columnTemperatureK: 0, currentRmsA: 0, frequencyHz: nil)),
                    temperatureK: temperatures.min() ?? 0, currentA: current.map(\.currentRmsA).min() ?? 0,
                    frequencyHz: sweeps.compactMap(\.frequencyHz).min(), order: sample + (sweeps.first?.datasetID ?? "")
                )
            }
        }
    }

    /// The same excitation at every temperature of a Sample is one value, so a device keeps one line in a table.
    private static func setExcitation(of own: inout [Found], settings: Comparison.Settings) {
        let lines = Comparison.clusterByCondition(Array(own.enumerated()), settings: settings) {
            .init(temperatureK: 0, currentA: $0.element.currentA, frequencyHz: $0.element.frequencyHz, tieBreaker: $0.element.order)
        }
        for line in lines {
            let sweeps = line.flatMap(\.element.condition.sweeps)
            let known = sweeps.compactMap(\.frequencyHz)
            for (index, _) in line {
                own[index].condition.group.currentRmsA = Figures.mean(sweeps.map { abs($0.currentRmsA) })
                own[index].condition.group.frequencyHz = known.count == sweeps.count ? Figures.mean(known) : nil
            }
        }
    }

    /// Conditions of different Samples at the same temperature share a column in a table.
    private static func setColumns(of found: inout [Found], settings: Comparison.Settings) {
        let columns = Comparison.clusterByCondition(Array(found.enumerated()), settings: settings) {
            .init(temperatureK: $0.element.temperatureK, currentA: 0, frequencyHz: nil, tieBreaker: $0.element.order)
        }
        for column in columns {
            let temperature = Figures.mean(column.map(\.element.condition.group.temperatureK))
            for (index, _) in column { found[index].condition.group.columnTemperatureK = temperature }
        }
    }
}
