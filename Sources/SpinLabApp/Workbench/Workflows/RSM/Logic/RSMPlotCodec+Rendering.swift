import Foundation
import SpinLabDomain

/// Workbench side of `RSMPlotCodec`: encoding a computed RSM candidate and redrawing a stored plot.
extension RSMPlotCodec {
    static func encode(
        candidate: RSMPlotComputation.Candidate, input: PlotInputRef, sampleUIDs: [String],
        title: String, displayState: HeatmapTabRenderState, warnings: [String],
        savedAt: Date, appVersion: String
    ) throws -> StandardizedDatasetContent {
        let grid = candidate.payload.grid
        var blob = Data()
        blob.reserveCapacity(grid.zMatrix.count * (grid.zMatrix.first?.count ?? 0) * 8)
        for row in grid.zMatrix {
            for value in row {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { blob.append(contentsOf: $0) }
            }
        }
        let manifest = Manifest(
            schemaVersion: 1, format: format, title: title, savedAt: savedAt, appVersion: appVersion,
            scienceMethodID: scienceMethodID,
            input: .init(datasetID: input.datasetID, datasetRevision: input.revision, channelID: input.channelID),
            sampleUIDs: sampleUIDs,
            view: candidate.view.rawValue,
            detectorColumnName: candidate.dataset.detectorColumnName,
            xLabel: candidate.payload.xLabel,
            yLabel: candidate.payload.yLabel,
            zLabel: candidate.payload.zLabel,
            colormapKey: candidate.payload.colormapKey ?? "rsmTurbo",
            nX: grid.xValues.count,
            nY: grid.yValues.count,
            xValues: grid.xValues,
            yValues: grid.yValues,
            warnings: warnings,
            displayState: displayState,
            resolvedTitle: candidate.payload.title,
            matrixSHA256: AssetHashing.sha256Hex(blob),
            matrixByteLength: blob.count,
            globalPlotDefaults: candidate.display.globalPlotDefaults
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return StandardizedDatasetContent(format: format, files: [
            StandardizedFile(name: pngName, data: candidate.imageData),
            StandardizedFile(name: matrixName, data: blob),
            StandardizedFile(name: manifestName, data: try encoder.encode(manifest)),
        ])
    }

    /// Redraws the figure from a stored grid alone (no Dataset needed): used for PDF export.
    static func render(stored: StoredPlot, styleDefaults: [String: String]) throws -> HeatmapRenderPipeline.Output {
        let m = stored.manifest
        let payload = HeatmapPlotPayload(
            workflowID: WorkflowKey.rsm.rawValue,
            title: m.resolvedTitle.isEmpty ? m.title : m.resolvedTitle,
            xLabel: m.xLabel,
            yLabel: m.yLabel,
            zLabel: m.zLabel,
            grid: HeatmapGrid(xValues: m.xValues, yValues: m.yValues, zMatrix: stored.zMatrix),
            colormapKey: m.colormapKey,
            aspectPolicy: .fill
        )
        let state = m.displayState
        return try HeatmapRenderPipeline.render(.init(
            payload: payload,
            colorScaleMode: state.colorScaleMode,
            zDomainState: state.zDomainState,
            chartStyle: WorkbenchChartStyle.from(styleParams: m.globalPlotDefaults ?? styleDefaults),
            showColorbar: state.showColorbar,
            showTitle: state.showTitle,
            xTickCount: state.xTickCount,
            yTickCount: state.yTickCount,
            interpolationMode: state.interpolationMode
        ))
    }
}
