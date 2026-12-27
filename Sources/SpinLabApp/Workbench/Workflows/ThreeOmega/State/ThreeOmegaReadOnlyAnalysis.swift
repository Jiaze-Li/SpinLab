import Foundation
import SpinLabDomain

/// #646: read-only 3ω evidence from an explicit selection of stored Datasets, Sources or Samples, as JSON
/// for a local Agent. Every number comes from the Workbench's own computation
/// (`ThreeOmegaPlotComputation`); nothing is imported, drawn, saved or changed, and no plot setting is used.
///
/// Every selected item ends as one input row: `analyzed`, `excluded` (readable, but not something this
/// analysis applies to) or `failed` (it could not be read), so selected = analyzed + excluded + failed. A
/// read failure is never reported as a missing measurement (#585), and a comparison that would have used a
/// failed input says it is incomplete. High-field extrapolation and window average are both reported and
/// neither replaces the other.
enum ThreeOmegaReadOnlyAnalysis {
    static let listSchemaName = "spinlab.inbox-agent.analyze-list/v1"
    static let schemaName = "spinlab.inbox-agent.analyze/v1"

    /// What the researcher selected. Nothing is picked for them: an empty selection is refused by the caller.
    struct Selection: Equatable, Sendable {
        var datasetIDs: [String] = []
        var sourceIDs: [String] = []
        var sampleUIDs: [String] = []
        var isEmpty: Bool { datasetIDs.isEmpty && sourceIDs.isEmpty && sampleUIDs.isEmpty }
    }

    // MARK: - list

    struct Listing: Codable, Equatable, Sendable {
        var schema = ThreeOmegaReadOnlyAnalysis.listSchemaName
        var datasets: [ListedDataset]
        /// 3ω Sources without a standardized Dataset: stored, but not readable by this analysis.
        var sourcesWithoutDataset: [ListedSource]
        /// Measurement tables under another name or none, which this search by name leaves out. `analyze options` says
        /// what they can be analysed for.
        var otherDatasets: Int
    }

    struct ListedDataset: Codable, Equatable, Sendable {
        var datasetID: String
        var sourceID: String
        var sampleUID: String
        var sample: String
        var batchID: String
        var substrate: String
        var fileName: String
        var measuredAt: String?
        var conditions: [String: String]
    }

    struct ListedSource: Codable, Equatable, Sendable {
        var sourceID: String
        var sampleUID: String
        var sample: String
        var batchID: String
        var fileName: String
        var state: String
    }

    static func list(rootURL: URL, service: LibraryAssetService) throws -> Listing {
        let catalog = try service.listMeasurementCatalog(rootURL: rootURL)
        return Listing(
            datasets: catalog.datasets.filter { isThreeOmega($0) }.map { entry in
                ListedDataset(
                    datasetID: entry.datasetID, sourceID: entry.sourceID, sampleUID: entry.sampleUID,
                    sample: entry.sampleDisplayName, batchID: entry.batchID, substrate: entry.substrate,
                    fileName: entry.originalFileName, measuredAt: entry.measuredAt,
                    conditions: entry.conditions.filter { $0.value.origin.isConfirmed }.mapValues(\.value)
                )
            }.sorted { ($0.measuredAt ?? "", $0.datasetID) > ($1.measuredAt ?? "", $1.datasetID) },
            sourcesWithoutDataset: catalog.sourceOnly.filter { WorkflowKey.threeOmega.matches($0.workflowID) }.map {
                ListedSource(
                    sourceID: $0.sourceID, sampleUID: $0.sampleUID, sample: $0.sampleDisplayName, batchID: $0.batchID,
                    fileName: $0.originalFileName, state: describe($0.standardization)
                )
            }.sorted { $0.sourceID < $1.sourceID },
            otherDatasets: catalog.datasets.filter { $0.datasetFormat == MeasurementTableCodec.format && !isThreeOmega($0) }.count
        )
    }

    // MARK: - run

    struct Report: Codable, Equatable, Sendable {
        var schema = ThreeOmegaReadOnlyAnalysis.schemaName
        /// "done" (nothing failed), "partial" (at least one input could not be read) or "nothingAnalyzed"
        /// (nothing failed, and no selected input has something to analyse).
        var state: String
        var counts: Counts
        var inputs: [Input]
        var sweeps: [Sweep]
        var comparisons: [Comparison]
        var units = Units()
        var methods = Methods()
        var scaling = Restriction(
            state: "notComputed",
            reason: "α/β need an explicitly chosen RT Dataset and the device's dimensions; this command does not compute them."
        )
        var elapsedSeconds: Double = 0
    }

    struct Counts: Codable, Equatable, Sendable {
        var selected = 0
        var analyzed = 0
        var excluded = 0
        var failed = 0
    }

    struct Input: Codable, Equatable, Sendable {
        var datasetID: String?
        var sourceID: String?
        var sampleUID: String?
        var fileName: String?
        /// "analyzed", "excluded" or "failed".
        var status: String
        /// Why it is excluded or failed; for an analyzed input, the harmonics that could not be analysed.
        var reasons: [String] = []
        /// Orders whose transverse signal (2ω Y, else X) is recorded, as the Dataset's confirmed columns declare them.
        var declaredHarmonics: [Int] = []
        var analyzedHarmonics: [Int] = []
        var device: String?
        var deviceAngleDeg: Double?
        var channels: [Channel] = []
        var conditions: [String: String] = [:]
        var datasetRevision: Int?
    }

    /// Provenance of one column the analysis read or only checked.
    struct Channel: Codable, Equatable, Sendable {
        var column: String?
        var sourceColumnIndex: Int
        var harmonic: Int
        /// "X" or "Y". Y is analysed for 2ω and X for the others; the other one is a phase diagnostic, never fitted.
        var component: String
        var canonicalUnit: String
    }

    struct Sweep: Codable, Equatable, Sendable {
        var datasetID: String
        var sourceID: String
        var sampleUID: String
        var harmonic: Int
        var device: String
        var deviceAngleDeg: Double?
        var temperatureK: Double
        var currentRmsA: Double
        var frequencyHz: Double?
        var points: Int
        var fieldMinT: Double?
        var fieldMaxT: Double?
        /// The 1ω control of the same rows; nil when the Dataset records no 1ω (never estimated).
        var rahe1omegaHFEOhm: Double?
        var rahe1omegaWAOhm: Double?
        var hc1omegaT: Double?
        /// Voltage of the analysed harmonic (2ω Y, else X).
        var vAHEHFEVolt: Double?
        var vAHEWAVolt: Double?
        var raheHFEOhm: Double?
        var raheWAOhm: Double?
        var hcT: Double?
        /// Values that do not exist for this sweep; a failed HFE is never replaced by WA.
        var unavailable: [String]
        /// Doubts and diagnostics of the reader (loops, phase, left-out rows, HFE/WA apart).
        var warnings: [String]
    }

    struct Comparison: Codable, Equatable, Sendable {
        var sampleUID: String
        /// 1 is the 1ω control; 2 or more is that harmonic.
        var harmonic: Int
        var extraction: String
        /// False when an input of this Sample could not be read, so its points are missing here.
        var complete: Bool
        var comparableGroups: [Group]
        var notComparableGroups: [Group]
        var excludedFromAngleView: [String]
        var missingFits: [String]
        var notes: [String]
        /// Why there is no comparable group; nil when there is one.
        var noComparisonReason: String?
    }

    struct Group: Codable, Equatable, Sendable {
        var temperatureK: Double
        var currentRmsA: Double
        var frequencyHz: Double?
        var points: [Point]
    }

    struct Point: Codable, Equatable, Sendable {
        var device: String
        var deviceAngleDeg: Double?
        var temperatureK: Double
        var valueOhm: Double
        /// The sweep's Dataset (the same ID as in `sweeps`).
        var datasetID: String
    }

    struct Units: Codable, Equatable, Sendable {
        var temperature = "K"
        var current = "A rms"
        var frequency = "Hz"
        var field = "T"
        var voltage = "V (in-phase X, for 2ω quadrature Y; rms, centred and linear background removed)"
        var resistance = "ohm (nω: V_AHE / I_rms)"
    }

    struct Methods: Codable, Equatable, Sendable {
        var extractions = ["HFE (high-field extrapolation, primary)", "WA (window average, cross-check)"]
        var fallback = "none"
        var definition = "docs/architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md"
        var temperatureToleranceK = ThreeOmegaSampleComparison.Settings().temperatureToleranceK
        var currentRelativeTolerance = ThreeOmegaSampleComparison.Settings().currentRelativeTolerance
        var frequencyRelativeTolerance = ThreeOmegaSampleComparison.Settings().frequencyRelativeTolerance
    }

    struct Restriction: Codable, Equatable, Sendable {
        var state: String
        var reason: String
    }

    /// One thing to analyse: a catalog Dataset, or an input already settled without reading a table.
    struct Plan {
        var entries: [MeasurementCatalogEntry] = []
        var settled: [Input] = []
    }

    static func run(selection: Selection, rootURL: URL, service: LibraryAssetService) throws -> Report {
        let started = Date()
        let plan = try plan(selection: selection, rootURL: rootURL, service: service)
        var inputs = plan.settled
        var sweeps: [Sweep] = []
        var results: [String: [ThreeOmegaFieldSweepResult]] = [:]
        let resolver = ThreeOmegaWorkspaceStore.libraryResolver(rootPath: rootURL.path)
        for entry in plan.entries {
            let analyzed = analyze(entry, rootURL: rootURL, service: service, resolver: resolver)
            inputs.append(analyzed.input)
            for (sweep, result) in analyzed.sweeps {
                sweeps.append(sweep)
                results[sweep.sampleUID, default: []].append(result)
            }
        }
        var counts = Counts(selected: inputs.count)
        for input in inputs {
            switch input.status {
            case "analyzed": counts.analyzed += 1
            case "excluded": counts.excluded += 1
            default: counts.failed += 1
            }
        }
        // A failed input whose Sample is unknown could belong to any of them.
        let failed = inputs.filter { $0.status == "failed" || ($0.status == "analyzed" && !$0.reasons.isEmpty) }
        let sampleUIDs = Set(inputs.compactMap(\.sampleUID)).sorted()
        let comparisons = sampleUIDs.flatMap { uid in
            compare(
                sampleUID: uid, sweeps: results[uid] ?? [],
                complete: !failed.contains { $0.sampleUID == uid || $0.sampleUID == nil },
                declared: Set(inputs.filter { $0.sampleUID == uid }.flatMap(\.declaredHarmonics))
            )
        }
        var report = Report(
            state: counts.failed > 0 || !failed.isEmpty ? "partial" : counts.analyzed == 0 ? "nothingAnalyzed" : "done",
            counts: counts, inputs: inputs, sweeps: sweeps, comparisons: comparisons
        )
        report.elapsedSeconds = Date().timeIntervalSince(started)
        return report
    }

    // MARK: Selection

    static func plan(selection: Selection, rootURL: URL, service: LibraryAssetService) throws -> Plan {
        // A catalog that cannot be read throws: it is never an empty Library.
        let catalog = try service.listMeasurementCatalog(rootURL: rootURL)
        var plan = Plan()
        var chosen = Set<String>()
        func choose(_ entry: MeasurementCatalogEntry) {
            if chosen.insert(entry.datasetID).inserted { plan.entries.append(entry) }
        }
        var chosenSources = Set<String>()
        func settle(_ source: MeasurementCatalogSourceOnlyEntry) {
            guard chosenSources.insert(source.sourceID).inserted else { return }
            var input = Input(
                sourceID: source.sourceID, sampleUID: source.sampleUID, fileName: source.originalFileName, status: "excluded"
            )
            if case .notStandardized = source.standardization { input.status = "failed" }
            input.reasons = ["no standardized Dataset (\(describe(source.standardization))); its values were not read"]
            plan.settled.append(input)
        }

        for id in selection.datasetIDs {
            if let entry = catalog.datasets.first(where: { $0.datasetID == id }) {
                choose(entry)
            } else if chosen.insert(id).inserted {
                var reason = "not listed for an active Sample"
                do { _ = try service.resolveMeasurementInput(datasetID: id, rootURL: rootURL) } catch { reason = error.localizedDescription }
                plan.settled.append(Input(datasetID: id, status: "failed", reasons: [reason]))
            }
        }
        for id in selection.sourceIDs {
            let datasets = catalog.datasets.filter { $0.sourceID == id }
            if !datasets.isEmpty {
                datasets.forEach(choose)
            } else if let source = catalog.sourceOnly.first(where: { $0.sourceID == id }) {
                settle(source)
            } else if chosenSources.insert(id).inserted {
                plan.settled.append(Input(sourceID: id, status: "failed", reasons: ["no such Source is listed for an active Sample"]))
            }
        }
        for uid in selection.sampleUIDs {
            // Named 3ω or not named: always listed, with the reason when it cannot be analysed. Under another name: when
            // its columns are a lock-in field sweep; a resolution or column-inspection failure is reported as failed, never dropped.
            var datasets: [MeasurementCatalogEntry] = []
            var failedForSample = 0
            for entry in catalog.datasets where entry.sampleUID == uid {
                if entry.workflowID == nil || !entry.workflowOrigin.isConfirmed || isThreeOmega(entry) {
                    datasets.append(entry)
                } else {
                    switch fieldSweepCheck(entry, rootURL: rootURL, service: service) {
                    case .yes:
                        datasets.append(entry)
                    case .no:
                        continue
                    case let .failed(reason):
                        failedForSample += 1
                        if chosen.insert(entry.datasetID).inserted {
                            plan.settled.append(Input(
                                datasetID: entry.datasetID, sourceID: entry.sourceID, sampleUID: entry.sampleUID,
                                fileName: entry.originalFileName, status: "failed", reasons: [reason]
                            ))
                        }
                    }
                }
            }
            let sources = catalog.sourceOnly.filter { $0.sampleUID == uid && WorkflowKey.threeOmega.matches($0.workflowID) }
            datasets.forEach(choose)
            sources.forEach(settle)
            if datasets.isEmpty, sources.isEmpty, failedForSample == 0 {
                let known = catalog.datasets.contains { $0.sampleUID == uid } || catalog.sourceOnly.contains { $0.sampleUID == uid }
                plan.settled.append(Input(
                    sampleUID: uid, status: known ? "excluded" : "failed",
                    reasons: [known ? "this Sample has no 3ω field sweep listed"
                        : "nothing is listed for this Sample: it may be unknown, in the Trash or unreadable"]
                ))
            }
        }
        return plan
    }

    /// The archive name, for search only: what can be analysed is judged from the columns.
    static func isThreeOmega(_ entry: MeasurementCatalogEntry) -> Bool {
        WorkflowKey.threeOmega.matches(WorkbenchV2InputRegistry.registration(for: entry)?.workflowID)
    }

    private enum FieldSweepCheck { case yes, no, failed(String) }

    private static func fieldSweepCheck(_ entry: MeasurementCatalogEntry, rootURL: URL, service: LibraryAssetService) -> FieldSweepCheck {
        guard entry.datasetFormat == MeasurementTableCodec.format else { return .no }
        do {
            let resolved = try service.resolveMeasurementInput(datasetID: entry.datasetID, expectedSampleUID: entry.sampleUID, rootURL: rootURL)
            return try ThreeOmegaStandardReader.notAFieldSweep(resolved) == nil ? .yes : .no
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static let notATable = "not a measurement table"

    private static func describe(_ state: StandardizationState) -> String {
        switch state {
        case .pending: return "standardization pending"
        case .standardized: return "standardized, no ready Dataset"
        case let .notStandardized(code, detail): return "not standardized (\(StandardizationRefusalText.reason(code))): \(detail)"
        }
    }

    // MARK: One Dataset

    private static func analyze(
        _ entry: MeasurementCatalogEntry, rootURL: URL, service: LibraryAssetService,
        resolver: @escaping IngestThreeOmegaSelectionsUseCase.StandardResolver
    ) -> (input: Input, sweeps: [(Sweep, ThreeOmegaFieldSweepResult)]) {
        var input = Input(
            datasetID: entry.datasetID, sourceID: entry.sourceID, sampleUID: entry.sampleUID,
            fileName: entry.originalFileName, status: "excluded", datasetRevision: entry.revision
        )
        guard entry.datasetFormat == MeasurementTableCodec.format, let registration = WorkbenchV2InputRegistry.registration(forWorkflowID: WorkflowKey.threeOmega.rawValue) else {
            input.reasons = [notATable]
            return (input, [])
        }
        let noHarmonic: String
        do {
            let resolved = try service.resolveMeasurementInput(datasetID: entry.datasetID, expectedSampleUID: entry.sampleUID, rootURL: rootURL)
            input.conditions = resolved.conditions
            if resolved.isSampleTrashed {
                input.reasons = ["its Sample is in the Trash"]
                return (input, [])
            }
            if let reason = try ThreeOmegaStandardReader.notAFieldSweep(resolved) {
                input.reasons = [reason]
                return (input, [])
            }
            noHarmonic = ThreeOmegaStandardReader.noHarmonicReason(resolved)
            input.declaredHarmonics = try ThreeOmegaStandardReader.availableHarmonics(resolved)
            input.channels = try channels(resolved)
        } catch {
            input.status = "failed"
            input.reasons = [error.localizedDescription]
            return (input, [])
        }
        let orders = input.declaredHarmonics.filter { $0 >= 2 }
        guard !orders.isEmpty else {
            input.reasons = [noHarmonic]
            return (input, [])
        }
        let hit = SearchWorkflowMeasurementsUseCase.standardHit(
            entry: entry, registration: registration, displayName: registration.defaultDisplayName
        )
        var sweeps: [(Sweep, ThreeOmegaFieldSweepResult)] = []
        for n in orders {
            let ingestion = ThreeOmegaPlotComputation.ingest(hits: [hit], harmonic: n, resolveStandard: resolver)
            guard let result = ingestion.fieldSweeps.first, let read = result.standardInput else {
                // The run's "no RT chosen" note is about the Scaling Law, which this command does not compute.
                let why = ingestion.warnings.filter { !$0.hasPrefix("No RT file") && !$0.hasPrefix(IngestThreeOmegaSelectionsUseCase.nothingAnalysedPrefix) }
                input.reasons.append("\(n)ω: \(why.joined(separator: " | "))")
                continue
            }
            input.analyzedHarmonics.append(n)
            input.device = read.device
            input.deviceAngleDeg = ThreeOmegaDeviceAngleParser.parseDegrees(result.device)
            sweeps.append((sweep(result, read: read, warnings: ingestion.warnings.filter { !$0.hasPrefix("No RT file") }), result))
        }
        input.status = input.analyzedHarmonics.isEmpty ? "failed" : "analyzed"
        return (input, sweeps)
    }

    /// The transverse X and Y voltage columns, by their confirmed meaning.
    private static func channels(_ resolved: ResolvedMeasurement) throws -> [Channel] {
        var out: [Channel] = []
        for (component, name) in [(SignalComponent.x, "X"), (.y, "Y")] {
            let query = SemanticColumnQuery(quantity: .voltage, role: .transverse, component: component)
            for column in try resolved.matchingColumns(query) {
                guard case let .order(n) = column.semantics.harmonic else { continue }
                out.append(Channel(
                    column: column.rawLabel, sourceColumnIndex: column.sourceColumnIndex, harmonic: n, component: name,
                    canonicalUnit: column.canonicalUnit == .voltage(.volt) ? "V" : String(describing: column.canonicalUnit)
                ))
            }
        }
        return out.sorted { ($0.harmonic, $0.component, $0.sourceColumnIndex) < ($1.harmonic, $1.component, $1.sourceColumnIndex) }
    }

    private static func sweep(_ r: ThreeOmegaFieldSweepResult, read: ThreeOmegaStandardInput, warnings: [String]) -> Sweep {
        func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
        var sweep = Sweep(
            datasetID: read.datasetID, sourceID: read.sourceID, sampleUID: read.sampleUID, harmonic: read.harmonic,
            device: r.device, deviceAngleDeg: ThreeOmegaDeviceAngleParser.parseDegrees(r.device),
            temperatureK: r.temperatureK, currentRmsA: r.iRms, frequencyHz: r.frequencyHz, points: r.hField.count,
            fieldMinT: r.hField.min(), fieldMaxT: r.hField.max(),
            rahe1omegaHFEOhm: finite(r.rahe1omega), rahe1omegaWAOhm: finite(r.rahe1omegaWA), hc1omegaT: finite(r.hc1omega),
            vAHEHFEVolt: finite(r.v3omegaFit), vAHEWAVolt: finite(r.v3omegaWindow),
            raheHFEOhm: finite(r.rahe(harmonic: 3, method: .highField)), raheWAOhm: finite(r.rahe(harmonic: 3, method: .window)),
            hcT: finite(r.hc3omega), unavailable: [], warnings: warnings
        )
        let n = read.harmonic
        sweep.unavailable = [
            ("1ω HFE", sweep.rahe1omegaHFEOhm), ("1ω WA", sweep.rahe1omegaWAOhm), ("1ω Hc", sweep.hc1omegaT),
            ("\(n)ω HFE", sweep.raheHFEOhm), ("\(n)ω WA", sweep.raheWAOhm), ("\(n)ω Hc", sweep.hcT),
        ].filter { $0.1 == nil }.map(\.0)
        return sweep
    }

    // MARK: Comparison across devices of one Sample

    private static func compare(
        sampleUID: String, sweeps: [ThreeOmegaFieldSweepResult], complete: Bool, declared: Set<Int>
    ) -> [Comparison] {
        // The 1ω control takes each Dataset once, whichever harmonics it was also analysed for.
        var seen = Set<String>()
        let first = sweeps.filter { seen.insert($0.standardInput?.datasetID ?? $0.stableSourceRef).inserted }
        let orders = Set(sweeps.compactMap { $0.standardInput?.harmonic }).union(declared.filter { $0 >= 2 }).sorted()
        return ([1] + orders).flatMap { n -> [Comparison] in
            let group = n == 1 ? first : sweeps.filter { $0.standardInput?.harmonic == n }
            let datasetBySource = Dictionary(
                group.map { ($0.stableSourceRef, $0.standardInput?.datasetID ?? "") }, uniquingKeysWith: { a, _ in a }
            )
            let ingestion = ThreeOmegaIngestionResult(
                fieldSweeps: group, rtResult: nil, device: "", deviceMode: "single", devices: [], iRmsValues: [:], warnings: []
            )
            let plot: ThreeOmegaPlotComputation.Plot = n == 1 ? .rahe1omegaVsDevice : .rahe3omegaVsDevice
            return [ThreeOmegaV3Method.highField, .window].map { method in
                var methods = ThreeOmegaPlotComputation.Methods()
                methods.rahe1omegaVsDevice = method
                methods.rahe3omegaVsDevice = method
                let result = ThreeOmegaPlotComputation.sampleComparison(plot, ingestion: ingestion, methods: methods)
                func groups(_ list: [ThreeOmegaSampleComparison.Group]) -> [Group] {
                    list.map { g in
                        Group(temperatureK: g.temperatureK, currentRmsA: g.currentA, frequencyHz: g.frequencyHz, points: g.points.map {
                            Point(device: $0.device, deviceAngleDeg: $0.angle, temperatureK: $0.temperatureK, valueOhm: $0.value,
                                  datasetID: datasetBySource[$0.sourceRef] ?? "")
                        })
                    }
                }
                let reason: String? = !result.comparableGroups.isEmpty ? nil
                    : group.isEmpty ? "no sweep of this harmonic was analysed"
                    : result.notComparableGroups.isEmpty ? "no sweep gave a value by this method"
                    : "no temperature, current and frequency was measured on two devices with a readable angle"
                return Comparison(
                    sampleUID: sampleUID, harmonic: n, extraction: method == .highField ? "HFE" : "WA", complete: complete,
                    comparableGroups: groups(result.comparableGroups), notComparableGroups: groups(result.notComparableGroups),
                    excludedFromAngleView: result.excludedFromAngleView.map { "\($0.device): \($0.reason)" },
                    missingFits: result.missingFitItems.map { "\($0.device) at \($0.temperatureK) K: \($0.reason)" },
                    notes: group.isEmpty ? [] : ThreeOmegaPlotComputation.comparisonNotes(plot, ingestion: ingestion, methods: methods),
                    noComparisonReason: reason
                )
            }
        }
    }
}
