import Foundation

@MainActor
extension ThreeOmegaWorkspaceStore: WorkbenchSaveCoordinating {

    // MARK: - Persist to Library

    func persistToLibrary(onComplete: (() -> Void)? = nil) {
        guard !hasStandardSweeps else {
            // A standard Library stores a plot with its Dataset identities and a result only after the user confirms it.
            saveMessage = "Save plots with Save Plot (field-sweep tabs); write α/β with “Write to Sample Result…” in the Scaling Law tab."
            return
        }
        guard let png = activeChartPNG else {
            saveMessage = "No chart to save. Run analysis first."
            return
        }
        guard let payload = activeChartManifestPayload else {
            saveMessage = "No manifest payload available for the active tab."
            return
        }
        // Captured now: an answer given later saves exactly what was on screen when Save was pressed.
        let chart = (png: png, payload: payload, sampleKeys: activeChartSampleKeys, root: lastLibraryRootPath)
        let fitted = scalingResult
        let destination = _targetDescription()
        let save: @MainActor ([PendingMetricEntry], String?) -> Void = { [weak self] metrics, unrecorded in
            guard let self else { return }
            guard self.scalingResult == fitted else {
                self.saveMessage = "Not saved: the analysis changed. Press Save again."
                return
            }
            var sampleKeys = chart.sampleKeys
            // The chosen sample need not own any input file; the chart is filed with it too.
            if let target = metrics.first?.sampleKey, !sampleKeys.contains(target) { sampleKeys.append(target) }
            let input = SaveActiveChartInput(
                png: chart.png, payload: chart.payload, sampleKeys: sampleKeys,
                libraryRootPath: chart.root, metrics: metrics)
            self.executeSave(input: input, onComplete: { [weak self] in
                if let self, case .success = self.persistenceOutcome {
                    if let unrecorded {
                        self.saveMessage = "Chart saved. α/β not recorded: \(unrecorded)."
                    } else if !metrics.isEmpty {
                        self.saveMessage = "Chart saved. α/β recorded to \(destination)."
                    }
                }
                onComplete?()
            })
        }
        let confirmThenSave: @MainActor ([PendingMetricEntry]) -> Void = { [weak self] metrics in
            guard let self else { return }
            guard let message = self._replacementMessage(for: metrics) else {
                save(metrics, nil)
                return
            }
            self.pendingSaveQuestion = ThreeOmegaSaveQuestion(
                title: "Replace α/β?", message: message,
                choices: [.init(title: "Replace", isDestructive: true) { save(metrics, nil) }])
        }

        let reason = unrecordedScalingFitReason
        let segments = fitted?.segments ?? []
        guard tabs.activeTab == .scaling, reason == nil, segments.count > 1 else {
            let metrics = buildActiveChartMetrics()
            if metrics.isEmpty { save([], reason) } else { confirmThenSave(metrics) }
            return
        }
        let choices = segments.map { segment in
            let metrics = scalingMetrics(for: segment)
            let values = metrics.prefix(2).map { String(format: "%g", $0.value) }
            return ThreeOmegaSaveQuestion.Choice(
                title: "\(Self.rangeText(segment)):  α \(values[0]),  β \(values[1])"
            ) { confirmThenSave(metrics) }
        }
        pendingSaveQuestion = ThreeOmegaSaveQuestion(
            title: "Which fit range gives α/β?",
            message: "\(destination) keeps one α/β. The saved chart still shows every fit range.",
            choices: choices + [.init(title: "Save chart only") { save([], "chart only was chosen") }])
    }

    private func _targetDescription() -> String {
        let sample = scalingTargetOptions.first { $0.key == scalingTargetSampleKey }?.title ?? scalingTargetSampleKey
        let device = scalingTargetDevice.trimmingCharacters(in: .whitespacesAndNewlines)
        return device.isEmpty ? "\(sample) (no device)" : "\(sample) · \(device)"
    }

    /// Nil when the chosen sample and device has no α/β yet.
    private func _replacementMessage(for metrics: [PendingMetricEntry]) -> String? {
        guard let first = metrics.first, !lastLibraryRootPath.isEmpty else { return nil }
        let layout = LibraryArtifactLayout(pathResolver: LibraryPathResolver(libraryRootURL: URL(filePath: lastLibraryRootPath)))
        guard let existing = LibraryMeasurementDataStore(layout: layout).loadFailSoft(sampleKey: first.sampleKey) else { return nil }
        let current = Set(existing.latestIndex.values.map(\.recordID))
        let device = WorkbenchMeasurementDataStore.deviceKey(first.conditions)
        let lines = [("α", "alpha"), ("β", "beta")].compactMap { symbol, metric -> String? in
            guard let old = existing.records.last(where: {
                current.contains($0.recordID) && $0.workflowID == workflowID && $0.metric == metric
                    && WorkbenchMeasurementDataStore.deviceKey($0.conditions) == device
            }), let new = metrics.first(where: { $0.metric == metric }) else { return nil }
            return "\(symbol): \(String(format: "%g", old.value)) → \(String(format: "%g", new.value))"
        }
        guard !lines.isEmpty else { return nil }
        return "\(_targetDescription()) already has a result.\n" + lines.joined(separator: "\n")
    }
}
