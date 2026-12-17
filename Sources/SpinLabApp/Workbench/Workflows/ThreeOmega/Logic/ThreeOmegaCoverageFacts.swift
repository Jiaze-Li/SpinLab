import Foundation

// MARK: - 3ω coverage facts (page-independent)
//
// What the Library already holds for each 3ω Sample, and which comparable measurements would extend it.
// Everything here is read from the Datasets as they are: nothing is stored, ranked, scored or guessed, and a
// missing RT, angle or temperature is a plain fact, never an error. A hint states its basis and is an option,
// not a conclusion. There is no fixed measurement protocol: candidate temperatures come only from the
// Sample's own data and from comparable Samples of the same Batch.
//
// Boundary (see the PR): only values that are recorded for each Dataset can be used (device, temperature,
// excitation current and frequency, measured time, RT presence, geometry). A hint that depends on a fitted
// number (for example "the repeat differs by X%" or an amplitude comparison) needs the fit results and is
// left out.

/// One 3ω or RT Dataset reduced to the recorded facts the coverage reads.
struct ThreeOmegaCoverageMeasurement: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case fieldSweep, rt }

    let datasetID: String
    let sampleKey: String
    let sampleName: String
    let batchID: String
    let kind: Kind
    /// Device names of the Dataset (one condition value, or one per confirmed channel); empty = none recorded.
    let devices: [String]
    let temperatureK: Double?
    /// Excitation current in mA (rms) and frequency in Hz when the Dataset's table was read; nil = not read or not recorded.
    let excitationCurrentRmsMA: Double?
    let excitationFrequencyHz: Double?
    let measuredAt: Date?
    /// The owner Sample's device table, for "what α/β still needs".
    let geometry: SampleDeviceGeometry?
}

struct ThreeOmegaCoverageFacts: Equatable, Sendable, Identifiable {
    struct Temperature: Equatable, Sendable {
        let kelvin: Double
        /// Datasets at this temperature on this device.
        let count: Int
    }

    struct DeviceRow: Equatable, Sendable {
        let label: String
        let temperatures: [Temperature]
    }

    struct SharedTemperature: Equatable, Sendable {
        let kelvin: Double
        let devices: [String]
    }

    /// One recorded excitation value and the devices that carry it.
    struct ConditionGroup: Equatable, Sendable {
        let value: Double
        let devices: [String]
    }

    struct Excitation: Equatable, Sendable {
        let currentGroups: [ConditionGroup]
        let frequencyGroups: [ConditionGroup]
        /// A device can have both a known value and a repeat with that field unknown.
        let unknownCurrentDevices: [String]
        let unknownFrequencyDevices: [String]
        /// Count each affected Dataset once, even across several devices or two unknown fields.
        let notRecordedCount: Int
    }

    struct Repeat: Equatable, Sendable {
        let device: String
        let kelvin: Double
        let count: Int
    }

    enum HintKind: Equatable, Sendable {
        /// Other devices of this Sample were measured at these temperatures; this device was not.
        case sameTemperatureAsOtherDevices
        /// The same device of other Samples of this Batch was measured at these temperatures; this Sample was not.
        case sameDeviceInBatch
    }

    struct Hint: Equatable, Sendable {
        let kind: HintKind
        let device: String
        let temperaturesK: [Double]
        /// Devices (or Sample names) that carry the temperatures; this is the basis shown with the hint.
        let basis: [String]
    }

    struct Resistance: Equatable, Sendable {
        let datasetCount: Int
        /// Devices named by the RT Datasets; empty when none names one.
        let devices: [String]
    }

    struct Geometry: Equatable, Sendable {
        /// Measured devices whose dimensions are all known (own row or Sample default).
        let complete: [String]
        /// Measured devices without a full set (no row, or a dimension not entered).
        let incomplete: [String]
    }

    var id: String { sampleKey }
    let sampleKey: String
    let devices: [DeviceRow]
    let sharedTemperatures: [SharedTemperature]
    let excitation: Excitation
    let repeats: [Repeat]
    let lastMeasuredAt: Date?
    let resistance: Resistance
    let geometry: Geometry
    let hints: [Hint]
    /// 3ω Datasets with no device or no temperature recorded: counted, never placed or guessed.
    let unplacedCount: Int
    let fieldSweepCount: Int
}

enum ThreeOmegaCoverage {

    /// Facts for every Sample that has at least one 3ω field sweep, ordered by Sample name.
    static func facts(for measurements: [ThreeOmegaCoverageMeasurement]) -> [ThreeOmegaCoverageFacts] {
        let sweepsBySample = Dictionary(grouping: measurements.filter { $0.kind == .fieldSweep }, by: \.sampleKey)
        let rtBySample = Dictionary(grouping: measurements.filter { $0.kind == .rt }, by: \.sampleKey)
        let placedBySample = sweepsBySample.mapValues(placed)
        return sweepsBySample.keys.sorted { lhs, rhs in
            let l = sweepsBySample[lhs]?.first?.sampleName ?? lhs, r = sweepsBySample[rhs]?.first?.sampleName ?? rhs
            return l.localizedStandardCompare(r) == .orderedAscending
        }.compactMap { key in
            guard let sweeps = sweepsBySample[key], let first = sweeps.first else { return nil }
            let siblings = placedBySample.filter { $0.key != key && $0.value.batchID == placedBySample[key]?.batchID }
            return sampleFacts(
                sweeps: sweeps, first: first, placed: placedBySample[key] ?? Placed(batchID: first.batchID, rows: []),
                rt: rtBySample[key] ?? [], siblings: Array(siblings.values)
            )
        }
    }

    // MARK: Placing Datasets on (device, temperature)

    /// Same temperature when within max(0.5 K, 1 %) of the first member of the cluster.
    static func isSameTemperature(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) <= max(0.5, 0.01 * min(abs(a), abs(b)))
    }

    struct Placed {
        struct Row: Equatable {
            let device: String
            let angleDeg: Double?
            let kelvin: Double
            let measurement: ThreeOmegaCoverageMeasurement
        }
        let batchID: String
        let rows: [Row]
    }

    static func placed(_ sweeps: [ThreeOmegaCoverageMeasurement]) -> Placed {
        var rows: [Placed.Row] = []
        var temperatures: [Double] = []
        for sweep in sweeps {
            guard let kelvin = sweep.temperatureK, kelvin.isFinite, !sweep.devices.isEmpty else { continue }
            for raw in sweep.devices {
                let key = SampleDeviceKey(conditionText: raw)
                rows.append(.init(device: key?.canonical ?? raw, angleDeg: key?.angleDeg, kelvin: kelvin, measurement: sweep))
            }
            temperatures.append(kelvin)
        }
        // Cluster the temperatures of the Sample once so every device agrees on what "the same" means.
        let representative = clusterRepresentatives(temperatures)
        return Placed(
            batchID: sweeps.first?.batchID ?? "",
            rows: rows.map { Placed.Row(device: $0.device, angleDeg: $0.angleDeg, kelvin: representative($0.kelvin), measurement: $0.measurement) }
        )
    }

    /// Maps a temperature to the rounded mean of its cluster.
    private static func clusterRepresentatives(_ values: [Double]) -> (Double) -> Double {
        var clusters: [[Double]] = []
        for value in values.sorted() {
            if var last = clusters.last, isSameTemperature(last[0], value) {
                last.append(value)
                clusters[clusters.count - 1] = last
            } else {
                clusters.append([value])
            }
        }
        let reps: [(members: [Double], rep: Double)] = clusters.map { members in
            (members: members, rep: ((members.reduce(0, +) / Double(members.count)) * 10).rounded() / 10)
        }
        return { value in
            reps.first { $0.members.contains(value) }?.rep ?? value
        }
    }

    private static func deviceOrder(_ a: (String, Double?), _ b: (String, Double?)) -> Bool {
        switch (a.1, b.1) {
        case let (x?, y?): return x != y ? x < y : a.0 < b.0
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return a.0.localizedStandardCompare(b.0) == .orderedAscending
        }
    }

    // MARK: One Sample

    private static func sampleFacts(
        sweeps: [ThreeOmegaCoverageMeasurement], first: ThreeOmegaCoverageMeasurement, placed: Placed,
        rt: [ThreeOmegaCoverageMeasurement], siblings: [Placed]
    ) -> ThreeOmegaCoverageFacts {
        let byDevice = Dictionary(grouping: placed.rows, by: \.device)
        let deviceKeys = byDevice.keys.sorted { deviceOrder(($0, byDevice[$0]?.first?.angleDeg), ($1, byDevice[$1]?.first?.angleDeg)) }
        let deviceRows: [ThreeOmegaCoverageFacts.DeviceRow] = deviceKeys.map { device in
            let rows = byDevice[device] ?? []
            let temperatures = Dictionary(grouping: rows, by: \.kelvin).map { ThreeOmegaCoverageFacts.Temperature(kelvin: $0.key, count: $0.value.count) }
            return .init(label: device, temperatures: temperatures.sorted { $0.kelvin < $1.kelvin })
        }
        let devicesAt = Dictionary(grouping: placed.rows, by: \.kelvin).mapValues { rows in
            deviceKeys.filter { key in rows.contains { $0.device == key } }
        }
        let shared = devicesAt.filter { $0.value.count >= 2 }.map { ThreeOmegaCoverageFacts.SharedTemperature(kelvin: $0.key, devices: $0.value) }
            .sorted { $0.kelvin < $1.kelvin }
        let repeats = deviceRows.flatMap { row in
            row.temperatures.filter { $0.count >= 2 }.map { ThreeOmegaCoverageFacts.Repeat(device: row.label, kelvin: $0.kelvin, count: $0.count) }
        }
        return ThreeOmegaCoverageFacts(
            sampleKey: first.sampleKey,
            devices: deviceRows, sharedTemperatures: shared,
            excitation: excitation(placed: placed, deviceKeys: deviceKeys),
            repeats: repeats,
            lastMeasuredAt: sweeps.compactMap(\.measuredAt).max(),
            resistance: .init(datasetCount: rt.count, devices: Array(Set(rt.flatMap(\.devices).map { SampleDeviceKey(conditionText: $0)?.canonical ?? $0 })).sorted()),
            geometry: geometry(first.geometry, measuredDevices: deviceKeys),
            hints: hints(devices: deviceRows, devicesAt: devicesAt, siblings: siblings),
            unplacedCount: sweeps.filter { $0.temperatureK == nil || $0.devices.isEmpty }.count,
            fieldSweepCount: sweeps.count
        )
    }

    private static func excitation(placed: Placed, deviceKeys: [String]) -> ThreeOmegaCoverageFacts.Excitation {
        var unseen = Set<String>()
        func groups(_ value: (ThreeOmegaCoverageMeasurement) -> Double?) -> (known: [ThreeOmegaCoverageFacts.ConditionGroup], unknown: [String]) {
            var groups: [(value: Double, devices: Set<String>)] = []
            var unknown = Set<String>()
            for row in placed.rows {
                guard let v = value(row.measurement) else {
                    unknown.insert(row.device)
                    unseen.insert(row.measurement.datasetID)
                    continue
                }
                if let index = groups.firstIndex(where: { abs($0.value - v) <= 0.005 * max(abs($0.value), abs(v)) }) {
                    groups[index].devices.insert(row.device)
                } else {
                    groups.append((v, [row.device]))
                }
            }
            let known: [ThreeOmegaCoverageFacts.ConditionGroup] = groups.sorted { $0.value < $1.value }.map { group in
                .init(value: group.value, devices: deviceKeys.filter { group.devices.contains($0) })
            }
            return (known, deviceKeys.filter { unknown.contains($0) })
        }
        let current = groups(\.excitationCurrentRmsMA)
        let frequency = groups(\.excitationFrequencyHz)
        return .init(
            currentGroups: current.known, frequencyGroups: frequency.known,
            unknownCurrentDevices: current.unknown, unknownFrequencyDevices: frequency.unknown,
            notRecordedCount: unseen.count
        )
    }

    private static func geometry(_ table: SampleDeviceGeometry?, measuredDevices: [String]) -> ThreeOmegaCoverageFacts.Geometry {
        var complete: [String] = [], incomplete: [String] = []
        for device in measuredDevices {
            if let key = SampleDeviceKey(conditionText: device), table?.effectiveDimensions(for: key)?.isComplete == true {
                complete.append(device)
            } else {
                incomplete.append(device)
            }
        }
        return .init(complete: complete, incomplete: incomplete)
    }

    // MARK: Hints

    private static func hints(
        devices: [ThreeOmegaCoverageFacts.DeviceRow], devicesAt: [Double: [String]], siblings: [Placed]
    ) -> [ThreeOmegaCoverageFacts.Hint] {
        var hints: [ThreeOmegaCoverageFacts.Hint] = []
        for row in devices {
            let have = Set(row.temperatures.map(\.kelvin))
            // This Sample: temperatures of other devices that this device lacks, grouped by who carries them.
            var byBasis: [[String]: [Double]] = [:]
            for (kelvin, others) in devicesAt where !have.contains(kelvin) {
                byBasis[others, default: []].append(kelvin)
            }
            for (basis, kelvins) in byBasis.sorted(by: { ($0.value.min() ?? 0) < ($1.value.min() ?? 0) }) {
                hints.append(.init(kind: .sameTemperatureAsOtherDevices, device: row.label, temperaturesK: kelvins.sorted(), basis: basis))
            }
            // Batch: the same device of other Samples, temperatures this Sample lacks on it.
            var bySample: [(name: String, kelvins: [Double])] = []
            for sibling in siblings {
                let siblingRows = sibling.rows.filter { $0.device == row.label }
                let missing = Set(siblingRows.map(\.kelvin)).filter { kelvin in !have.contains { isSameTemperature($0, kelvin) } }
                if let name = siblingRows.first?.measurement.sampleName, !missing.isEmpty {
                    bySample.append((name, missing.sorted()))
                }
            }
            for entry in bySample.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                hints.append(.init(kind: .sameDeviceInBatch, device: row.label, temperaturesK: entry.kelvins, basis: [entry.name]))
            }
        }
        return hints
    }
}
