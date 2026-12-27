import Foundation
import SpinLabDomain

/// Computes authoritative `(T, I, f)` condition groups and objective angle spreads for a Sample's raw plots by reusing `ThreeOmegaSampleComparison.clusterByCondition`.
enum RawPlotConditionGrouping {

    private struct Entry: Sendable {
        var plotID: String
        var harmonic: Int
        var angleDeg: Double
        var temperatureK: Double
        var currentMA: Double
        var frequencyHz: Double?
        var deltaR: Double?
        var unit: String?
        var measuredAt: String
    }

    /// Expected carrying component for each harmonic (`1ω → X`, `2ω → Y`, `3ω → X`).
    private static func isSignalComponent(harmonic: Int, component: String?) -> Bool {
        guard let component else { return false }
        return SignalComponent.carrying(harmonic: harmonic).rawValue == component.lowercased()
    }

    private static func angleOf(_ device: String?) -> Double? {
        guard let device, device.hasSuffix("deg") else { return nil }
        return Double(device.dropLast(3)).flatMap { $0.isFinite ? $0 : nil }
    }

    private static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }

    static func build(
        sampleUID: String,
        records: [RawPlotRecord],
        settings: ThreeOmegaSampleComparison.Settings = .init()
    ) -> RawPlotSampleGroups {
        var fingerprints: [String: String] = [:]
        var usable: [Entry] = []
        var unplaced: [RawPlotSampleGroups.Unplaced] = []

        for record in records where record.sampleUID == sampleUID {
            fingerprints[record.sourceID] = record.fingerprint
            for plot in record.plots {
                guard let loop = plot.loop, let harmonic = plot.harmonic, [1, 2, 3].contains(harmonic),
                      isSignalComponent(harmonic: harmonic, component: plot.component) else {
                    continue
                }
                let plotID = "\(record.sourceID)/\(plot.id)"
                let angle = angleOf(record.device)
                let temperature = plot.temperatureK ?? record.temperatureK
                let current = plot.currentMA
                var reasons: [String] = []
                if angle == nil { reasons.append("no device angle") }
                if !(temperature?.isFinite == true) { reasons.append("temperature not known") }
                if !(current.map { $0.isFinite && $0 != 0 } == true) { reasons.append("current not known") }
                guard reasons.isEmpty, let angle, let temperature, let current else {
                    unplaced.append(.init(plotID: plotID, reasons: reasons))
                    continue
                }
                usable.append(Entry(
                    plotID: plotID,
                    harmonic: harmonic,
                    angleDeg: angle,
                    temperatureK: temperature,
                    currentMA: abs(current),
                    frequencyHz: plot.frequencyHz.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                    deltaR: loop.height.flatMap { $0.isFinite ? $0 : nil },
                    unit: loop.unit,
                    measuredAt: record.measuredAt ?? ""
                ))
            }
        }

        // 1. Assign deterministic excitationGroupID by clustering (I, f) alone (ignoring T).
        let excitationClusters = ThreeOmegaSampleComparison.clusterByCondition(usable, settings: settings) { entry in
            .init(temperatureK: 0, currentA: entry.currentMA * 1e-3, frequencyHz: entry.frequencyHz, tieBreaker: entry.plotID)
        }.sorted { lhs, rhs in
            let li = mean(lhs.map(\.currentMA)), ri = mean(rhs.map(\.currentMA))
            if li != ri { return li < ri }
            let lf = lhs.compactMap(\.frequencyHz).isEmpty ? Double.infinity : mean(lhs.compactMap(\.frequencyHz))
            let rf = rhs.compactMap(\.frequencyHz).isEmpty ? Double.infinity : mean(rhs.compactMap(\.frequencyHz))
            return lf < rf
        }
        var excitationIDByPlot: [String: String] = [:]
        for (idx, cluster) in excitationClusters.enumerated() {
            let exID = "ex_\(idx)"
            for entry in cluster { excitationIDByPlot[entry.plotID] = exID }
        }

        // 2. Cluster by full (T, I, f) via the single canonical Swift authority.
        let conditionClusters = ThreeOmegaSampleComparison.clusterByCondition(usable, settings: settings) { entry in
            .init(temperatureK: entry.temperatureK, currentA: entry.currentMA * 1e-3, frequencyHz: entry.frequencyHz, tieBreaker: entry.plotID)
        }.sorted { lhs, rhs in
            let lt = mean(lhs.map(\.temperatureK)), rt = mean(rhs.map(\.temperatureK))
            if lt != rt { return lt < rt }
            let li = mean(lhs.map(\.currentMA)), ri = mean(rhs.map(\.currentMA))
            if li != ri { return li < ri }
            let lf = lhs.compactMap(\.frequencyHz).isEmpty ? Double.infinity : mean(lhs.compactMap(\.frequencyHz))
            let rf = rhs.compactMap(\.frequencyHz).isEmpty ? Double.infinity : mean(rhs.compactMap(\.frequencyHz))
            return lf < rf
        }

        var groups: [RawPlotSampleGroups.Group] = []
        for (idx, cluster) in conditionClusters.enumerated() {
            let freqs = cluster.compactMap(\.frequencyHz)
            let meanFreq: Double? = freqs.isEmpty ? nil : mean(freqs)
            let firstPlotID = cluster.map(\.plotID).sorted().first ?? ""
            let exID = excitationIDByPlot[firstPlotID] ?? "ex_0"
            var harmonics: [String: RawPlotSampleGroups.HarmonicSummary] = [:]
            for h in [1, 2, 3] {
                let own = cluster.filter { $0.harmonic == h }
                guard !own.isEmpty else { continue }
                let byAngle = Dictionary(grouping: own, by: \.angleDeg)
                let newestPerAngle: [Entry] = byAngle.keys.sorted().compactMap { angle in
                    byAngle[angle]?.sorted { ($0.measuredAt, $0.plotID) > ($1.measuredAt, $1.plotID) }.first
                }
                let measured = newestPerAngle.filter { $0.deltaR != nil }
                let units = Set(measured.compactMap(\.unit))
                let comparable = units.count == 1 ? measured : []
                let values = comparable.compactMap(\.deltaR)
                let largest = values.map(abs).max() ?? 0
                let spread: Double? = (values.count > 1 && largest > 0)
                    ? ((values.max()! - values.min()!) / largest)
                    : nil
                harmonics[String(h)] = .init(
                    harmonic: h,
                    unit: comparable.first?.unit,
                    spread: spread
                )
            }
            groups.append(.init(
                groupID: "g_\(idx)",
                excitationGroupID: exID,
                temperatureK: mean(cluster.map(\.temperatureK)),
                currentMA: mean(cluster.map(\.currentMA)),
                frequencyHz: meanFreq,
                plotIDs: cluster.map(\.plotID).sorted(),
                harmonics: harmonics
            ))
        }

        return RawPlotSampleGroups(
            sampleUID: sampleUID,
            methodVersion: RawPlotFigures.methodVersion,
            sourceFingerprints: fingerprints,
            groups: groups,
            unplaced: unplaced.sorted { $0.plotID < $1.plotID }
        )
    }
}
