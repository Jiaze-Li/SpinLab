import Foundation
import SpinLabCore
import SpinLabDomain

// Each area's store knows only its own state; App maps it into the app-wide snapshot.

@MainActor extension InboxFeatureStore {
    func captureInteraction(into snapshot: inout SpinLabInteractionSnapshot) {
        snapshot.selectedPendingImportID = selectedPendingImportID
    }
}

@MainActor extension LibraryFeatureStore {
    func captureInteraction(into snapshot: inout SpinLabInteractionSnapshot) {
        snapshot.libraryActiveSelectionSource = libraryActiveSelectionSource
        snapshot.librarySelectedPrefix = librarySelectedPrefix
        snapshot.librarySelectedBatchId = librarySelectedBatchId
        snapshot.librarySelectedSampleId = librarySelectedSampleId
        snapshot.libraryBrowserSelectedPrefix = libraryBrowserSelectedPrefix
        snapshot.libraryBrowserSelectedBatchId = libraryBrowserSelectedBatchId
        snapshot.libraryBrowserSelectedSampleId = libraryBrowserSelectedSampleId
    }
}

@MainActor extension WorkbenchFeatureStore {
    func captureInteraction(into snapshot: inout SpinLabInteractionSnapshot) {
        snapshot.selectedArchivedRecordID = selectedArchivedRecordID
        snapshot.workbenchResultDraft = workbenchResultDraft
        // AHE and RT have a single tab, so there is nothing to remember for them.
        snapshot.workbenchActiveTabs = [
            WorkflowKey.iv.rawValue: ivWorkspace.tabs.persistedActiveTabID,
            WorkflowKey.threeOmega.rawValue: threeOmegaWorkspace.tabs.persistedActiveTabID,
            WorkflowKey.xyRotation.rawValue: xyRotationWorkspace.tabs.persistedActiveTabID
        ]
        let geo = threeOmegaWorkspace.geometry
        snapshot.threeOmegaGeometryLxx = geo.lxx > 0 ? geo.lxx : nil
        snapshot.threeOmegaGeometryLxy = geo.lxy > 0 ? geo.lxy : nil
        snapshot.threeOmegaGeometryDNm = geo.dNm > 0 ? geo.dNm : nil
        snapshot.threeOmegaV3Method = threeOmegaWorkspace.v3Method.rawValue
        snapshot.threeOmegaTitleTemplate = threeOmegaWorkspace.titleTemplate
        snapshot.threeOmegaMinGapFraction = threeOmegaWorkspace.minGapFraction
        let persistedDisplayUnits = threeOmegaWorkspace.persistedDisplayUnits()
        snapshot.threeOmegaDisplayUnits = persistedDisplayUnits.isEmpty ? nil : persistedDisplayUnits
        snapshot.threeOmegaRTSidecarPath = threeOmegaWorkspace.selectedRTHit?.sidecarPath
            ?? threeOmegaWorkspace.pendingRTSidecarPath
        snapshot.threeOmegaFitRanges = threeOmegaWorkspace.fitRanges
        snapshot.threeOmegaPlotLegendPoints = nil   // decode-only; see workbenchPlotLegendPoints
        snapshot.aheTitleTemplate = aheWorkspace.titleTemplate
        snapshot.aheMinGapFraction = aheWorkspace.minGapFraction
        // XY Rotation
        snapshot.xyRotationPhiOffsets = xyRotationWorkspace.phiOffsetOverrides.isEmpty
            ? nil : xyRotationWorkspace.phiOffsetOverrides
        snapshot.xyRotationActiveTab = nil   // decode-only; see workbenchActiveTabs
        snapshot.xyRotationTitleTemplate = xyRotationWorkspace.titleTemplate
        snapshot.xyRotationStackOffset = nil   // decode-only marker; never written
        snapshot.xyRotationMinGapFraction = xyRotationWorkspace.minGapFraction
        snapshot.xyRotationCenterBaseline = xyRotationWorkspace.centerBaseline
        snapshot.xyRotationLinearDetrend = xyRotationWorkspace.linearDetrend
        snapshot.xyRotationPlotLegendPoints = nil   // decode-only; see workbenchPlotLegendPoints
        snapshot.workbenchPlotLegendPoints = captureLegendPoints()
        // IV workspace plot controls.
        snapshot.ivTitleTemplate = ivWorkspace.titleTemplate
        snapshot.ivMinGapFraction = ivWorkspace.minGapFraction
        // RT workspace plot controls.
        snapshot.rtTitleTemplate = rtWorkspace.titleTemplate
        snapshot.rtMinGapFraction = rtWorkspace.minGapFraction
        snapshot.aheSeriesRenderMode = aheWorkspace.tabs.seriesRenderMode
        snapshot.ivSeriesRenderMode = ivWorkspace.tabs.seriesRenderMode
        snapshot.threeOmegaSeriesRenderMode = threeOmegaWorkspace.tabs.seriesRenderMode
        snapshot.xyRotationSeriesRenderMode = xyRotationWorkspace.tabs.seriesRenderMode
        snapshot.rtSeriesRenderMode = rtWorkspace.tabs.seriesRenderMode
        snapshot.workbenchSeriesRenderMode = nil

        snapshot.workbenchPlotDefaults = globalPlotDefaults

        snapshot.workbenchLocalStyleOverrides = Dictionary(uniqueKeysWithValues: localStyleStores.compactMap { key, store in
            let local = WorkbenchChartStyle.splitGlobalPlotDefaults(from: store.chartStyleOverrides).local
            return local.isEmpty ? nil : (key.rawValue, local)
        })
        snapshot.workbenchChartStyleOverrides = nil   // decode-only; see workbenchLocalStyleOverrides
    }
}
