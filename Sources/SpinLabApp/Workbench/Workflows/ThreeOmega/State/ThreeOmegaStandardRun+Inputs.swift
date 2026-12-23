import Foundation
import SpinLabDomain

// MARK: - Task 11 P5b — the Library side of a 3ω run on standard (V2) Datasets
//
// What a run read is only half of α/β: the device's dimensions come from the Sample's own table and the
// RT curve is bound to the Sample and device. This file owns reading those, the plan that says what is
// still missing, and the numbers offered for a Sample Result.

@MainActor
extension ThreeOmegaWorkspaceStore {

    // MARK: - What the run read

    /// True when the last run read at least one standard Dataset.
    var hasStandardSweeps: Bool { ingestionResult?.fieldSweeps.contains { $0.standardInput != nil } ?? false }

    /// The harmonic the shown results were computed with (not the control, which may have moved since).
    var shownHarmonic: Int { ingestionResult?.fieldSweeps.first { $0.standardInput != nil }?.standardInput?.harmonic ?? standardRun.harmonic }

    /// What α/β can be derived from now; nil when the run read no standard Dataset.
    var standardPlan: ThreeOmegaStandardScalingPlan? {
        guard let result = ingestionResult, hasStandardSweeps else { return nil }
        let tables = deviceTables
        let choices = ThreeOmegaStandardScalingPlan.deviceChoices(result.fieldSweeps).map(\.key)
        let focus = standardRun.focusedDevice.flatMap { choices.contains($0) ? $0 : nil } ?? choices.first
        return ThreeOmegaStandardScalingPlan.make(
            sweeps: result.fieldSweeps, harmonic: shownHarmonic,
            geometryBySample: tables.bySample, geometryErrors: tables.errors,
            rt: result.rtResult, rtSampleUID: cachedRTResult?.standardInput?.sampleUID, focus: focus
        )
    }

    /// The device table of each Sample the run read from (nil = the Sample has none). Read from disk every time,
    /// never kept: a dimension changed in the Library is what the next calculation, write or save sees.
    var deviceTables: (bySample: [String: SampleDeviceGeometry?], errors: [String: String]) {
        var tables: [String: SampleDeviceGeometry?] = [:]
        var errors: [String: String] = [:]
        let root = URL(fileURLWithPath: lastLibraryRootPath, isDirectory: true)
        for uid in Set(ingestionResult?.fieldSweeps.compactMap { $0.standardInput?.sampleUID } ?? []) {
            do {
                tables.updateValue(try LibraryDeviceGeometryService.read(sampleUID: uid, rootURL: root, libraryStore: LibraryStore()), forKey: uid)
            } catch {
                errors[uid] = error.localizedDescription
            }
        }
        return (tables, errors)
    }

    // MARK: - Wiring into the run (analysis, RT choice, Scaling Law)

    var standardIngestContext: (Int, IngestThreeOmegaSelectionsUseCase.StandardResolver) { (standardRun.harmonic, standardResolver) }

    var standardResolver: IngestThreeOmegaSelectionsUseCase.StandardResolver {
        standardRun.resolverFactory?(lastLibraryRootPath) ?? Self.libraryResolver(rootPath: lastLibraryRootPath)
    }

    nonisolated static func libraryResolver(rootPath: String) -> IngestThreeOmegaSelectionsUseCase.StandardResolver {
        { ref in
            guard case let .datasetV2(datasetID, _, sampleUID, _, _) = ref, !rootPath.isEmpty else { throw LibraryAssetError.v2Required }
            return try LibraryAssetService(libraryStore: LibraryStore()).resolveMeasurementInput(
                datasetID: datasetID, expectedSampleUID: sampleUID, rootURL: URL(fileURLWithPath: rootPath, isDirectory: true)
            )
        }
    }

    /// A run on standard (V2) data is not stored as an Analysis Pack: a Pack would hold paths and series, not Library identity.
    var packSupported: Bool { !hasStandardSweeps }

    /// A chosen RT Dataset that gives no curve (not an RT, channel unreadable) is reported and not bound.
    func acceptStandardRT(_ result: RTAnalysisResult, hit: WorkflowMeasurementSearchHit) -> Bool {
        guard hit.inputRef != nil else { return true }
        guard selectedRTHit == hit else { return false }   // read for a run or choice that has since been replaced
        guard result.temperatureK.isEmpty || result.rxx.isEmpty else { return true }
        isAnalyzingRT = false
        selectedRTHit = nil
        cachedRTResult = nil            // an earlier RT must not stay bound while the control shows none
        ingestionResult?.rtResult = nil
        refreshTransportDerivedPlots(reason: "RT rejected")
        rtAnalysisMessage = "This file gives no RT curve: " + (result.warnings.isEmpty ? "it is not confirmed as RT." : result.warnings.joined(separator: " | "))
        return false
    }

    func finishStandardAnalysis(_ result: ThreeOmegaIngestionResult) {
        standardRun.candidateEpoch &+= 1
        prepareStandardInputs()
    }

    /// Which device of which Sample α/β is for; nil when the run reads no standard sweep.
    var standardRTContext: String? { standardPlan?.focusKey }

    /// Moves α/β to another device of the run. Its own RT and dimensions apply; the plots stay as they are.
    func focusStandardDevice(_ key: String) {
        let before = standardRTContext
        standardRun.focusedDevice = key
        guard before != standardRTContext else { return }
        dropRTOfStandardRun()
        standardRun.geometryEditMessage = nil
        standardRun.candidateEpoch &+= 1
        prepareStandardInputs()   // binds that device's own RT where there is one, then recomputes α/β
    }

    /// The device after the one α/β is for, in the order shown (wrapping round); nil with one device.
    var nextStandardDevice: ThreeOmegaStandardScalingPlan.DeviceChoice? {
        guard let plan = standardPlan, plan.devices.count > 1,
              let at = plan.devices.firstIndex(where: { $0.key == plan.focusKey }) else { return nil }
        return plan.devices[(at + 1) % plan.devices.count]
    }


    /// Remembers the selection of a run that starts (for a changed harmonic).
    func beginStandardRun(_ hits: [WorkflowMeasurementSearchHit]) {
        standardRun.lastAnalyzedHits = hits
        standardRun.sweepsPending = true
    }

    /// Takes the RT the user (or the default) chose, and records which device it is for: the one shown, or the
    /// run being read when it is chosen before or during one. False when it is refused.
    func chooseRT(_ hit: WorkflowMeasurementSearchHit) -> Bool {
        if refuseSeveralChannelRT(hit) { return false }
        selectedRTHit = hit
        let pending = standardRun.sweepsPending && isAnalyzing   // a cancelled run leaves no run pending
        standardRun.rtBinding = !pending && hasStandardSweeps ? .device(standardRTContext) : .forNextRun
        return true
    }

    /// Called when a new run's sweeps are in, before α/β is computed. The RT the user chose stays while the
    /// run is about the device it was chosen for (Analyze again, another harmonic, fewer temperatures); for
    /// another device or Sample it goes, so that device's own RT can be bound.
    func reconcileRTAfterRun() {
        standardRun.sweepsPending = false
        guard hasStandardSweeps, selectedRTHit != nil || cachedRTResult != nil else { return }
        switch standardRun.rtBinding {
        case .forNextRun: standardRun.rtBinding = .device(standardRTContext)
        case .device(let context) where context != standardRTContext: dropRTOfStandardRun(); return
        case .device: break
        }
        // An RT read while the run was being read reached the run it replaced: this run takes it too.
        if ingestionResult?.rtResult == nil, let rt = cachedRTResult, !rt.temperatureK.isEmpty { bindRTCurve(rt) }
    }

    /// Clearing the run also forgets the RT a reopened Plot asked for and the dimensions it showed.
    func endStandardRun() {
        dropRTOfStandardRun()
        standardRun.restoredRTDatasetID = nil
        standardRun.shownGeometry = nil
        standardRun.lastAnalyzedHits = []
        standardRun.focusedDevice = nil
        standardRun.sweepsPending = false
    }

    /// The RT of a standard run, dropped when the run is cleared or moves to another device.
    func dropRTOfStandardRun() {
        guard hasStandardSweeps else { return }
        selectedRTHit = nil
        cachedRTResult = nil
        ingestionResult?.rtResult = nil
        isAnalyzingRT = false
        rtAnalysisMessage = nil
        standardRun.notice = nil
    }

    /// The dimensions the Transport Geometry fields show: for a standard run the Sample's device table (kept
    /// apart from the typed fields, so they come back unchanged for a run on version 1 files, #403); else the
    /// typed fields.
    var shownGeometry: ThreeOmegaGeometry {
        hasStandardSweeps ? (standardRun.shownGeometry ?? ThreeOmegaGeometry()) : geometry
    }

    /// A changed harmonic analyses the last run's selection again, so what is shown follows the setting.
    func setStandardHarmonic(_ n: Int) {
        guard n != standardRun.harmonic else { return }
        standardRun.harmonic = n
        standardRun.openedFormalPlotTarget = nil
        let hits = standardRun.lastAnalyzedHits
        // Not what it showed: a harmonic that gave no sweep must not stop the next one; a run being read is replaced.
        guard hits.contains(where: { $0.inputRef != nil }) else { return }
        runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
            workflowID: workflowID, queryText: "", selectedIDs: Set(hits.map(\.id)), selectedHits: hits,
            sourceHitCount: hits.count, selectionSource: .canonicalSnapshot))
    }

    /// A standard RT Dataset is one channel (specs/03 K7). One that still holds several (standardized before
    /// that rule) is not an RT curve: it is not bound, and no channel is picked for it. True after saying so.
    func refuseSeveralChannelRT(_ hit: WorkflowMeasurementSearchHit) -> Bool {
        guard hit.inputRef != nil, hit.channels.count > 1 else { return false }
        rtSearchResults = []
        showRTPopover = false
        clearRTSelection()
        rtAnalysisMessage = "This RT Dataset holds \(hit.channels.count) channels, made before RT was split into one Dataset per channel, so it cannot be used as the RT curve."
        return true
    }

    /// For a standard run the Scaling Law needs one device, its dimensions and RT; says what is missing and stops.
    /// Doubts do not stop it: they are shown beside the result.
    func standardScalingBlocked(_ plan: ThreeOmegaStandardScalingPlan, rt: ThreeOmegaRTResult?) -> Bool {
        standardRun.shownGeometry = plan.geometry
        if let key = plan.focusKey, let name = plan.device, plan.dimensions?.isComplete == true {
            let used = ThreeOmegaStandardRun.UsedDimensions(deviceKey: key, deviceName: name, geometry: plan.geometry)
            if standardRun.lastUsedDimensions != used { standardRun.lastUsedDimensions = used }
        }
        guard !plan.isReady || rt == nil else { return false }
        isRefreshingTransportDerivedPlots = false
        transportDerivedStatus = .unavailable(plan.blockers.isEmpty
            ? "Scaling Law unavailable: no RT curve is chosen."
            : "Scaling Law unavailable: " + plan.blockers.joined(separator: "; ") + ".")
        scalingResult = nil
        standardRun.candidateEpoch &+= 1
        _clearScalingTabOutput()
        _clearTemperatureDependenceTabOutput()
        return true
    }

    // MARK: - After a run: dimensions and RT

    /// Binds the RT curve for a finished run, then computes α/β.
    func prepareStandardInputs() {
        guard hasStandardSweeps else { standardRun.notice = nil; return }
        bindDefaultRTIfNeeded()
        refreshTransportDerivedPlots(reason: "standard inputs ready")
    }

    /// Which RT a run uses, in this order: the one the reopened Plot recorded; else the one the user chose;
    /// else the Sample's RT Dataset of the same device when there is exactly one. Nothing else is guessed.
    private func bindDefaultRTIfNeeded() {
        guard selectedRTHit == nil, cachedRTResult == nil, !isAnalyzingRT, let plan = standardPlan,
              let uid = plan.sweeps.first?.standardInput?.sampleUID else { return }
        if standardRun.restoredRTDatasetID == nil, plan.focusKey == nil {
            standardRun.notice = nil   // no one device: no one RT fits; α/β says to pick one device
            return
        }
        let device = plan.device
        let root = URL(fileURLWithPath: lastLibraryRootPath, isDirectory: true)
        if let restored = standardRun.restoredRTDatasetID {
            // A stored Plot declared this RT curve: use it, with no reminder (the Plot keeps the choice).
            standardRun.restoredRTDatasetID = nil
            if let catalog = try? LibraryAssetService(libraryStore: LibraryStore()).listMeasurementCatalog(rootURL: root),
               let entry = catalog.datasets.first(where: { $0.datasetID == restored }),   // it may be another Sample's RT
               let registration = WorkbenchV2InputRegistry.registration(for: entry) {
                selectRTHit(SearchWorkflowMeasurementsUseCase.standardHit(entry: entry, registration: registration, displayName: "RT"))
                return
            }
            // Never swapped for another file: a Replace would then record an RT the Plot was not made with.
            standardRun.notice = "The RT curve this Plot used is no longer available; choose one under Auxiliary Input."
            return
        }
        guard !lastLibraryRootPath.isEmpty, let catalog = try? LibraryAssetService(libraryStore: LibraryStore()).listMeasurementCatalog(rootURL: root) else {
            standardRun.notice = "RT: the Library's measurements could not be listed; choose an RT under Auxiliary Input."
            return
        }
        let wanted = device.flatMap { SampleDeviceKey(conditionText: $0) }
        let rtEntries = catalog.datasets.filter {
            $0.sampleUID == uid && $0.workflowOrigin.isConfirmed && $0.workflowID?.lowercased() == WorkflowKey.rt.rawValue.lowercased()
                && WorkbenchV2InputRegistry.registration(for: $0) != nil
        }
        let same = rtEntries.filter { entry in
            guard let wanted, let text = entry.conditionValues["device"] else { return false }
            return SampleDeviceKey(conditionText: text) == wanted
        }
        let name = device ?? "unknown"
        guard same.count == 1, let entry = same.first, let registration = WorkbenchV2InputRegistry.registration(for: entry) else {
            standardRun.notice = same.isEmpty
                ? "No RT of this Sample is recorded for device \(name). Choose one under Auxiliary Input."
                : "\(same.count) RT files of this Sample match device \(name). Choose one under Auxiliary Input."
            return
        }
        standardRun.notice = nil
        selectRTHit(SearchWorkflowMeasurementsUseCase.standardHit(entry: entry, registration: registration, displayName: "RT"))
    }

    // MARK: - Dimensions typed in the Workbench go to the Sample's table (the same data the Library shows)

    /// Writes one dimension of the plan's device into the Sample's table: the device row's own value (an override of
    /// the default). `nil` removes the override so the Sample default applies again; the row stays, because it is
    /// what registers the device on the Sample.
    func setDeviceDimension(_ field: DeviceDimensionField, to value: Double?) {
        setDeviceDimensions([(field, value)])
    }

    /// The last complete dimensions α/β used for another device in this session, offered for a device that has
    /// none yet (same Hall-bar pattern). Nothing is copied until the user presses it; then it is typed into the
    /// Sample's table like any other edit.
    var reusableDimensions: ThreeOmegaStandardRun.UsedDimensions? {
        guard let last = standardRun.lastUsedDimensions, let plan = standardPlan, plan.focusKey != last.deviceKey,
              plan.dimensions?.isComplete != true else { return nil }
        return last
    }

    func useLastDimensions() {
        guard let last = reusableDimensions else { return }
        setDeviceDimensions([(.lxx, last.geometry.lxx), (.lxy, last.geometry.lxy), (.thickness, last.geometry.dNm)])
    }

    private func setDeviceDimensions(_ changes: [(DeviceDimensionField, Double?)]) {
        guard let plan = standardPlan, plan.focusKey != nil, let uid = plan.sweeps.first?.standardInput?.sampleUID,
              let dataset = plan.sweeps.first?.standardInput, let name = plan.device,
              let key = SampleDeviceKey(conditionText: name) else {
            standardRun.geometryEditMessage = "Dimensions can be set once the sweeps name a device of one Sample."
            return
        }
        if changes.contains(where: { $0.1.map { !($0.isFinite && $0 > 0) } ?? false }) {
            standardRun.geometryEditMessage = "A dimension must be a positive number."; return
        }
        guard !lastLibraryRootPath.isEmpty else { return }
        let root = URL(fileURLWithPath: lastLibraryRootPath, isDirectory: true)
        let service = LibraryResultService(libraryStore: LibraryStore())
        do {
            let source = SampleResultSource(sampleUID: uid, datasetID: dataset.datasetID, revision: dataset.revision)
            let sample = try service.resolveV2AssignmentTarget(sampleUID: uid, sources: [source], rootURL: root)
            var table = sample.deviceGeometry ?? SampleDeviceGeometry()
            let index = table.devices.firstIndex { $0.key == table.row(for: key)?.key }
            let adds = changes.contains { $0.1 != nil }
            if index == nil, adds {
                table.devices.append(SampleDeviceGeometry.Device(angleDeg: key.angleDeg, number: key.number))
            }
            if let at = index ?? (adds ? table.devices.count - 1 : nil) {
                for (field, value) in changes {
                    switch field {
                    case .lxx: table.devices[at].lxxUm = value
                    case .lxy: table.devices[at].lxyUm = value
                    case .thickness: table.devices[at].thicknessNm = value
                    }
                }
            }
            standardRun.geometryEditMessage = try service.setDeviceGeometry(table, expected: sample.deviceGeometry, sample: sample, rootURL: root)
            standardRun.candidateEpoch &+= 1
            refreshTransportDerivedPlots(reason: "device dimensions edited")
            standardRun.shownGeometry = standardPlan?.geometry ?? standardRun.shownGeometry
        } catch {
            // The table may have been written even though a later step failed: show what is on disk, not a guess.
            standardRun.shownGeometry = standardPlan?.geometry ?? standardRun.shownGeometry
            standardRun.geometryEditMessage = error.localizedDescription
        }
    }

    // MARK: - α/β offered for a Sample Result (written only after the user confirms, through the Result service)

    /// The value of one metric of one fit range of the current Scaling Law, or why there is none.
    func resultCandidate(segment: ThreeOmegaScalingSegment, metric: ThreeOmegaResultMetric) -> SampleResultCandidate? {
        guard let plan = standardPlan, plan.isReady, !isAnalyzing, !isRefreshingTransportDerivedPlots,
              scalingResult?.segments.contains(where: { $0.id == segment.id }) == true,
              scalingResult?.dimensions == plan.dimensions,   // fitted with other dimensions than the Sample now gives
              let rtInput = cachedRTResult?.standardInput else { return nil }
        // Every Dataset the value was fitted from: all sweeps of the device, then the RT curve.
        let sweepSources = plan.sweeps.compactMap { sweep in
            sweep.standardInput.map { SampleResultSource(sampleUID: $0.sampleUID, datasetID: $0.datasetID, revision: $0.revision) }
        }
        let sources = sweepSources + [SampleResultSource(sampleUID: rtInput.sampleUID, datasetID: rtInput.datasetID, revision: rtInput.revision)]
        guard var entry = scalingMetrics(for: segment).first(where: { $0.metric == metric.entryName }),
              entry.value.isFinite else { return nil }
        // What the value was computed with, so a written α/β can be traced (K10: it is not updated later).
        entry.sampleKey = plan.sweeps.first?.sampleID?.components(separatedBy: "#").first ?? entry.sampleKey
        entry.conditions["device"] = plan.device
        entry.conditions["harmonic"] = "\(shownHarmonic)ω"
        if let dims = plan.dimensions {
            func text(_ v: EffectiveDeviceDimensions.Value?) -> String { v.map { "\($0.value) (\($0.origin == .sampleDefault ? "default" : "device"))" } ?? "-" }
            entry.conditions["geometry"] = "Lxx \(text(dims.lxxUm)) μm, Lxy \(text(dims.lxyUm)) μm, d \(text(dims.thicknessNm)) nm"
        }
        if let rt = selectedRTHit?.fileName ?? scalingResult?.rtSourceFilePath {
            entry.conditions["rt"] = [rt, scalingResult?.rtChannelID].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        let confirmations = plan.concerns.map { "\($0) (confirmed by the user)" }
        if !confirmations.isEmpty { entry.conditions["confirmed"] = confirmations.joined(separator: "; ") }
        // `scalingResult` always comes from `ThreeOmegaPlotComputation.scaling`, the one caller of the scaling use case, which
        // sets its method. It is nil only for a result restored from before methods were recorded, and is then shown as unknown.
        return SampleResultCandidate(
            metricName: metric.displayName, value: entry.value, unit: entry.canonicalUnit,
            sourceSampleKey: entry.sampleKey, sourceBatchID: plan.sweeps.first?.sampleMetadata?["batchID"] ?? "",
            inputSummary: "\(plan.sweeps.count) sweep(s), device \(plan.device ?? "unknown"), \(shownHarmonic)ω",
            conditions: entry.conditions, origin: .computed, runToken: standardRun.scalingRunToken, overrideRevision: nil,
            sources: sources, confirmations: confirmations, method: scalingResult?.method
        )
    }

    func isCurrent(_ candidate: SampleResultCandidate) -> Bool {
        guard candidate.runToken == standardRun.scalingRunToken, let segment = scalingResult?.segments.first(where: { seg in
            Self.rangeText(seg) == candidate.conditions["range"]
        }), let metric = [ThreeOmegaResultMetric.alpha, .beta].first(where: { $0.displayName == candidate.metricName }) else { return false }
        return resultCandidate(segment: segment, metric: metric) == candidate
    }

    func noteResultAssigned(metricName: String, definitionLabel: String, value: Double) {
        standardRun.resultAssignmentMessage = "\(metricName) written to \(definitionLabel): \(String(format: "%.10g", value))"
    }
}

enum DeviceDimensionField: Sendable { case lxx, lxy, thickness }

enum ThreeOmegaResultMetric: Hashable, Sendable {
    case alpha, beta
    var displayName: String { self == .alpha ? "α" : "β" }
    var entryName: String { self == .alpha ? "alpha" : "beta" }

    /// The unit the metric is shown and saved in.
    var unit: String { self == .alpha ? "Ω·μm³·cm²·V⁻²·S⁻²" : "Ω·μm³·V⁻²" }

    /// The unit of the fit's raw SI value.
    var fitUnit: String { self == .alpha ? "Ω·m⁵·V⁻²·S⁻²" : "Ω·m³·V⁻²" }

    /// The fit's SI value in the metric's unit.
    func value(of segment: ThreeOmegaScalingSegment) -> Double {
        UnitBook.convert(self == .alpha ? segment.alpha : segment.beta, fromSymbol: fitUnit, toSymbol: unit)
    }
}

extension ThreeOmegaWorkspaceStore: SampleResultAssignmentHost {}

extension ThreeOmegaWorkspaceStore {
    var candidateEpoch: Int { standardRun.candidateEpoch }
}
