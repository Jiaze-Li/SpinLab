import Foundation

@MainActor
extension ThreeOmegaWorkspaceStore: WorkbenchSaveCoordinating {

    // MARK: - Persist to Library

    func persistToLibrary(onComplete: (() -> Void)? = nil) {
        guard let png = activeChartPNG else {
            saveMessage = "No chart to save. Run analysis first."
            return
        }
        guard let payload = activeChartManifestPayload else {
            saveMessage = "No manifest payload available for the active tab."
            return
        }
        let unattributed = hasUnattributedScalingFit
        executeSave(
            input: SaveActiveChartInput(
                png: png,
                payload: payload,
                sampleKeys: activeChartSampleKeys,
                libraryRootPath: lastLibraryRootPath,
                metrics: buildActiveChartMetrics()
            ),
            onComplete: { [weak self] in
                if unattributed, let self, case .success = self.persistenceOutcome {
                    self.saveMessage = "Chart saved. α/β not recorded for a fit that combines several samples."
                }
                onComplete?()
            }
        )
    }
}
