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
    var shownHarmonic: Int { ingestionResult?.fieldSweeps.first { $0.standardInput != nil }?.standardInput?.harmonic ?? analyzedHarmonic }

    /// Devices among the standard sweeps (nil = a sweep names no readable device).
    var standardDevices: [String?] { ThreeOmegaStandardScalingPlan.devices(of: ingestionResult?.fieldSweeps ?? []) }

    /// What α/β can be derived from now; nil when the run read no standard Dataset.
    var standardPlan: ThreeOmegaStandardScalingPlan? {
        guard let result = ingestionResult, hasStandardSweeps else { return nil }
        return ThreeOmegaStandardScalingPlan.make(
            sweeps: result.fieldSweeps, requestedDevice: scalingDeviceKey, harmonic: shownHarmonic,
            geometryBySample: standardGeometryBySample, geometryErrors: standardGeometryErrors,
            rt: result.rtResult, rtSampleUID: cachedRTResult?.standardInput?.sampleUID
        )
    }

    // MARK: - After a run: dimensions and RT

    /// Reads each Sample's device table and binds the RT curve by default, then recomputes α/β.
    func prepareStandardInputs() {
        guard hasStandardSweeps, let result = ingestionResult else {
            standardGeometryBySample = [:]; standardGeometryErrors = [:]; standardNotice = nil
            return
        }
        let root = lastLibraryRootPath
        let uids = Set(result.fieldSweeps.compactMap { $0.standardInput?.sampleUID })
        let revision = _analysisRevision
        standardInputsTask?.cancel()
        standardInputsTask = Task { [weak self] in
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
            self.standardGeometryBySample = loaded.0
            self.standardGeometryErrors = loaded.1
            self.bindDefaultRTIfNeeded()
            self.refreshTransportDerivedPlots(reason: "standard inputs read")
        }
    }

    /// Default RT: the Sample's own RT Dataset of the same device when there is exactly one. Zero or several
    /// are never guessed: the user picks (any RT of this Sample, including another device's).
    private func bindDefaultRTIfNeeded() {
        guard selectedRTHit == nil, cachedRTResult == nil, !isAnalyzingRT, let plan = standardPlan,
              let uid = plan.sweeps.first?.standardInput?.sampleUID else { return }
        let device = plan.device
        let root = URL(fileURLWithPath: lastLibraryRootPath, isDirectory: true)
        if let restored = restoredRTBinding {
            // A stored Plot declared this RT curve: use it, with no reminder (the Plot keeps the choice).
            restoredRTBinding = nil
            if let catalog = try? LibraryAssetService(libraryStore: LibraryStore()).listMeasurementCatalog(rootURL: root),
               let entry = catalog.datasets.first(where: { $0.datasetID == restored.datasetID && $0.sampleUID == uid }),
               let registration = WorkbenchV2InputRegistry.registration(for: entry) {
                var hit = SearchWorkflowMeasurementsUseCase.standardHit(entry: entry, registration: registration, displayName: "RT")
                hit.channels = [restored.channelID]
                selectRTHit(hit)
                return
            }
            standardNotice = "The RT curve this Plot used is no longer available; choose one under Auxiliary Input."
        }
        guard !lastLibraryRootPath.isEmpty, let catalog = try? LibraryAssetService(libraryStore: LibraryStore()).listMeasurementCatalog(rootURL: root) else {
            standardNotice = "RT: the Library's measurements could not be listed; choose an RT under Auxiliary Input."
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
            standardNotice = same.isEmpty
                ? "No RT of this Sample is recorded for device \(name) (\(rtEntries.count) RT file(s) for other devices). Choose one under Auxiliary Input."
                : "\(same.count) RT files of this Sample match device \(name). Choose one under Auxiliary Input."
            return
        }
        standardNotice = nil
        selectRTHit(SearchWorkflowMeasurementsUseCase.standardHit(entry: entry, registration: registration, displayName: "RT"))
    }

    /// Chooses which device's sweeps α/β is fitted on (each device has its own dimensions and RT).
    func selectScalingDevice(_ device: String?) {
        scalingDeviceKey = device
        selectedRTHit = nil
        cachedRTResult = nil
        ingestionResult?.rtResult = nil
        standardNotice = nil
        bindDefaultRTIfNeeded()
        refreshTransportDerivedPlots(reason: "scaling device changed")
    }

    // MARK: - Dimensions typed in the Workbench go to the Sample's table (the same data the Library shows)

    /// Writes one dimension of the plan's device into the Sample's table: the device row's own value (an override of
    /// the default). `nil` removes the override so the Sample default applies again.
    func setDeviceDimension(_ field: DeviceDimensionField, to value: Double?) {
        guard let plan = standardPlan, let uid = plan.sweeps.first?.standardInput?.sampleUID,
              let dataset = plan.sweeps.first?.standardInput, let name = plan.device,
              let key = SampleDeviceKey(conditionText: name) else {
            geometryEditMessage = "Dimensions can be set once the sweeps name a device of one Sample."
            return
        }
        if let value, !(value.isFinite && value > 0) { geometryEditMessage = "A dimension must be a positive number."; return }
        guard !lastLibraryRootPath.isEmpty else { return }
        let root = URL(fileURLWithPath: lastLibraryRootPath, isDirectory: true)
        let service = LibraryResultService(libraryStore: LibraryStore())
        do {
            let sample = try service.resolveV2AssignmentTarget(sampleUID: uid, datasetID: dataset.datasetID, datasetRevision: dataset.revision, rootURL: root)
            var table = sample.deviceGeometry ?? SampleDeviceGeometry()
            if let index = table.devices.firstIndex(where: { $0.key == table.row(for: key)?.key }) {
                switch field {
                case .lxx: table.devices[index].lxxUm = value
                case .lxy: table.devices[index].lxyUm = value
                case .thickness: table.devices[index].thicknessNm = value
                }
            } else if let value {
                var row = SampleDeviceGeometry.Device(angleDeg: key.angleDeg, number: key.number)
                switch field {
                case .lxx: row.lxxUm = value
                case .lxy: row.lxyUm = value
                case .thickness: row.thicknessNm = value
                }
                table.devices.append(row)
            }
            try service.setDeviceGeometry(table, expected: sample.deviceGeometry, sample: sample, rootURL: root)
            geometryEditMessage = nil
            standardGeometryBySample.updateValue(table.isEmpty ? nil : table, forKey: uid)
            standardGeometryErrors[uid] = nil
            candidateEpoch &+= 1
            refreshTransportDerivedPlots(reason: "device dimensions edited")
        } catch {
            geometryEditMessage = error.localizedDescription
        }
    }

    // MARK: - α/β offered for a Sample Result (written only after the user confirms, through the Result service)

    /// The value of one metric of one fit range of the current Scaling Law, or why there is none.
    func resultCandidate(segment: ThreeOmegaScalingSegment, metric: ThreeOmegaResultMetric) -> SampleResultCandidate? {
        guard let plan = standardPlan, plan.isReady, !isAnalyzing, !isRefreshingTransportDerivedPlots,
              scalingResult?.segments.contains(where: { $0.id == segment.id }) == true,
              let input = plan.sweeps.first?.standardInput else { return nil }
        let entries = scalingMetrics(for: segment, standard: plan)
        guard let entry = entries.first(where: { $0.metric == metric.entryName }), entry.value.isFinite else { return nil }
        return SampleResultCandidate(
            metricName: metric.displayName, value: entry.value, unit: entry.canonicalUnit,
            sourceSampleKey: entry.sampleKey, sourceBatchID: plan.sweeps.first?.sampleMetadata?["batchID"] ?? "",
            inputSummary: "\(plan.sweeps.count) sweep(s), device \(plan.device ?? "unknown"), \(shownHarmonic)ω",
            conditions: entry.conditions, origin: .computed, runToken: scalingRunToken, overrideRevision: nil,
            sourceSampleUID: input.sampleUID, sourceDatasetID: input.datasetID, sourceDatasetRevision: input.revision
        )
    }

    func isCurrent(_ candidate: SampleResultCandidate) -> Bool {
        guard candidate.runToken == scalingRunToken, let segment = scalingResult?.segments.first(where: { seg in
            Self.rangeText(seg) == candidate.conditions["range"]
        }), let metric = ThreeOmegaResultMetric.allCases.first(where: { $0.displayName == candidate.metricName }) else { return false }
        return resultCandidate(segment: segment, metric: metric) == candidate
    }

    func noteResultAssigned(metricName: String, definitionLabel: String, value: Double) {
        resultAssignmentMessage = "\(metricName) written to \(definitionLabel): \(String(format: "%.10g", value))"
    }
}

enum DeviceDimensionField: Sendable { case lxx, lxy, thickness }

enum ThreeOmegaResultMetric: CaseIterable, Sendable {
    case alpha, beta
    var displayName: String { self == .alpha ? "α" : "β" }
    var entryName: String { self == .alpha ? "alpha" : "beta" }
}

extension ThreeOmegaWorkspaceStore: SampleResultAssignmentHost {}
