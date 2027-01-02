import CryptoKit
import Foundation
import SpinLabCore

/// Which Samples meet a question, answered from the stored measurements by `ScreeningEngine` and kept as a run with an id.
/// Reached as `--inbox-agent analyze screen`. Read-only for the Library; a run is saved in SpinLab's own data folder.
///
/// The values are those of `ThreeOmegaReadOnlyAnalysis` (R_AHE of 1ω, 2ω and 3ω by HFE and WA), and only sweeps of one
/// temperature, current and frequency stand together (`ThreeOmegaSampleComparison`). A second source, such as a rotation
/// measurement, adds its groups in `samples`.
enum ScreeningRun {
    static let schemaName = "spinlab.screening/v1"
    /// How the reason of a Sample with an unreadable measurement starts.
    static let unreadPrefix = "could not be read: "

    struct Report: Codable, Equatable, Sendable {
        var schema = ScreeningRun.schemaName
        /// Made from everything below but the figures: the same question on the same data gives the same id.
        var id = ""
        var question: String
        /// Every condition with the settings it used.
        var conditions: [String]
        /// The Samples asked about; empty for all with a 3ω measurement.
        var askedSamples: [String]
        var comparedWithin: String
        /// "done", "partial" (a measurement could not be read) or "nothingToScreen".
        var state: String
        var counts: [String: Int]
        /// The data: every Dataset used, with its revision.
        var datasets: [String: Int]
        var matches: [ScreeningSampleResult]
        var cannotJudge: [ScreeningSampleResult]
        var nonMatches: [ScreeningSampleResult]
        var notes: [String]
    }

    static func run(
        question text: String, sampleUIDs: [String], rootURL: URL, service: LibraryAssetService, counting: ((Int, Int) -> Void)? = nil
    ) throws -> Report {
        let question = try ScreeningQuestion.parse(text)
        let samples = try samples(sampleUIDs, rootURL: rootURL, service: service, counting: counting)
        let results = samples.all.map { ScreeningEngine.judge($0, question: question) }
        func with(_ verdict: ScreeningVerdict) -> [ScreeningSampleResult] { ScreeningEngine.ordered(results.filter { $0.verdict == verdict }) }
        let settings = ThreeOmegaSampleComparison.Settings()
        var report = Report(
            question: text, conditions: question.conditions, askedSamples: sampleUIDs.sorted(),
            comparedWithin: String(format: "%g K, %g%% of the current, %g%% of the frequency", settings.temperatureToleranceK,
                                   settings.currentRelativeTolerance * 100, settings.frequencyRelativeTolerance * 100),
            state: samples.datasets.isEmpty ? "nothingToScreen" : samples.all.contains { !$0.unread.isEmpty } ? "partial" : "done",
            counts: [:], datasets: samples.datasets, matches: with(.yes), cannotJudge: with(.cannotJudge), nonMatches: with(.no),
            notes: ["A difference between angles that were measured once each can also be a difference between devices."]
        )
        report.counts = ["samples": results.count, "matches": report.matches.count, "cannotJudge": report.cannotJudge.count, "nonMatches": report.nonMatches.count]
        report.id = try fingerprint(report)
        return report
    }

    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func fingerprint(_ report: Report) throws -> String {
        let digest = SHA256.hash(data: try encode(report)).map { String(format: "%02x", $0) }.joined()
        return "screen-" + digest.prefix(12)
    }

    // MARK: The values

    private static func samples(
        _ asked: [String], rootURL: URL, service: LibraryAssetService, counting: ((Int, Int) -> Void)?
    ) throws -> (all: [ScreeningEngine.Sample], datasets: [String: Int]) {
        let listing = try ThreeOmegaReadOnlyAnalysis.list(rootURL: rootURL, service: service)
        var named: [String: (name: String, batch: String, substrate: String)] = [:]
        for source in listing.sourcesWithoutDataset { named[source.sampleUID] = (source.sample, source.batchID, "") }
        for dataset in listing.datasets { named[dataset.sampleUID] = (dataset.sample, dataset.batchID, dataset.substrate) }
        let uids = asked.isEmpty ? named.keys.sorted() : Array(Set(asked)).sorted()
        let report = try ThreeOmegaReadOnlyAnalysis.run(selection: .init(sampleUIDs: uids), rootURL: rootURL, service: service, counting: counting)
        let sweeps = Dictionary(grouping: report.sweeps, by: \.sampleUID)
        let inputs = Dictionary(grouping: report.inputs, by: { $0.sampleUID ?? "" })
        let all = uids.map { uid in
            ScreeningEngine.Sample(
                uid: uid, name: named[uid]?.name ?? uid, batchID: named[uid]?.batch ?? "", substrate: named[uid]?.substrate ?? "",
                groups: groups(sweeps[uid] ?? []),
                unread: (inputs[uid] ?? []).filter { $0.status == "failed" || ($0.status == "analyzed" && !$0.reasons.isEmpty) }.map {
                    "\(unreadPrefix)\($0.fileName ?? $0.datasetID ?? $0.sourceID ?? "a measurement") (\($0.reasons.joined(separator: " | ")))"
                }.sorted()
            )
        }
        return (all, Dictionary(report.sweeps.map { ($0.datasetID, $0.datasetRevision) }, uniquingKeysWith: { first, _ in first }))
    }

    private static func groups(_ sweeps: [ThreeOmegaReadOnlyAnalysis.Sweep]) -> [ScreeningGroup] {
        ThreeOmegaSampleComparison.clusterByCondition(sweeps, settings: .init()) {
            .init(temperatureK: $0.temperatureK, currentA: abs($0.currentRmsA), frequencyHz: $0.frequencyHz, tieBreaker: "\($0.datasetID)|\($0.harmonic)")
        }.map { cluster in
            func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(1, values.count)) }
            let frequencies = cluster.compactMap(\.frequencyHz)
            return ScreeningGroup(
                temperatureK: mean(cluster.map(\.temperatureK)), currentRmsA: mean(cluster.map { abs($0.currentRmsA) }),
                frequencyHz: frequencies.isEmpty ? nil : mean(frequencies), values: values(cluster), loops: loops(cluster)
            )
        }.sorted { ($0.temperatureK, $0.currentRmsA, $0.frequencyHz ?? -1) < ($1.temperatureK, $1.currentRmsA, $1.frequencyHz ?? -1) }
    }

    /// The loops behind `values` that have a WA value, by the same choice of the 1ω sweep.
    private static func loops(_ cluster: [ThreeOmegaReadOnlyAnalysis.Sweep]) -> [ScreeningLoop] {
        func loop(_ sweep: ThreeOmegaReadOnlyAnalysis.Sweep, harmonic: Int, wa: Double?, quality: ThreeOmegaLoopExtraction.Quality?) -> ScreeningLoop? {
            guard let wa, let quality else { return nil }
            return ScreeningLoop(harmonic: harmonic, device: sweep.device, angleDeg: sweep.deviceAngleDeg, waOhm: wa, quality: quality,
                                 datasetID: sweep.datasetID, datasetRevision: sweep.datasetRevision)
        }
        return Dictionary(grouping: cluster, by: \.datasetID).sorted { $0.key < $1.key }.flatMap { _, sweeps -> [ScreeningLoop] in
            let ordered = sweeps.sorted { $0.harmonic < $1.harmonic }
            let control = Set(ordered.map(\.omittedRows)).count == 1 ? ordered.first : nil
            return [control.flatMap { loop($0, harmonic: 1, wa: $0.rahe1omegaWAOhm, quality: $0.controlQuality) }].compactMap { $0 }
                + ordered.compactMap { loop($0, harmonic: $0.harmonic, wa: $0.raheWAOhm, quality: $0.quality) }
        }
    }

    /// The 1ω value comes from the same sweep as the higher harmonics, once for each Dataset. Where the harmonics of one Dataset
    /// used different rows there is no single 1ω value, as in `analyze run`.
    private static func values(_ cluster: [ThreeOmegaReadOnlyAnalysis.Sweep]) -> [ScreeningValue] {
        var out: [ScreeningValue] = []
        for (_, sweeps) in Dictionary(grouping: cluster, by: \.datasetID).sorted(by: { $0.key < $1.key }) {
            let ordered = sweeps.sorted { $0.harmonic < $1.harmonic }
            func add(_ sweep: ThreeOmegaReadOnlyAnalysis.Sweep, harmonic: Int, method: String, value: Double?, absent: String? = nil) {
                let reason = value != nil ? nil : absent ?? sweep.absences.first { $0.quantity == "\(harmonic)ω \(method)" }?.reason ?? "no value"
                out.append(ScreeningValue(quantity: "R_AHE", harmonic: harmonic, method: method, device: sweep.device, angleDeg: sweep.deviceAngleDeg,
                                          value: value, absent: reason, unit: "ohm", datasetID: sweep.datasetID, datasetRevision: sweep.datasetRevision))
            }
            if let first = ordered.first, first.controlPhase != nil || first.rahe1omegaHFEOhm != nil || first.rahe1omegaWAOhm != nil {
                let oneSelection = Set(ordered.map(\.omittedRows)).count == 1
                let why = oneSelection ? nil : "the harmonics of this Dataset used different rows, so there is no single 1ω value"
                add(first, harmonic: 1, method: "HFE", value: oneSelection ? first.rahe1omegaHFEOhm : nil, absent: why)
                add(first, harmonic: 1, method: "WA", value: oneSelection ? first.rahe1omegaWAOhm : nil, absent: why)
            }
            for sweep in ordered {
                add(sweep, harmonic: sweep.harmonic, method: "HFE", value: sweep.raheHFEOhm)
                add(sweep, harmonic: sweep.harmonic, method: "WA", value: sweep.raheWAOhm)
            }
        }
        return out
    }
}
