import Foundation
import SpinLabCore
import SpinLabDomain

/// #528 phase 3: one explicit call that plots one inbox batch's 3ω Datasets with the 3ω preset the
/// researcher applied, and reports what came of each figure in a form the local Agent can summarise.
///
/// It reuses the automatic plots' figure and save (`ThreeOmegaAutoPlotWorkflow.figure` and `publish`), so
/// every Plot is the formal Plot the Workbench saves. For each Sample of the batch, only the Datasets of
/// the batch's Sources are read (older measurements of the same Sample join only when their Sources are
/// named). Each device gets a 1ω reference field sweep and one nω field sweep per harmonic the files
/// declare; each harmonic gets the orientation comparison when the preset compares R_AHE(nω), or one
/// R_AHE(1ω) comparison when it compares that. A figure that cannot be drawn says why and the rest goes on.
///
/// A Dataset that cannot be read is a read failure, never a missing measurement (#585): it is listed with its
/// reason, nothing drawn from it (its device's figures, the comparisons) is saved, the run is `partial`, and
/// running again once it can be read draws only what is still missing.
///
/// The preset is read, never changed, and is used whether or not automatic plotting is switched on.
/// A Plot's identity is what it shows and its Datasets at their revisions, so a second run adds nothing,
/// a Plot the researcher saved is never touched and a Plot they deleted is not drawn again. It writes
/// only Plots: no Sample Result, nothing published.
enum ThreeOmegaBatchPlotRun {
    static let schemaName = "spinlab.inbox-agent.plot/v1"

    struct Report: Codable, Equatable, Sendable {
        var schema: String = ThreeOmegaBatchPlotRun.schemaName
        /// "done" (every figure has a final result and none failed), "partial" (a figure failed or was
        /// cancelled, or a Dataset could not be read: run again), "needsPreset" (no usable 3ω preset: nothing
        /// was drawn) or "nothingToPlot" (the batch has no standardized 3ω Dataset, and none failed to read).
        var state: String
        var detail: String?
        var preset: PresetUsed?
        var counts = Counts()
        var samples: [SampleReport] = []
    }

    /// The applied preset's settings this run used, so a summary can show them.
    struct PresetUsed: Codable, Equatable, Sendable {
        var presetVersionID: String
        /// Whether automatic plotting is switched on; this run uses the preset either way.
        var automaticPlotting: Bool
        var devicePlot: String
        var harmonic: Int
        var comparisonQuantity: String
        var comparisonMethod: String
        var minGapFraction: Double
    }

    struct Counts: Codable, Equatable, Sendable {
        var figures = 0
        var published = 0
        var alreadyPublished = 0
        var skipped = 0
        var failed = 0
        var cancelled = 0
        /// Datasets (or Samples) that could not be read; none of them counts as a missing measurement.
        var readFailures = 0
    }

    struct SampleReport: Codable, Equatable, Sendable {
        var sampleUID: String
        /// The batch's Sources this Sample's figures read from.
        var sourceIDs: [String]
        var datasetIDs: [String]
        /// Harmonics whose transverse signal (2ω Y, else X) is in at least one of these Datasets, ascending.
        var harmonics: [Int]
        var devices: [String]
        var figures: [FigureReport]
        var comparisons: [ComparisonReport]
        /// What the 3ω reader reported while reading these Datasets (a missing harmonic, an unreadable column).
        var warnings: [String]
        /// Datasets that could not be read, so their harmonics are unknown; nothing drawn from them was saved.
        var readFailures: [ReadFailure] = []
    }

    /// One Dataset that could not be read (or, with no Dataset, the Sample's list of measurements).
    struct ReadFailure: Codable, Equatable, Sendable {
        var datasetID: String?
        var device: String?
        var reason: String
    }

    struct FigureReport: Codable, Equatable, Sendable {
        /// "device1omega", "deviceNomega", "comparison1omega" or "comparisonNomega".
        var kind: String
        var device: String?
        var harmonic: Int
        /// The analysis the figure is drawn with (the Workbench's method id).
        var method: String
        /// "published", "alreadyPublished" (drawn before, or deleted by the researcher: not drawn again),
        /// "skipped" (nothing wrong; `detail` says why), "failed" or "cancelled".
        var state: String
        var plotID: String?
        var detail: String?
        /// The Datasets the figure is drawn from (empty when it was not drawn).
        var datasetIDs: [String]
    }

    /// What the orientation comparison found for one harmonic, whether or not a figure could be drawn.
    struct ComparisonReport: Codable, Equatable, Sendable {
        var harmonic: Int
        var quantity: String
        var extraction: String
        var comparableGroups: Int
        var notComparableGroups: Int
        var missingFits: Int
        var notes: [String]
    }

    /// Plots `batch` (Sample UID → the batch's Source IDs of that Sample) in the Library at `rootURL`.
    /// The caller holds the Library's write lease.
    @MainActor
    static func run(batch: [String: Set<String>], rootURL: URL, service: LibraryAssetService) async -> Report {
        let applied: ThreeOmegaAutoPlotPreset
        switch service.autoPlotPresets.readAutoPlotPresetFile(ThreeOmegaAutoPlotPreset.self, rootURL: rootURL) {
        case let .loaded(preset):
            applied = preset
        case .absent:
            return Report(
                state: "needsPreset",
                detail: "No 3ω plot settings were applied in this Library. Apply them once under Automatic plots in the 3ω Workbench; nothing was drawn."
            )
        case let .unreadable(reason):
            return Report(state: "needsPreset", detail: "The 3ω plot settings cannot be used: \(reason). Apply them again in the 3ω Workbench; nothing was drawn.")
        }
        var report = Report(state: "done", preset: PresetUsed(
            presetVersionID: applied.presetVersionID, automaticPlotting: applied.enabled, devicePlot: applied.devicePlot.rawValue,
            harmonic: applied.harmonic, comparisonQuantity: applied.comparisonQuantity.rawValue,
            comparisonMethod: applied.comparisonMethod.rawValue, minGapFraction: applied.minGapFraction
        ))
        for sampleUID in batch.keys.sorted() {
            let sourceIDs = batch[sampleUID] ?? []
            let sample = await plotSample(sampleUID: sampleUID, sourceIDs: sourceIDs, preset: applied, rootURL: rootURL, service: service)
            for figure in sample.figures { report.counts.add(figure.state) }
            report.counts.readFailures += sample.readFailures.count
            report.samples.append(sample)
        }
        if report.counts.readFailures > 0 {
            report.state = "partial"
            report.detail = "\(report.counts.readFailures) measurement(s) could not be read, so nothing drawn from them was saved; "
                + "once they can be read, running the same command again draws only what is missing."
        } else if report.counts.figures == 0 {
            report.state = "nothingToPlot"
            report.detail = "No standardized 3ω Dataset of this batch was found in the Library."
        } else if report.counts.failed + report.counts.cancelled > 0 {
            report.state = "partial"
            report.detail = "Some figures could not be saved; running the same command again retries only those."
        }
        return report
    }

    /// What the catalog says about one Sample's Datasets in the batch.
    private struct Scan: Sendable {
        var datasetIDs: [String] = []
        var harmonics: [Int] = []
        var devices: [String] = []
        var unreadable: [ReadFailure] = []
    }

    @MainActor
    private static func plotSample(
        sampleUID: String, sourceIDs: Set<String>, preset: ThreeOmegaAutoPlotPreset, rootURL: URL, service: LibraryAssetService
    ) async -> SampleReport {
        var sample = SampleReport(
            sampleUID: sampleUID, sourceIDs: sourceIDs.sorted(), datasetIDs: [], harmonics: [], devices: [],
            figures: [], comparisons: [], warnings: []
        )
        let scan: Scan
        do {
            scan = try await Task.detached(priority: .utility) {
                try Self.scan(sampleUID: sampleUID, sourceIDs: sourceIDs, rootURL: rootURL, service: service)
            }.value
        } catch {
            let reason = "The Sample's measurements could not be listed: \(error.localizedDescription)"
            sample.readFailures.append(ReadFailure(datasetID: nil, device: nil, reason: reason))
            sample.warnings.append(reason)
            return sample
        }
        sample.datasetIDs = scan.datasetIDs
        sample.harmonics = scan.harmonics
        sample.devices = scan.devices
        sample.readFailures = scan.unreadable
        sample.warnings += scan.unreadable.map { "Dataset \($0.datasetID ?? "") could not be read: \($0.reason)" }
        guard !scan.datasetIDs.isEmpty else {
            sample.warnings.append("None of this batch's files of this Sample has a standardized 3ω Dataset.")
            return sample
        }
        let orders = scan.harmonics.filter { $0 >= 2 }
        guard let lowest = orders.first else {
            if scan.unreadable.isEmpty {
                sample.warnings.append("These Datasets declare no 2ω or 3ω voltage, so they cannot be analysed as 3ω measurements.")
            }
            return sample
        }
        // A figure that would read an unreadable Dataset is not drawn: drawn from the rest it would be saved as complete.
        let blockedDevices = Set(scan.unreadable.compactMap(\.device).filter { !$0.isEmpty })
        func blocked(_ kind: String, device: String?, harmonic: Int, tab: ThreeOmegaWorkbenchTab) -> FigureReport {
            let ids = scan.unreadable.filter { device == nil || $0.device == device }.compactMap(\.datasetID)
            return FigureReport(
                kind: kind, device: device, harmonic: harmonic, method: ThreeOmegaFormalFigure.methodID(tab), state: "failed",
                detail: "Not drawn: \(ids.count) of its Datasets could not be read (\(ids.joined(separator: ", "))). Run again once they can be read.",
                datasetIDs: []
            )
        }

        for device in scan.devices where blockedDevices.contains(device) {
            sample.figures.append(blocked("device1omega", device: device, harmonic: 1, tab: .fieldSweep1omega))
            for n in orders { sample.figures.append(blocked("deviceNomega", device: device, harmonic: n, tab: .fieldSweep3omega)) }
        }
        for device in scan.devices where !blockedDevices.contains(device) {
            var reference = preset
            reference.devicePlot = .fieldSweep1omega
            reference.harmonic = lowest
            if scan.harmonics.contains(1) {
                sample.figures.append(await figure(.device(sampleUID: sampleUID, device: device), kind: "device1omega", harmonic: 1,
                                                   tab: .fieldSweep1omega, preset: reference, sourceIDs: sourceIDs, rootURL: rootURL, service: service))
            } else {
                sample.figures.append(FigureReport(
                    kind: "device1omega", device: device, harmonic: 1, method: ThreeOmegaFormalFigure.methodID(.fieldSweep1omega),
                    state: "skipped", detail: "These Datasets declare no 1ω voltage, so there is no 1ω reference.", datasetIDs: []
                ))
            }
            for n in orders {
                var nOmega = preset
                nOmega.devicePlot = .fieldSweepNomega
                nOmega.harmonic = n
                sample.figures.append(await figure(.device(sampleUID: sampleUID, device: device), kind: "deviceNomega", harmonic: n,
                                                   tab: .fieldSweep3omega, preset: nOmega, sourceIDs: sourceIDs, rootURL: rootURL, service: service))
            }
        }

        let comparesFirstHarmonic = preset.comparisonQuantity == .rahe1omega
        for n in comparesFirstHarmonic ? [lowest] : orders {
            var comparison = preset
            comparison.harmonic = n
            let tab: ThreeOmegaWorkbenchTab = comparesFirstHarmonic ? .rahe1omegaVsDevice : .rahe3omegaVsDevice
            let kind = comparesFirstHarmonic ? "comparison1omega" : "comparisonNomega"
            guard scan.unreadable.isEmpty else {
                sample.figures.append(blocked(kind, device: nil, harmonic: comparesFirstHarmonic ? 1 : n, tab: tab))
                continue
            }
            let loaded = try? await Task.detached(priority: .utility) {
                try ThreeOmegaAutoPlotWorkflow.load(subject: .sample(sampleUID: sampleUID), harmonic: n, rootURL: rootURL, service: service, sourceIDs: sourceIDs)
            }.value
            if let loaded {
                for warning in loaded.ingestion.warnings where !sample.warnings.contains(warning) { sample.warnings.append(warning) }
                sample.comparisons.append(comparisonReport(loaded.ingestion, harmonic: comparesFirstHarmonic ? 1 : n, preset: comparison))
            }
            sample.figures.append(await figure(.sample(sampleUID: sampleUID), kind: kind,
                                               harmonic: comparesFirstHarmonic ? 1 : n, tab: tab, preset: comparison,
                                               sourceIDs: sourceIDs, rootURL: rootURL, service: service))
        }
        return sample
    }

    private static func scan(sampleUID: String, sourceIDs: Set<String>, rootURL: URL, service: LibraryAssetService) throws -> Scan {
        var harmonics = Set<Int>()
        var devices = Set<String>()
        var scan = Scan()
        for (entry, registration) in try ThreeOmegaAutoPlotWorkflow.entries(sampleUID: sampleUID, rootURL: rootURL, service: service, sourceIDs: sourceIDs) {
            let device = ThreeOmegaAutoPlotWorkflow.deviceKey(SearchWorkflowMeasurementsUseCase.standardHit(
                entry: entry, registration: registration, displayName: registration.defaultDisplayName
            ))
            devices.insert(device)
            scan.datasetIDs.append(entry.datasetID)
            do {
                let resolved = try service.resolveMeasurementInput(datasetID: entry.datasetID, expectedSampleUID: sampleUID, rootURL: rootURL)
                harmonics.formUnion(try ThreeOmegaStandardReader.availableHarmonics(resolved))
            } catch {
                scan.unreadable.append(ReadFailure(datasetID: entry.datasetID, device: device, reason: error.localizedDescription))
            }
        }
        scan.datasetIDs.sort()
        scan.harmonics = harmonics.sorted()
        scan.devices = devices.sorted()
        scan.unreadable.sort { ($0.datasetID ?? "") < ($1.datasetID ?? "") }
        return scan
    }

    @MainActor
    private static func figure(
        _ subject: ThreeOmegaAutoPlotWorkflow.Subject, kind: String, harmonic: Int, tab: ThreeOmegaWorkbenchTab,
        preset: ThreeOmegaAutoPlotPreset, sourceIDs: Set<String>, rootURL: URL, service: LibraryAssetService
    ) async -> FigureReport {
        var device: String?
        if case let .device(_, name) = subject { device = name }
        var report = FigureReport(
            kind: kind, device: device, harmonic: harmonic, method: ThreeOmegaFormalFigure.methodID(tab), state: "skipped", datasetIDs: []
        )
        let result: AutoPlotRunResult
        switch await ThreeOmegaAutoPlotWorkflow.figure(subject: subject, preset: preset, rootURL: rootURL, service: service, sourceIDs: sourceIDs) {
        case let .ended(ended):
            result = ended
        case let .made(content):
            report.datasetIDs = content.inputs.map(\.datasetID).sorted()
            result = await Task.detached(priority: .utility) {
                ThreeOmegaAutoPlotWorkflow.publish(content, subject: subject, preset: preset, context: nil, rootURL: rootURL, service: service)
            }.value
        }
        switch result {
        case let .published(plotID):
            report.state = "published"
            report.plotID = plotID
        case .alreadyPublished:
            report.state = "alreadyPublished"
            report.detail = "Drawn by an earlier run for these Datasets (or deleted since), so it was not drawn again."
        case let .skipped(reason):
            report.state = "skipped"
            report.detail = reason
        case let .failed(reason, _):
            report.state = "failed"
            report.detail = reason
        case let .cancelled(reason):
            report.state = "cancelled"
            report.detail = reason
        }
        return report
    }

    /// The comparison the figure is drawn from, with the same methods and view.
    private static func comparisonReport(_ ingestion: ThreeOmegaIngestionResult, harmonic: Int, preset: ThreeOmegaAutoPlotPreset) -> ComparisonReport {
        var methods = ThreeOmegaPlotComputation.Methods()
        methods.rahe1omegaVsDevice = preset.comparisonMethod
        methods.rahe3omegaVsDevice = preset.comparisonMethod
        methods.comparisonView = .byTemperature
        let plot: ThreeOmegaPlotComputation.Plot = preset.comparisonQuantity == .rahe1omega ? .rahe1omegaVsDevice : .rahe3omegaVsDevice
        let result = ThreeOmegaPlotComputation.sampleComparison(plot, ingestion: ingestion, methods: methods)
        return ComparisonReport(
            harmonic: harmonic, quantity: preset.comparisonQuantity.rawValue, extraction: preset.comparisonMethod.rawValue,
            comparableGroups: result.comparableGroups.count, notComparableGroups: result.notComparableGroups.count,
            missingFits: result.missingFitItems.count,
            notes: ThreeOmegaPlotComputation.comparisonNotes(plot, ingestion: ingestion, methods: methods)
        )
    }
}

private extension ThreeOmegaBatchPlotRun.Counts {
    mutating func add(_ state: String) {
        figures += 1
        switch state {
        case "published": published += 1
        case "alreadyPublished": alreadyPublished += 1
        case "failed": failed += 1
        case "cancelled": cancelled += 1
        default: skipped += 1
        }
    }
}
