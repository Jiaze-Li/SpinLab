// Test-only trigger that redraws both 3ω field-sweep tabs together. The app redraws the active tab
// (or all tabs on pack restore) through the same `renderThreeOmegaTab` this calls (unused-code rule
// 6a: code only tests call is not product code).
import Foundation
@testable import SpinLabApp

extension ThreeOmegaWorkspaceStore {
    /// Renders both field-sweep tabs at once from the current ingestion and display state.
    @discardableResult
    func rerenderFieldSweepTabs() -> Task<Void, Never>? {
        guard let ingestion = ingestionResult else { return nil }
        let capturedGrid       = tabs.showPlotGrid
        let capturedRenderMode = tabs.seriesRenderMode
        let capturedStyleOverrides = tabs.chartStyleOverrides
        let capturedAnchor     = tabs.legendAnchor
        let capturedMinGap     = minGapFraction
        let capturedTemplate   = titleTemplate
        let capturedTokens     = _titleTokens
        let capturedFieldSweepSeriesOrder = fieldSweepSeriesOrder
        let capturedState1     = tabs.displayStateSnapshot(for: .fieldSweep1omega)
        let capturedState3     = tabs.displayStateSnapshot(for: .fieldSweep3omega)
        let capturedGlobalPlotDefaults = globalPlotDefaults
        let capturedWorkflowID = workflowID
        let globalSettings = ThreeOmegaRendererGlobalSettings(
            workflowID: capturedWorkflowID,
            showGrid: capturedGrid,
            seriesRenderMode: capturedRenderMode,
            chartStyleOverrides: capturedStyleOverrides,
            globalPlotDefaults: capturedGlobalPlotDefaults,
            legendAnchor: capturedAnchor,
            minGapFraction: capturedMinGap,
            titleTemplate: capturedTemplate,
            titleTokens: capturedTokens
        )

        return Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let tabSnapshot1 = capturedState1.with(seriesOrder: capturedFieldSweepSeriesOrder)
            let tabSnapshot3 = capturedState3.with(seriesOrder: capturedFieldSweepSeriesOrder)
            let result1 = await self.renderThreeOmegaTab(
                .fieldSweep1omega,
                ingestion: ingestion,
                scalingResult: nil,
                fieldSweepSeriesOrder: capturedFieldSweepSeriesOrder,
                globalSettings: globalSettings,
                tabSnapshot: tabSnapshot1
            )
            let result3 = await self.renderThreeOmegaTab(
                .fieldSweep3omega,
                ingestion: ingestion,
                scalingResult: nil,
                fieldSweepSeriesOrder: capturedFieldSweepSeriesOrder,
                globalSettings: globalSettings,
                tabSnapshot: tabSnapshot3
            )

            await MainActor.run { [weak self] in
                guard let self else { return }
                for warning in result1.warnings + result3.warnings {
                    self.appendWarning(source: "Render", message: warning)
                }
            }
        }
    }
}
