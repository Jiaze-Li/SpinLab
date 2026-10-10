import Foundation

@MainActor
extension ThreeOmegaWorkspaceStore {

    func updateScalingAngleCoefficient(_ kind: ThreeOmegaScalingCoefficientKind) {
        guard scalingAngleCoefficient != kind else { return }
        scalingAngleCoefficient = kind
        _refreshScalingVsAngleResult()
        _refreshManifestPayloads()
        rerenderForStyleChange()
    }

    /// Sets the plot-wide default extraction method. Existing explicit
    /// per-angle selections are never silently rewritten — the UI may
    /// indicate that a persisted selection now diverges from the new default.
    func updateScalingAngleDefaultMethod(_ method: String) {
        guard scalingAngleDefaultMethod != method else { return }
        scalingAngleDefaultMethod = method
        _refreshScalingVsAngleResult()
        _refreshManifestPayloads()
        rerenderForStyleChange()
    }

    /// Sets the plot-wide default fitting temperature range. `nil` clears the
    /// range constraint (method-only matching). Existing explicit per-angle
    /// selections are never silently rewritten.
    func updateScalingAngleDefaultFitRange(_ fitRange: String?) {
        guard scalingAngleDefaultFitRange != fitRange else { return }
        scalingAngleDefaultFitRange = fitRange
        _refreshScalingVsAngleResult()
        _refreshManifestPayloads()
        rerenderForStyleChange()
    }

    /// Attempts to select `candidateRunID` (a `ThreeOmegaScalingRun.id`) as the
    /// plotted run for `angleKey`. A run matching the current defaults is
    /// applied immediately; a run that differs in method and/or fit range is
    /// staged in `pendingScalingAngleOverride` for explicit user approval
    /// (`confirmPendingScalingAngleOverride` / `cancelPendingScalingAngleOverride`)
    /// before it can participate in the plot.
    func selectScalingAngleRun(angleKey: String, candidateRunID: String) {
        guard let candidates = scalingAngleSelectionResult?.candidatesByAngleKey[angleKey],
              let candidate = candidates.first(where: { $0.run.id == candidateRunID }) else { return }
        if candidate.matchesDefaults {
            _applyScalingAngleSelection(angleKey: angleKey, candidate: candidate, isOverride: false)
        } else {
            pendingScalingAngleOverride = (angleKey: angleKey, candidate: candidate)
        }
    }

    /// Approves the staged override candidate: it becomes the selected run for
    /// its angle, visibly marked as an override, and is persisted so the user
    /// is never re-prompted for the same already-approved selection.
    func confirmPendingScalingAngleOverride() {
        guard let pending = pendingScalingAngleOverride else { return }
        _applyScalingAngleSelection(angleKey: pending.angleKey, candidate: pending.candidate, isOverride: true)
        pendingScalingAngleOverride = nil
    }

    func cancelPendingScalingAngleOverride() {
        pendingScalingAngleOverride = nil
    }

    /// Clears an angle's explicit selection. The angle keeps requiring an
    /// explicit choice afterward (never silently re-populated by the
    /// default-match auto-preselect rule) since a human decision already
    /// happened for it once.
    func clearScalingAngleSelection(angleKey: String) {
        guard scalingAngleSelections[angleKey] != nil else { return }
        scalingAngleSelections.removeValue(forKey: angleKey)
        scalingAngleForceExplicitKeys.insert(angleKey)
        _refreshScalingVsAngleResult()
        _refreshManifestPayloads()
        rerenderForStyleChange()
    }

    private func _applyScalingAngleSelection(
        angleKey: String,
        candidate: ThreeOmegaScalingAngleCandidate,
        isOverride: Bool
    ) {
        scalingAngleSelections[angleKey] = ThreeOmegaScalingAngleSelection(
            runID: candidate.run.runID,
            device: candidate.run.device,
            method: candidate.run.method,
            fitRange: candidate.run.fitRange,
            isOverride: isOverride
        )
        scalingAngleForceExplicitKeys.remove(angleKey)
        _refreshScalingVsAngleResult()
        _refreshManifestPayloads()
        rerenderForStyleChange()
    }

    /// Deterministic identity string for the current per-angle selection,
    /// used only as a chart-identity discriminator (semanticParams / manifest cache).
    var scalingAngleCandidateIdentityString: String {
        scalingAngleSelections
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.runID)|\($0.value.device)|\($0.value.method)|\($0.value.fitRange)" }
            .joined(separator: ";")
    }

    /// Rebuilds the Scaling vs Angle plot from the shared Library run catalog
    /// (never raw `store.records` directly) plus the explicit per-angle
    /// selection state. This is the ONLY place the plot's data is produced —
    /// Scaling vs Angle never mixes in unsaved/in-memory scaling results, and
    /// never averages, folds, or cross-stitches runs.
    func _refreshScalingVsAngleResult() {
        var allRecords: [WorkbenchMetricRecord] = []

        let rootPath = lastLibraryRootPath
        let keys = cachedSampleKeys
        if !rootPath.isEmpty && !keys.isEmpty {
            let resolver = LibraryPathResolver(libraryRootURL: URL(fileURLWithPath: rootPath))
            let loader = LoadMeasurementDataUseCase(pathResolver: resolver)
            for key in keys {
                if let store = loader.execute(sampleKey: key) {
                    allRecords.append(contentsOf: store.records)
                }
            }
        }

        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: allRecords)
        let resolution = ResolveThreeOmegaScalingVsAngleSelectionUseCase().execute(
            catalog: catalog,
            defaultMethod: scalingAngleDefaultMethod,
            defaultFitRange: scalingAngleDefaultFitRange,
            selections: scalingAngleSelections,
            forceExplicitAngleKeys: scalingAngleForceExplicitKeys
        )
        self.scalingAngleSelectionResult = resolution

        // A persisted selection whose run no longer resolves (deleted) is
        // invalidated, never substituted: drop it and require an explicit
        // re-choice going forward — it must not silently reappear via the
        // "single default match" auto-preselect rule either.
        for key in resolution.missingSelectionAngleKeys {
            scalingAngleSelections.removeValue(forKey: key)
            scalingAngleForceExplicitKeys.insert(key)
        }

        let points: [ThreeOmegaScalingAnglePoint] = resolution.points.map { p in
            ThreeOmegaScalingAnglePoint(
                id: p.run.id,
                sourceID: p.run.runID,
                sampleKey: p.run.sampleKey,
                device: p.run.device,
                angleDeg: p.angleDeg,
                alpha: p.run.alpha,
                beta: p.run.beta,
                rSquared: p.run.rSquared,
                method: p.run.method,
                fitRange: p.run.fitRange,
                generatedAt: p.run.generatedAt,
                candidateID: p.run.id,
                isOverride: p.isOverride
            )
        }

        var ambiguous: [String: [String]] = [:]
        for (key, candidates) in resolution.candidatesByAngleKey {
            ambiguous[key] = candidates.map(\.run.id).sorted()
        }
        let availableCandidates = Set(ambiguous.values.flatMap { $0 }).sorted()

        self.scalingVsAngleResult = ThreeOmegaScalingVsAngleResult(
            points: points,
            warnings: resolution.warnings,
            availableMethods: ThreeOmegaScalingVsAngleResult.applicableMethods,
            availableFitRanges: Array(Set(catalog.runs.map(\.fitRange))).sorted(),
            availableCandidates: availableCandidates,
            selectedCoefficient: scalingAngleCoefficient,
            selectedMethod: scalingAngleDefaultMethod,
            selectedFitRange: scalingAngleDefaultFitRange,
            selectedCandidate: nil,
            ambiguousAnglesByKey: ambiguous,
            candidateSelections: [:]
        )
    }
}
