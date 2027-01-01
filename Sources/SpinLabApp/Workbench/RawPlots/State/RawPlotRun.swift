import Foundation
import SpinLabCore
import SpinLabDomain

/// Draws the raw-value plots of stored measurements and keeps them in the Library (`--inbox-agent raw-plots draw`).
/// A Dataset is read as every analysis reads it; a Source without one is read from its stored bytes without review marks (#936).
/// Incomplete scans are skipped. What is already drawn from the same inputs by the same rules is left alone.
enum RawPlotRun {
    /// Map pictures come out at print size; these are for looking through many of them.
    private static let mapSide = 640

    struct Selection: Sendable {
        /// nil = no limit.
        var sampleUIDs: Set<String>?
        var sourceIDs: Set<String>?

        func includes(sampleUID: String, sourceID: String) -> Bool {
            sampleUIDs?.contains(sampleUID) != false && sourceIDs?.contains(sourceID) != false
        }
    }

    struct Report: Codable, Equatable, Sendable {
        struct Item: Codable, Equatable, Sendable {
            var sourceID: String
            var sampleUID: String
            var fileName: String
            var reasons: [String]
        }

        var schema = "spinlab.raw-plots-run/v1"
        /// `done`, `partial` (something could not be read), `nothingSelected`, `readOnly` or `refused`.
        var state: String
        var detail: String?
        var sources = 0
        var drawn = 0
        var unchanged = 0
        var removed = 0
        var plots = 0
        var plotsToReview = 0
        /// Sources that have no plot, and why.
        var withoutPlot: [Item] = []
        /// Selected measurements that are left out by rule, and why (`incomplete_scan`).
        var excluded: [Item] = []
        /// Selected Sample or Source IDs that name no stored measurement.
        var notFound: [String] = []
        /// Sources with a stored file or a reading that failed this time; their earlier plots stay.
        var failed: [Item] = []
    }

    /// Everything of one Source that belongs to one Sample.
    struct Job: Sendable {
        var sourceID: String
        var sampleUID: String
        var sampleName: String
        var fileName: String
        var workflowID: String?
        var conditions: [String: ContextConditionValue]
        var channels: [EffectiveChannel]?
        var datasets: [MeasurementCatalogEntry] = []
        var standardization: StandardizationState?
        /// Stored labels of this measurement that could not be read: a plot without them would look complete.
        var unreadable: [String] = []
        var measuredAt: String?
        var measuredAtOrigin = ContextOrigin.unknown

        var facts: [String: String] { conditions.filter { $0.value.origin.isConfirmed }.mapValues(\.value) }
        var channelIDs: [String]? { channels?.map(\.id) }

        /// Only 3ω, AHE, or unconfirmed table/source-only jobs may invoke 3ω loop extraction;
        /// AFM/RSM/RT/MR/IV/rotation caches must not invalidate when `ThreeOmegaAlgorithm.version` bumps.
        var usesThreeOmegaAlgorithm: Bool {
            if !datasets.isEmpty && datasets.allSatisfy({ $0.datasetFormat != MeasurementTableCodec.format }) {
                return false
            }
            if let workflowID,
               ["RT", "MR", "IV", "RSM", "AFM", "rotation"].contains(where: { WorkflowKey.isSame(workflowID, $0) }) {
                return false
            }
            return true
        }

        /// Everything that decides what the plots show; the stored Source and a Dataset revision never change.
        func fingerprint(threeOmegaAlgorithmVersion: Int = ThreeOmegaAlgorithm.version) -> String {
            var lines = ["v\(RawPlotFigures.methodVersion)", sourceID, sampleUID, sampleName, workflowID ?? "-", "\(measuredAt ?? "-"):\(measuredAtOrigin.rawValue)"]
            if RawPlotFigures.Context.usesTemperaturePriority(workflowID) {
                lines.append("fixed-temperature:1")
            }
            if usesThreeOmegaAlgorithm {
                lines.append("3w-alg:\(threeOmegaAlgorithmVersion)")
            }
            lines += facts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value):\(conditions[$0.key]?.origin.rawValue ?? "")" }
            lines.append(channels?.map { "\($0.id):\($0.role ?? ""):\($0.device ?? "")" }.sorted().joined(separator: ",") ?? "-")
            lines += datasets.map { "\($0.datasetID)@\($0.revision):\(($0.effectiveChannelIDs ?? ["-"]).joined(separator: ","))" }.sorted()
            if case let .notStandardized(code, _)? = standardization { lines.append(code) }
            return AssetHashing.sha256Hex(Data(lines.joined(separator: "\n").utf8))
        }

        var fingerprint: String { fingerprint() }
    }

    private struct Drawn {
        var plots: [RawPlotRecord.Plot] = []
        var images: [String: Data] = [:]
        var curves: [RawPlotCurves.Curve] = []
        var notDrawn: [String] = []
        var failedDatasets: [String] = []
    }

    static func run(selection: Selection, rootURL: URL, service: LibraryAssetService, lease: LibraryWriteLease) throws -> Report {
        let (jobs, excluded, notFound) = try jobs(selection, rootURL: rootURL, service: service)
        let store = RawPlotStore(rootURL: rootURL, lease: lease)
        let check = StoredFileCheck(service: service)
        var report = Report(state: "nothingSelected", excluded: excluded, notFound: notFound)
        guard !jobs.isEmpty else { return report }
        report.sources = jobs.count
        let results = ParallelResults<(record: RawPlotRecord?, isNew: Bool, failures: [String])>(count: jobs.count)
        DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
            autoreleasepool {
                let job = jobs[index]
                do {
                    guard job.unreadable.isEmpty else { throw AppError.state(job.unreadable.joined(separator: " ")) }
                    // Checked in every run, so that damage is said even while the plots drawn before it are still right.
                    let source = job.datasets.isEmpty ? nil : try check.damage(assetID: job.sourceID, rootURL: rootURL)
                        .map { "The stored original file is damaged or missing: \($0). The plots come from its Dataset." }
                    if let old = current(job, in: store) {
                        let inputs = job.datasets.isEmpty ? [job.sourceID] : job.datasets.map(\.datasetID)
                        let damaged = try inputs.compactMap { id in
                            try check.damage(assetID: id, rootURL: rootURL).map { "\(id): \($0). The plots drawn before stay." }
                        }
                        results.set((old, false, damaged + [source].compactMap { $0 }), at: index)
                        return
                    }
                    let drawn = try draw(job, rootURL: rootURL, service: service)
                    let record = record(job, drawn)
                    try store.save(record, images: drawn.images, curves: drawn.curves)
                    results.set((record, true, drawn.failedDatasets + [source].compactMap { $0 }), at: index)
                } catch {
                    results.set((nil, false, [error.localizedDescription]), at: index)
                }
            }
        }
        for (job, result) in zip(jobs, results.values()) {
            func item(_ reasons: [String]) -> Report.Item {
                .init(sourceID: job.sourceID, sampleUID: job.sampleUID, fileName: job.fileName, reasons: reasons)
            }
            guard let record = result?.record else {
                report.failed.append(item(result?.failures.isEmpty == false ? result!.failures : ["没有结果"]))
                continue
            }
            if result?.isNew == true { report.drawn += 1 } else { report.unchanged += 1 }
            report.plots += record.plots.count
            report.plotsToReview += record.plots.filter { !$0.review.isEmpty }.count
            if record.plots.isEmpty { report.withoutPlot.append(item(record.notDrawn)) }
            if let failures = result?.failures, !failures.isEmpty {
                report.failed.append(item(failures))
            }
        }
        var scan: RawPlotStore.IndexScan
        do {
            scan = try store.scanIndex()
        } catch {
            report.state = "partial"
            report.detail = "Cannot list the raw plot index. No groups were refreshed. \(error.localizedDescription)"
            return report
        }
        let jobsBySample = Dictionary(grouping: jobs, by: \.sampleUID)
        var samples = Set(jobsBySample.keys)
        if selection.sampleUIDs == nil, selection.sourceIDs == nil {
            samples.formUnion(scan.failures.keys)
            report.removed = try store.removeRecords(notIn: Set(jobs.map { [$0.sampleUID, $0.sourceID] }), from: &scan)
            _ = try store.removeGroups(notIn: samples)
        }
        let recordsBySample = Dictionary(grouping: scan.records, by: \.sampleUID)
        var problems: [String] = []
        for uid in samples.sorted() {
            if let failures = scan.failures[uid] {
                problems.append("\(uid): \(failures.sorted().joined(separator: " "))")
                continue
            }
            let records = recordsBySample[uid] ?? []
            let missing = Set((jobsBySample[uid] ?? []).map(\.sourceID)).subtracting(records.map(\.sourceID))
            guard missing.isEmpty else {
                problems.append("\(uid): missing index for \(missing.sorted().joined(separator: ", ")).")
                continue
            }
            try store.saveGroups(RawPlotConditionGrouping.build(sampleUID: uid, records: records))
        }
        if !problems.isEmpty {
            report.detail = "Incomplete raw plot index. Groups were not refreshed for " + problems.joined(separator: " ")
        }
        report.state = report.failed.isEmpty && report.notFound.isEmpty && problems.isEmpty ? "done" : "partial"
        return report
    }

    /// The stored plots when they still show the measurement. A record that cannot be read or had partial Dataset failures is drawn again.
    private static func current(_ job: Job, in store: RawPlotStore) -> RawPlotRecord? {
        guard let old = try? store.record(sampleUID: job.sampleUID, sourceID: job.sourceID),
              old.fingerprint == job.fingerprint,
              (old.failedDatasets ?? []).isEmpty,
              (try? store.hasAllFiles(old)) == true else { return nil }
        return old
    }

    // MARK: What to draw

    private static func jobs(
        _ selection: Selection, rootURL: URL, service: LibraryAssetService
    ) throws -> (jobs: [Job], excluded: [Report.Item], notFound: [String]) {
        let catalog = try service.listMeasurementCatalog(rootURL: rootURL)
        for issue in catalog.decodeIssues {
            fputs("[SpinLab] RawPlotRun: \(issue)\n", stderr)
        }
        var jobs: [[String]: Job] = [:]
        var excluded: [Report.Item] = []
        for entry in catalog.datasets where selection.includes(sampleUID: entry.sampleUID, sourceID: entry.sourceID) {
            let key = [entry.sampleUID, entry.sourceID]
            var job = jobs[key] ?? Job(
                sourceID: entry.sourceID, sampleUID: entry.sampleUID, sampleName: entry.sampleDisplayName, fileName: entry.originalFileName,
                workflowID: entry.workflowOrigin.isConfirmed ? entry.workflowID : nil, conditions: entry.conditions, channels: entry.effectiveChannels,
                measuredAt: entry.measuredAt, measuredAtOrigin: entry.measuredAtOrigin
            )
            job.datasets.append(entry)
            jobs[key] = job
        }
        for entry in catalog.sourceOnly where selection.includes(sampleUID: entry.sampleUID, sourceID: entry.sourceID) {
            if case let .notStandardized(code: "incomplete_scan", detail) = entry.standardization {
                excluded.append(.init(
                    sourceID: entry.sourceID, sampleUID: entry.sampleUID, fileName: entry.originalFileName, reasons: ["incomplete_scan: \(detail)"]
                ))
                continue
            }
            jobs[[entry.sampleUID, entry.sourceID]] = Job(
                sourceID: entry.sourceID, sampleUID: entry.sampleUID, sampleName: entry.sampleDisplayName, fileName: entry.originalFileName,
                workflowID: entry.workflowID, conditions: entry.conditions, channels: entry.effectiveChannels, standardization: entry.standardization,
                measuredAt: entry.measuredAt, measuredAtOrigin: entry.measuredAtOrigin
            )
        }
        for key in jobs.keys {
            let ids = [jobs[key]!.sourceID] + jobs[key]!.datasets.map(\.datasetID)
            jobs[key]!.unreadable = catalog.decodeIssues.filter { issue in ids.contains { issue.contains("'\($0)'") } }
        }
        let found = Set(jobs.values.flatMap { [$0.sampleUID, $0.sourceID] } + excluded.flatMap { [$0.sampleUID, $0.sourceID] })
        let asked = (selection.sampleUIDs ?? []).union(selection.sourceIDs ?? [])
        return (
            jobs.values.sorted { ($0.sampleUID, $0.sourceID) < ($1.sampleUID, $1.sourceID) },
            excluded.sorted { ($0.sampleUID, $0.sourceID) < ($1.sampleUID, $1.sourceID) }, asked.subtracting(found).sorted()
        )
    }

    private static func record(_ job: Job, _ drawn: Drawn) -> RawPlotRecord {
        RawPlotRecord(
            sourceID: job.sourceID, sampleUID: job.sampleUID, sampleName: job.sampleName, fileName: job.fileName, workflowID: job.workflowID,
            method: RawPlotFigures.method(workflowID: job.workflowID, harmonics: drawn.plots.map(\.harmonic)),
            device: device(job.facts), temperatureK: TypedConditionAccessor.temperatureK(conditions: job.facts),
            measuredAt: job.measuredAt, measuredAtOrigin: job.measuredAt == nil ? nil : RawPlotLabelOrigin.of(job.measuredAtOrigin),
            inputs: job.datasets.map { .init(datasetID: $0.datasetID, revision: $0.revision) },
            fingerprint: job.fingerprint, plots: drawn.plots, notDrawn: drawn.notDrawn,
            failedDatasets: drawn.failedDatasets.isEmpty ? nil : drawn.failedDatasets
        )
    }

    private static func device(_ facts: [String: String]) -> String? {
        TypedConditionAccessor.deviceName(conditions: facts).map { SampleDeviceKey(conditionText: $0)?.canonical ?? $0 }
    }

    // MARK: Drawing

    private static func draw(_ job: Job, rootURL: URL, service: LibraryAssetService) throws -> Drawn {
        var drawn = Drawn()
        if job.datasets.isEmpty {
            do {
                let measurement = try StoredSourceTableReader(service: service).load(sourceID: job.sourceID, rootURL: rootURL)
                try add(
                    .legacyUnmapped(measurement), number: 1, datasetID: nil, channels: job.channelIDs, context: context(job, facts: job.facts),
                    labels: RawPlotLabelOrigin.labels(job.conditions, fileName: job.fileName), to: &drawn
                )
            } catch let error where isAboutTheFile(error) {
                drawn.notDrawn.append(error.localizedDescription)
            }
            return drawn
        }
        var datasetErrors: [(String, Error)] = []
        let isolateDatasets = job.datasets.count > 1
        for (index, entry) in job.datasets.enumerated() {
            do {
                let facts = entry.conditions.filter { $0.value.origin.isConfirmed }.mapValues(\.value)
                let context = context(job, facts: facts)
                if entry.datasetFormat != MeasurementTableCodec.format {
                    try addAFM(entry, number: index + 1, context: context, rootURL: rootURL, service: service, to: &drawn)
                    continue
                }
                let resolved = try service.resolveMeasurementInput(
                    datasetID: entry.datasetID, expectedSampleUID: entry.sampleUID, expectedRevision: entry.revision, rootURL: rootURL
                )
                if case let .legacyUnmapped(measurement) = resolved.table, measurement.format == .rsmText {
                    try addRSM(measurement, entry, number: index + 1, context: context, to: &drawn)
                    continue
                }
                do {
                    try add(
                        resolved.table, number: index + 1, datasetID: entry.datasetID, channels: entry.effectiveChannelIDs, context: context,
                        labels: RawPlotLabelOrigin.labels(entry.conditions, fileName: job.fileName), to: &drawn
                    )
                } catch let error as RawPlotTable.ReadError {
                    drawn.notDrawn.append(error.localizedDescription)
                }
            } catch {
                guard isolateDatasets else { throw error }
                datasetErrors.append(("Dataset \(entry.datasetID): \(error.localizedDescription)", error))
            }
        }
        if drawn.plots.isEmpty, let first = datasetErrors.first {
            throw first.1
        }
        let messages = datasetErrors.map(\.0)
        drawn.notDrawn += messages
        drawn.failedDatasets = messages
        return drawn
    }

    /// The file itself cannot be drawn, now or later; anything else is a problem of this run.
    private static func isAboutTheFile(_ error: Error) -> Bool {
        error is RawPlotTable.ReadError || error is StandardizationRejected || error is ZurichLVMLoader.LoadError
    }

    private static func context(_ job: Job, facts: [String: String]) -> RawPlotFigures.Context {
        .init(
            sampleName: job.sampleName, workflowID: job.workflowID, device: device(facts),
            temperatureK: TypedConditionAccessor.temperatureK(conditions: facts)
        )
    }

    private static func add(
        _ table: DecodedMeasurementTable, number: Int, datasetID: String?, channels: [String]?, context: RawPlotFigures.Context,
        labels: [String: String], to drawn: inout Drawn
    ) throws {
        let table = try RawPlotTable(table, channels: channels)
        var context = context
        context.temperatureOrigin = labels["temperature"]
        let built = RawPlotFigures.build(table, context: context)
        drawn.notDrawn += built.notDrawn
        for figure in built.figures {
            let image = try WorkbenchRenderPipeline.render(.init(
                payload: figure.payload, baseOptions: .init(pixelScale: 1), chartStyleOverrides: ["titleFontSize": "19", "pointRadius": "2.5"]
            )).imageData
            var origins = labels
            let temperatureK: Double?
            if RawPlotFigures.Context.usesTemperaturePriority(context.workflowID) {
                let fixed = context.fixedTemperature(axis: figure.x, measured: figure.held[.temperature])
                temperatureK = fixed.kelvin
                origins["temperature"] = fixed.origin
            } else {
                temperatureK = figure.x == .temperature ? nil : figure.held[.temperature] ?? context.temperatureK
                if figure.x == .temperature { origins["temperature"] = nil } else if figure.held[.temperature] != nil { origins["temperature"] = "file" }
            }
            if figure.held[.current] != nil { origins["current"] = "file" }
            if figure.held[.frequency] != nil { origins["frequency"] = "file" }
            origins["harmonic"] = figure.harmonicOrigin
            append(.init(
                id: "", image: "", datasetID: datasetID, signal: figure.signal, harmonic: figure.harmonic, component: figure.component?.rawValue,
                xQuantity: figure.x.rawValue, segment: figure.segment, segments: figure.segments,
                temperatureK: temperatureK,
                fieldT: figure.held[.field], angleDeg: figure.held[.angle], currentMA: figure.held[.current],
                frequencyHz: figure.held[.frequency],
                points: figure.points, loop: figure.loop, mrR0: figure.mrR0, ivFit: figure.ivFit, origins: origins, review: [], bytes: 0, sha256: ""
            ), number: number, image: try RawPlotPicture.compact(image), to: &drawn)
            if let id = drawn.plots.last?.id { drawn.curves.append(.init(id: id, x: figure.xValues, y: figure.yValues, mr: figure.mrPercent)) }
        }
    }

    /// Every recorded channel as it was measured: no levelling, no flattening, no zero shift.
    private static func addAFM(
        _ entry: MeasurementCatalogEntry, number: Int, context: RawPlotFigures.Context, rootURL: URL, service: LibraryAssetService, to drawn: inout Drawn
    ) throws {
        let dataset = try service.loadDataset(datasetID: entry.datasetID, codec: AFMDatasetCodec(), rootURL: rootURL).dataset
        for channel in dataset.channels {
            var display = AFMAutoPlotPreset.defaultDisplayState
            display.showTitle = true
            display.titleOverride = "\(context.sampleName)  \(channel.displayLabel)"
            let image = try AFMPlotComputation.run(
                dataset: dataset, configuration: AFMProcessingConfiguration(activeChannelID: channel.id), display: .init(displayState: display)
            ).imageData
            append(imagePlot(entry, signal: channel.displayLabel, x: "position", points: channel.values.count * (channel.values.first?.count ?? 0)), number: number, image: try RawPlotPicture.compact(image, maximumSide: mapSide), to: &drawn)
        }
    }

    private static func addRSM(
        _ measurement: LoadedMeasurement, _ entry: MeasurementCatalogEntry, number: Int, context: RawPlotFigures.Context, to drawn: inout Drawn
    ) throws {
        var display = HeatmapTabRenderState()
        display.showTitle = true
        let candidate = try RSMPlotComputation.run(
            measurement: measurement, title: context.sampleName, requestedView: .hl, adaptView: true, display: .init(displayState: display)
        )
        append(imagePlot(entry, signal: "Intensity", x: "reciprocal", points: measurement.rowCount), number: number, image: try RawPlotPicture.compact(candidate.imageData, maximumSide: mapSide), to: &drawn)
    }

    private static func imagePlot(_ entry: MeasurementCatalogEntry, signal: String, x: String, points: Int) -> RawPlotRecord.Plot {
        .init(
            id: "", image: "", datasetID: entry.datasetID, signal: signal, xQuantity: x, segment: 1, segments: 1, points: points,
            review: [], bytes: 0, sha256: ""
        )
    }

    private static func append(_ plot: RawPlotRecord.Plot, number: Int, image: Data, to drawn: inout Drawn) {
        var plot = plot
        let slug = String(plot.signal.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let baseID = "\(number)-\(plot.segment)-\(slug)"
        var candidate = baseID
        var suffix = 2
        while drawn.images["\(candidate).png"] != nil {
            candidate = "\(baseID)-\(suffix)"
            suffix += 1
        }
        plot.id = candidate
        plot.image = candidate + ".png"
        plot.bytes = image.count
        plot.sha256 = AssetHashing.sha256Hex(image)
        drawn.images[plot.image] = image
        drawn.plots.append(plot)
    }
}

/// Results of a parallel loop, each written once at its own place.
private final class ParallelResults<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value?]

    init(count: Int) { stored = Array(repeating: nil, count: count) }

    func set(_ value: Value, at index: Int) { lock.withLock { stored[index] = value } }
    func values() -> [Value?] { lock.withLock { stored } }
}
