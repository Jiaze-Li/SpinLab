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
        return ThreeOmegaStandardScalingPlan.make(
            sweeps: result.fieldSweeps, harmonic: shownHarmonic,
            geometryBySample: standardRun.geometryBySample, geometryErrors: standardRun.geometryErrors,
            rt: result.rtResult, rtSampleUID: cachedRTResult?.standardInput?.sampleUID,
            confirmed: standardRun.confirmedConcerns
        )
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
        standardRun.confirmedConcerns = []                 // a newly chosen RT is confirmed anew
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
        standardRun.confirmedConcerns = []                 // a new analysis is confirmed anew
        prepareStandardInputs()
    }

    /// The user saw these doubts and wants α/β anyway (K9: the person decides).
    func confirmStandardConcerns(_ shown: [String]) {
        standardRun.confirmedConcerns = shown
        standardRun.candidateEpoch &+= 1
        refreshTransportDerivedPlots(reason: "inputs confirmed by the user")
    }

    /// Nothing of a selection that covers several devices is analysed; returns true after saying so.
    func refuseSeveralDevices(_ result: ThreeOmegaIngestionResult) -> Bool {
        guard let refusal = ThreeOmegaStandardScalingPlan.oneDeviceRefusal(result.fieldSweeps) else { return false }
        clearPlot()
        analysisMessage = refusal
        return true
    }

    /// Clearing the run also forgets the RT a reopened Plot asked for.
    func endStandardRun() {
        dropRTOfStandardRun()
        standardRun.restoredRTBinding = nil
    }

    /// An RT belongs to the analysis it was chosen in: when a standard run is replaced or cleared, its RT goes
    /// with it. One chosen before the first run is kept for that run.
    func dropRTOfStandardRun() {
        guard hasStandardSweeps else { return }
        selectedRTHit = nil
        cachedRTResult = nil
        isAnalyzingRT = false
        rtAnalysisMessage = nil
        standardRun.notice = nil
    }

    /// One RT curve is used: a file with several confirmed channels asks which one (never "first channel wins").
    func askRTChannelIfNeeded(_ hit: WorkflowMeasurementSearchHit) -> Bool {
        guard hit.inputRef != nil, hit.channels.count > 1 else { return false }
        rtSearchResults = []
        showRTPopover = false
        pendingSaveQuestion = ThreeOmegaSaveQuestion(
            title: "Which channel of this RT file?",
            message: "The file has \(hit.channels.count) channels; Rxx(T) is read from one of them.",
            choices: hit.channels.map { channel in
                ThreeOmegaSaveQuestion.Choice(title: channel) { [weak self] in
                    self?.pendingSaveQuestion = nil
                    var chosen = hit
                    chosen.channels = [channel]
                    self?.selectRTHit(chosen)
                }
            })
        return true
    }

    /// For a standard run the Scaling Law needs the device's dimensions and RT; says what is missing and stops.
    func standardScalingBlocked(_ plan: ThreeOmegaStandardScalingPlan, rt: ThreeOmegaRTResult?) -> Bool {
        geometry = plan.geometry
        guard !plan.isReady || rt == nil else { return false }
        isRefreshingTransportDerivedPlots = false
        transportDerivedStatus = .unavailable(plan.blockers.isEmpty
            ? "Scaling Law waits for your confirmation: " + plan.unconfirmed.joined(separator: "; ") + "."
            : "Scaling Law unavailable: " + plan.blockers.joined(separator: "; ") + ".")
        scalingResult = nil
        standardRun.candidateEpoch &+= 1
        _clearScalingTabOutput()
        _clearTemperatureDependenceTabOutput()
        return true
    }

    // MARK: - After a run: dimensions and RT

    /// Reads the Sample's device table and binds the RT curve, then recomputes α/β.
    func prepareStandardInputs() {
        guard hasStandardSweeps, let result = ingestionResult else {
            standardRun.geometryBySample = [:]; standardRun.geometryErrors = [:]; standardRun.notice = nil
            return
        }
        let root = lastLibraryRootPath
        let uids = Set(result.fieldSweeps.compactMap { $0.standardInput?.sampleUID })
        let revision = _analysisRevision
        standardRun.inputsTask?.cancel()
        standardRun.inputsTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> ([String: SampleDeviceGeometry?], [String: String]) in
                var tables: [String: SampleDeviceGeometry?] = [:]
                var errors: [String: String] = [:]
                for uid in uids {
                    do {
                        let table = try LibraryDeviceGeometryService.read(sampleUID: uid, rootURL: URL(fileURLWithPath: root, isDirectory: true), libraryStore: LibraryStore())
                        tables.updateValue(table, forKey: uid)
                    } catch {
                        errors[uid] = error.localizedDescription
                    }
                }
                return (tables, errors)
            }.value
            guard let self, !Task.isCancelled, self._analysisRevision == revision else { return }
            standardRun.geometryBySample = loaded.0
            standardRun.geometryErrors = loaded.1
            self.bindDefaultRTIfNeeded()
            self.refreshTransportDerivedPlots(reason: "standard inputs read")
        }
    }

    /// Which RT a run uses, in this order: the one the reopened Plot recorded; else the one the user chose;
    /// else the Sample's RT Dataset of the same device when there is exactly one. Nothing else is guessed.
    private func bindDefaultRTIfNeeded() {
        guard selectedRTHit == nil, cachedRTResult == nil, !isAnalyzingRT, let plan = standardPlan,
              let uid = plan.sweeps.first?.standardInput?.sampleUID else { return }
        let device = plan.device
        let root = URL(fileURLWithPath: lastLibraryRootPath, isDirectory: true)
        if let restored = standardRun.restoredRTBinding {
            // A stored Plot declared this RT curve: use it, with no reminder (the Plot keeps the choice).
            standardRun.restoredRTBinding = nil
            if let catalog = try? LibraryAssetService(libraryStore: LibraryStore()).listMeasurementCatalog(rootURL: root),
               let entry = catalog.datasets.first(where: { $0.datasetID == restored.datasetID && $0.sampleUID == uid }),
               let registration = WorkbenchV2InputRegistry.registration(for: entry) {
                var hit = SearchWorkflowMeasurementsUseCase.standardHit(entry: entry, registration: registration, displayName: "RT")
                if hit.channels.contains(restored.channelID) {
                    hit.channels = [restored.channelID]
                    selectRTHit(hit)
                    return
                }
            }
            standardRun.notice = "The RT curve this Plot used is no longer available; choose one under Auxiliary Input."
        }
        guard !lastLibraryRootPath.isEmpty, let catalog = try? LibraryAssetService(libraryStore: LibraryStore()).listMeasurementCatalog(rootURL: root) else {
            standardRun.notice = "RT: the Library's measurements could not be listed; choose an RT under Auxiliary Input."
            return
        }
        let wanted = device.flatMap { SampleDeviceKey(conditionText: $0) }
        let rtEntries = catalog.datasets.filter {
            $0.sampleUID == uid && $0.workflowOrigin.isConfirmed && $0.workflowID?.lowercased() == WorkflowKey.rt.rawValue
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
    /// the default). `nil` removes the override so the Sample default applies again.
    func setDeviceDimension(_ field: DeviceDimensionField, to value: Double?) {
        guard let plan = standardPlan, let uid = plan.sweeps.first?.standardInput?.sampleUID,
              let dataset = plan.sweeps.first?.standardInput, let name = plan.device,
              let key = SampleDeviceKey(conditionText: name) else {
            standardRun.geometryEditMessage = "Dimensions can be set once the sweeps name a device of one Sample."
            return
        }
        if let value, !(value.isFinite && value > 0) { standardRun.geometryEditMessage = "A dimension must be a positive number."; return }
        guard !lastLibraryRootPath.isEmpty else { return }
        let root = URL(fileURLWithPath: lastLibraryRootPath, isDirectory: true)
        let service = LibraryResultService(libraryStore: LibraryStore())
        do {
            let source = SampleResultSource(sampleUID: uid, datasetID: dataset.datasetID, revision: dataset.revision)
            let sample = try service.resolveV2AssignmentTarget(sampleUID: uid, sources: [source], rootURL: root)
            var table = sample.deviceGeometry ?? SampleDeviceGeometry()
            let index = table.devices.firstIndex { $0.key == table.row(for: key)?.key }
            if index == nil, value != nil {
                table.devices.append(SampleDeviceGeometry.Device(angleDeg: key.angleDeg, number: key.number))
            }
            if let at = index ?? (value != nil ? table.devices.count - 1 : nil) {
                switch field {
                case .lxx: table.devices[at].lxxUm = value
                case .lxy: table.devices[at].lxyUm = value
                case .thickness: table.devices[at].thicknessNm = value
                }
                // A row that no longer overrides anything is removed, so clearing a field restores the Sample default.
                let row = table.devices[at]
                if row.lxxUm == nil, row.lxyUm == nil, row.thicknessNm == nil { table.devices.remove(at: at) }
            }
            standardRun.geometryEditMessage = try service.setDeviceGeometry(table, expected: sample.deviceGeometry, sample: sample, rootURL: root)
            standardRun.geometryBySample.updateValue(table.isEmpty ? nil : table, forKey: uid)
            standardRun.geometryErrors[uid] = nil
            standardRun.candidateEpoch &+= 1
            refreshTransportDerivedPlots(reason: "device dimensions edited")
            geometry = standardPlan?.geometry ?? geometry
        } catch {
            // The table may have been written even though a later step failed: show what is on disk, not a guess.
            standardRun.geometryBySample.updateValue((try? LibraryDeviceGeometryService.read(sampleUID: uid, rootURL: root, libraryStore: LibraryStore())) ?? nil, forKey: uid)
            geometry = standardPlan?.geometry ?? geometry
            standardRun.geometryEditMessage = error.localizedDescription
        }
    }

    // MARK: - α/β offered for a Sample Result (written only after the user confirms, through the Result service)

    /// The value of one metric of one fit range of the current Scaling Law, or why there is none.
    func resultCandidate(segment: ThreeOmegaScalingSegment, metric: ThreeOmegaResultMetric) -> SampleResultCandidate? {
        guard let plan = standardPlan, plan.isReady, !isAnalyzing, !isRefreshingTransportDerivedPlots,
              scalingResult?.segments.contains(where: { $0.id == segment.id }) == true,
              let rtInput = cachedRTResult?.standardInput else { return nil }
        // Every Dataset the value was fitted from: all sweeps of the device, then the RT curve.
        let sweepSources = plan.sweeps.compactMap { sweep in
            sweep.standardInput.map { SampleResultSource(sampleUID: $0.sampleUID, datasetID: $0.datasetID, revision: $0.revision) }
        }
        let sources = sweepSources + [SampleResultSource(sampleUID: rtInput.sampleUID, datasetID: rtInput.datasetID, revision: rtInput.revision)]
        guard var entry = scalingMetrics(for: segment).first(where: { $0.metric == metric.entryName }), entry.value.isFinite else { return nil }
        // What the value was computed with, so a written α/β can be traced (K10: it is not updated later).
        entry.sampleKey = plan.sweeps.first?.sampleID?.components(separatedBy: "#").first ?? entry.sampleKey
        entry.conditions["device"] = plan.device
        entry.conditions["harmonic"] = "\(shownHarmonic)ω"
        if let dims = plan.dimensions {
            func text(_ v: EffectiveDeviceDimensions.Value?) -> String { v.map { "\($0.value) (\($0.origin == .sampleDefault ? "default" : "device"))" } ?? "-" }
            entry.conditions["geometry"] = "Lxx \(text(dims.lxxUm)) μm, Lxy \(text(dims.lxyUm)) μm, d \(text(dims.thicknessNm)) nm"
        }
        if let rt = scalingResult?.rtSourceFilePath { entry.conditions["rt"] = "\(rt) \(scalingResult?.rtChannelID ?? "")" }
        let confirmations = plan.concerns.map { "\($0) (confirmed by the user)" }
        if !confirmations.isEmpty { entry.conditions["confirmed"] = confirmations.joined(separator: "; ") }
        return SampleResultCandidate(
            metricName: metric.displayName, value: entry.value, unit: entry.canonicalUnit,
            sourceSampleKey: entry.sampleKey, sourceBatchID: plan.sweeps.first?.sampleMetadata?["batchID"] ?? "",
            inputSummary: "\(plan.sweeps.count) sweep(s), device \(plan.device ?? "unknown"), \(shownHarmonic)ω",
            conditions: entry.conditions, origin: .computed, runToken: standardRun.scalingRunToken, overrideRevision: nil,
            sources: sources, confirmations: confirmations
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
}

extension ThreeOmegaWorkspaceStore: SampleResultAssignmentHost {}

extension ThreeOmegaWorkspaceStore {
    var candidateEpoch: Int { standardRun.candidateEpoch }
}
