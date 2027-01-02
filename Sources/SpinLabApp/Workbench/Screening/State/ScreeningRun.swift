import CryptoKit
import Foundation
import SpinLabCore
import SpinLabScreening

/// The 3ω measurements of the Library as data for the screening engine, and the figures of its matches. Reached as
/// `--inbox-agent analyze screen`. Read-only for the Library; a run is saved in SpinLab's own data folder (`ScreeningStore`).
///
/// The values are those of `ThreeOmegaReadOnlyAnalysis` (R_AHE of 1ω, 2ω and 3ω by HFE and WA), and only sweeps of one
/// temperature, current and frequency stand together (`ThreeOmegaSampleComparison`). Another kind of measurement is a source of
/// its own beside this one: it makes `ScreeningEngine.Sample`s and asks the same engine.
enum ScreeningRun {
    /// How the reason of a Sample with an unreadable measurement starts.
    static let unreadPrefix = "could not be read: "

    static func run(
        question: String, sampleUIDs: [String], rootURL: URL, service: LibraryAssetService, counting: ((Int, Int) -> Void)? = nil
    ) throws -> ScreeningReport {
        // A question that cannot be read is refused before minutes of reading.
        try ScreeningEngine.check(question: question)
        let samples = try samples(sampleUIDs, rootURL: rootURL, service: service, counting: counting)
        let settings = ThreeOmegaSampleComparison.Settings()
        var report = try ScreeningEngine.report(
            question: question, samples: samples.all, askedSamples: sampleUIDs, datasets: samples.datasets,
            comparedWithin: String(format: "%g K, %g%% of the current, %g%% of the frequency", settings.temperatureToleranceK,
                                   settings.currentRelativeTolerance * 100, settings.frequencyRelativeTolerance * 100)
        )
        report.id = try id(of: report)
        return report
    }

    /// Made from everything but the id and the figures: the same question on the same data gives the same id.
    static func id(of report: ScreeningReport) throws -> String {
        "screen-" + SHA256.hash(data: try encode(report)).map { String(format: "%02x", $0) }.joined().prefix(12)
    }

    /// How SpinLab writes what a screening command prints and keeps. The layout is part of the id of a run.
    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    // MARK: The figures

    /// Draws the loops of every group that matches, by SpinLab's standard figure run (`analyze figures`), and names them in the report.
    static func draw(
        _ report: inout ScreeningReport, into folder: URL, rootURL: URL, service: LibraryAssetService, counting: ((Int, Int) -> Void)? = nil
    ) throws {
        let wanted = Set(report.matches.flatMap(\.groups).filter { $0.verdict == .yes }.flatMap(\.values).map(\.datasetID))
        guard !wanted.isEmpty else { return }
        let drawn = try ThreeOmegaStandardFigureRun.run(
            selection: .init(datasetIDs: wanted.sorted()), request: try ThreeOmegaStandardFigureRun.parseRequest(views: nil, with: nil, offset: nil),
            rootURL: rootURL, service: service, outputFolder: folder, counting: counting
        )
        for sample in report.matches.indices {
            for group in report.matches[sample].groups.indices where report.matches[sample].groups[group].verdict == .yes {
                let datasets = Set(report.matches[sample].groups[group].values.map(\.datasetID))
                report.matches[sample].groups[group].figures = drawn.figures
                    .filter { !$0.datasets.isEmpty && $0.datasets.allSatisfy { datasets.contains($0.id) } }
                    .sorted { ($0.harmonic, $0.id) < ($1.harmonic, $1.id) }.map { "\(folder.lastPathComponent)/\($0.image)" }
            }
        }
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
            return ScreeningLoop(harmonic: harmonic, device: sweep.device, angleDeg: sweep.deviceAngleDeg, waOhm: wa,
                                 quality: .init(hfe: quality.hfe, hfeError: quality.hfeError, noise: quality.noise, even: quality.even),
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
