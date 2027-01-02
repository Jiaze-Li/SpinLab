import Foundation
import SpinLabDomain

/// #646: read-only 3ω evidence from an explicit selection of stored Datasets, Sources or Samples, as JSON
/// for a local Agent. Every number comes from the Workbench's own computation
/// (`ThreeOmegaPlotComputation`); nothing is imported, drawn, saved or changed, and no plot setting is used.
///
/// Every selected item ends as one input row: `analyzed`, `excluded` (readable, but not something this
/// analysis applies to, or left out by rule) or `failed` (it could not be read), so selected = analyzed + excluded + failed. A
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
        /// Every Dataset that is not named 3ω, by its confirmed type (`unnamed` without one), with the Samples that have it.
        var otherByType: [String: OtherType]
    }

    struct OtherType: Codable, Equatable, Sendable {
        var datasets = 0
        var sampleUIDs: [String] = []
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
            otherDatasets: catalog.datasets.filter { $0.datasetFormat == MeasurementTableCodec.format && !isThreeOmega($0) }.count,
            otherByType: Dictionary(grouping: catalog.datasets.filter { !isThreeOmega($0) }, by: { confirmedType($0) ?? "unnamed" }).mapValues {
                OtherType(datasets: $0.count, sampleUIDs: Set($0.map(\.sampleUID)).sorted())
            }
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
        /// With a Sample selection: what else is stored for it and is no 3ω field sweep (RT, IV, rotation, …). Not an input, not a
        /// failure, and not read here.
        var otherMeasurements: [OtherMeasurement]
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

    struct OtherMeasurement: Codable, Equatable, Sendable {
        /// nil when the file has no standardized Dataset.
        var datasetID: String?
        var sourceID: String
        var sampleUID: String
        var fileName: String
        /// The confirmed type.
        var type: String
        var conditions: [String: String]
        var measuredAt: String?
        var reason: String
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
        var datasetRevision: Int
        var sourceID: String
        var sampleUID: String
        var harmonic: Int
        var device: String
        var deviceAngleDeg: Double?
        var temperatureK: Double
        var temperatureEvidence: ThreeOmegaStandardReader.TemperatureEvidence
        var omittedRows: [Int]
        var currentRmsA: Double
        var frequencyHz: Double?
        var points: Int
        var fieldMinT: Double?
        var fieldMaxT: Double?
        /// 2 is one complete loop. More means that several loops were fitted as one (#380).
        var halfLoops: Int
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
        /// HFE − WA of the analysed harmonic and of the 1ω control; nil unless both exist.
        var hfeMinusWA: MethodDifference?
        var controlHFEMinusWA: MethodDifference?
        /// Values that do not exist for this sweep; a failed HFE is never replaced by WA.
        var unavailable: [String]
        /// The same values with the reason of each.
        var absences: [Absence]
        /// The component that carries no signal against the signal, for the analysed harmonic and the 1ω control (nil without 1ω).
        var phase: ThreeOmegaPhaseCheck
        var controlPhase: ThreeOmegaPhaseCheck?
        /// Noise, HFE error and even part of the analysed harmonic and of the 1ω control, in ohm.
        var quality: ThreeOmegaLoopExtraction.Quality?
        var controlQuality: ThreeOmegaLoopExtraction.Quality?
        /// Doubts and diagnostics of the reader (loops, phase, left-out rows, HFE/WA apart).
        var warnings: [String]
    }

    struct Absence: Codable, Equatable, Sendable {
        /// For example "3ω HFE".
        var quantity: String
        var reason: String
    }

    struct MethodDifference: Codable, Equatable, Sendable {
        var differenceOhm: Double
        /// As a fraction of the larger magnitude; nil when both are zero.
        var relative: Double?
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
        var relativeDifference = "difference / larger of the two magnitudes"
    }

    struct Restriction: Codable, Equatable, Sendable {
        var state: String
        var reason: String
    }

    /// One thing to analyse: a catalog Dataset, or an input already settled without reading a table.
    struct Plan {
        var entries: [MeasurementCatalogEntry] = []
        var settled: [Input] = []
        var others: [OtherMeasurement] = []
    }

    /// `counting` is told after every Dataset how many of them are read.
    static func run(
        selection: Selection, rootURL: URL, service: LibraryAssetService, counting: ((Int, Int) -> Void)? = nil
    ) throws -> Report {
        let started = Date()
        let plan = try plan(selection: selection, rootURL: rootURL, service: service)
        var inputs = plan.settled
        var sweeps: [Sweep] = []
        var results: [String: [(Sweep, ThreeOmegaFieldSweepResult)]] = [:]
        let resolver = ThreeOmegaWorkspaceStore.libraryResolver(rootPath: rootURL.path)
        for (index, entry) in plan.entries.enumerated() {
            let analyzed = analyze(entry, rootURL: rootURL, service: service, resolver: resolver)
            counting?(index + 1, plan.entries.count)
            inputs.append(analyzed.input)
            for pair in analyzed.sweeps {
                sweeps.append(pair.0)
                results[pair.0.sampleUID, default: []].append(pair)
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
            counts: counts, inputs: inputs, sweeps: sweeps, comparisons: comparisons, otherMeasurements: plan.others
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
            // A scan that did not finish is left out by rule; any other refusal is a file that could not be read.
            if case let .notStandardized(code, _) = source.standardization, code != "incomplete_scan" { input.status = "failed" }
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
                    case let .no(reason):
                        plan.others.append(other(entry, reason: reason))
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
            let sourceOnly = catalog.sourceOnly.filter { $0.sampleUID == uid }
            let sources = sourceOnly.filter { WorkflowKey.threeOmega.matches($0.workflowID) }
            plan.others += sourceOnly.filter { !WorkflowKey.threeOmega.matches($0.workflowID) }.map(other)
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

    /// The type a person or a rule confirmed; nil when nobody did.
    static func confirmedType(_ entry: MeasurementCatalogEntry) -> String? { entry.workflowOrigin.isConfirmed ? entry.workflowID : nil }

    /// Set when a lookup failed only because the Dataset is confirmed as another type whose columns have no scientific mapping
    /// (IV, rotation, RSM, …): this analysis does not apply to it, and nothing went wrong. A file named 3ω or not named is not that.
    static func otherTypeReason(_ entry: MeasurementCatalogEntry, _ error: Error) -> String? {
        guard case .unmappedDataset? = error as? SemanticColumnLookupError, let type = confirmedType(entry), !isThreeOmega(entry) else { return nil }
        return "filed as \(type), and its columns have no scientific mapping: this analysis does not apply to it"
    }

    private static func other(_ entry: MeasurementCatalogEntry, reason: String) -> OtherMeasurement {
        OtherMeasurement(
            datasetID: entry.datasetID, sourceID: entry.sourceID, sampleUID: entry.sampleUID, fileName: entry.originalFileName,
            type: confirmedType(entry) ?? "unnamed", conditions: entry.conditions.filter { $0.value.origin.isConfirmed }.mapValues(\.value),
            measuredAt: entry.measuredAt, reason: reason
        )
    }

    private static func other(_ source: MeasurementCatalogSourceOnlyEntry) -> OtherMeasurement {
        OtherMeasurement(
            datasetID: nil, sourceID: source.sourceID, sampleUID: source.sampleUID, fileName: source.originalFileName,
            type: source.workflowID ?? "unnamed", conditions: source.conditions.filter { $0.value.origin.isConfirmed }.mapValues(\.value),
            measuredAt: source.measuredAt, reason: "no standardized Dataset (\(describe(source.standardization)))"
        )
    }

    private enum FieldSweepCheck { case yes, no(String), failed(String) }

    private static func fieldSweepCheck(_ entry: MeasurementCatalogEntry, rootURL: URL, service: LibraryAssetService) -> FieldSweepCheck {
        guard entry.datasetFormat == MeasurementTableCodec.format else { return .no(notATable) }
        do {
            let resolved = try service.resolveMeasurementInput(datasetID: entry.datasetID, expectedSampleUID: entry.sampleUID, rootURL: rootURL)
            return try ThreeOmegaStandardReader.notAFieldSweep(resolved).map(FieldSweepCheck.no) ?? .yes
        } catch {
            return otherTypeReason(entry, error).map(FieldSweepCheck.no) ?? .failed(error.localizedDescription)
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
        let resolved: ResolvedMeasurement
        do {
            resolved = try service.resolveMeasurementInput(datasetID: entry.datasetID, expectedSampleUID: entry.sampleUID, rootURL: rootURL)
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
            if let reason = otherTypeReason(entry, error) {
                input.reasons = [reason]
            } else {
                input.status = "failed"
                input.reasons = [error.localizedDescription]
            }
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
            guard let result = ingestion.fieldSweeps.first, let read = result.standardInput,
                  let reading = try? ThreeOmegaStandardReader().read(resolved, harmonic: n) else {
                // The run's "no RT chosen" note is about the Scaling Law, which this command does not compute.
                let why = ingestion.warnings.filter { !$0.hasPrefix("No RT file") && !$0.hasPrefix(IngestThreeOmegaSelectionsUseCase.nothingAnalysedPrefix) }
                input.reasons.append("\(n)ω: \(why.joined(separator: " | "))")
                continue
            }
            input.analyzedHarmonics.append(n)
            input.device = read.device
            input.deviceAngleDeg = ThreeOmegaDeviceAngleParser.parseDegrees(result.device)
            sweeps.append((sweep(result, read: read, reading: reading, warnings: ingestion.warnings.filter { !$0.hasPrefix("No RT file") }), result))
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

    private static func sweep(
        _ r: ThreeOmegaFieldSweepResult, read: ThreeOmegaStandardInput, reading: ThreeOmegaStandardReader.Reading, warnings: [String]
    ) -> Sweep {
        func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }
        func difference(harmonic: Int) -> MethodDifference? {
            guard let hfe = r.rahe(harmonic: harmonic, method: .highField), let wa = r.rahe(harmonic: harmonic, method: .window) else { return nil }
            return MethodDifference(differenceOhm: hfe - wa, relative: ThreeOmegaSampleComparison.relativeDifference(hfe, wa))
        }
        // The fit keeps no reason for a missing Hc, so the same tool is asked again on the same corrected loop.
        func hcReason(_ loop: [Double]) -> String {
            guard loop.contains(where: \.isFinite) else { return "the Dataset records no 1ω signal" }
            return ThreeOmegaLoopExtraction.coerciveField(field: r.hField, loop: loop).reason ?? "the value is not finite"
        }
        let n = read.harmonic
        let absences: [(String, Double?, () -> String?)] = [
            ("1ω HFE", finite(r.rahe1omega), { r.raheAbsenceReason(harmonic: 1, method: .highField) }),
            ("1ω WA", finite(r.rahe1omegaWA), { r.raheAbsenceReason(harmonic: 1, method: .window) }),
            ("1ω Hc", finite(r.hc1omega), { hcReason(r.r1omega) }),
            ("\(n)ω HFE", r.rahe(harmonic: 3, method: .highField), { r.raheAbsenceReason(harmonic: 3, method: .highField) }),
            ("\(n)ω WA", r.rahe(harmonic: 3, method: .window), { r.raheAbsenceReason(harmonic: 3, method: .window) }),
            ("\(n)ω Hc", finite(r.hc3omega), { hcReason(r.r3omega) }),
        ]
        let missing = absences.filter { $0.1 == nil }.map { Absence(quantity: $0.0, reason: $0.2() ?? "the value is not finite") }
        // The loops the extractions read, in ohm.
        let fitter = ThreeOmegaFitUseCase(), signals = reading.signals
        func quality(_ values: [Double]) -> ThreeOmegaLoopExtraction.Quality? {
            guard values.contains(where: \.isFinite) else { return nil }
            return ThreeOmegaLoopExtraction.quality(
                field: signals.field, loop: fitter.correctedLoop(field: signals.field, values: values), settings: fitter.extractionSettings
            )
        }
        return Sweep(
            datasetID: read.datasetID, datasetRevision: read.revision, sourceID: read.sourceID, sampleUID: read.sampleUID, harmonic: n,
            device: r.device, deviceAngleDeg: ThreeOmegaDeviceAngleParser.parseDegrees(r.device),
            temperatureK: r.temperatureK, temperatureEvidence: reading.temperatureEvidence, omittedRows: reading.omittedRows,
            currentRmsA: r.iRms, frequencyHz: r.frequencyHz, points: r.hField.count,
            fieldMinT: r.hField.min(), fieldMaxT: r.hField.max(), halfLoops: ThreeOmegaStandardReader.halfLoops(field: r.hField),
            rahe1omegaHFEOhm: finite(r.rahe1omega), rahe1omegaWAOhm: finite(r.rahe1omegaWA), hc1omegaT: finite(r.hc1omega),
            vAHEHFEVolt: finite(r.v3omegaFit), vAHEWAVolt: finite(r.v3omegaWindow),
            raheHFEOhm: finite(r.rahe(harmonic: 3, method: .highField)), raheWAOhm: finite(r.rahe(harmonic: 3, method: .window)),
            hcT: finite(r.hc3omega), hfeMinusWA: difference(harmonic: 3), controlHFEMinusWA: difference(harmonic: 1),
            unavailable: missing.map(\.quantity), absences: missing, phase: reading.phase, controlPhase: reading.controlPhase,
            quality: quality(signals.vN.map { $0 / signals.iRms }), controlQuality: quality(signals.rHall), warnings: warnings
        )
    }
}
