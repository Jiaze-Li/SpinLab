import Foundation
import SpinLabDomain

/// Workbench side of `AFMPlotCodec`: encoding a computed AFM candidate and redrawing a stored plot.
extension AFMPlotCodec {
    static func encode(
        candidate: AFMPlotComputation.Candidate, input: PlotInputRef, sampleUIDs: [String],
        title: String, displayState: HeatmapTabRenderState, savedAt: Date, appVersion: String,
        automatic: AutomaticProvenance? = nil
    ) throws -> StandardizedDatasetContent {
        let processed = candidate.processed
        var blob = Data()
        blob.reserveCapacity(processed.values.count * (processed.values.first?.count ?? 0) * 8)
        for row in processed.values {
            for value in row {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { blob.append(contentsOf: $0) }
            }
        }
        let manifest = Manifest(
            schemaVersion: 1, format: format, title: title, savedAt: savedAt, appVersion: appVersion,
            scienceMethodID: processed.scienceMethodID,
            input: .init(datasetID: input.datasetID, datasetRevision: input.revision, channelID: input.channelID),
            sampleUIDs: sampleUIDs, channelLabel: processed.displayLabel, unit: processed.unit,
            xUnit: CanonicalAFMDataset.xUnit, yUnit: CanonicalAFMDataset.yUnit,
            nX: processed.xCoordinates.count, nY: processed.yCoordinates.count,
            xCoordinates: processed.xCoordinates, yCoordinates: processed.yCoordinates,
            nonFiniteCount: processed.nonFiniteCount, warnings: processed.warnings,
            processingConfiguration: processed.configuration, displayState: displayState,
            scaleBar: candidate.display.scaleBar,
            resolvedTitle: candidate.display.displayState.titleOverride,
            matrixSHA256: AssetHashing.sha256Hex(blob), matrixByteLength: blob.count,
            origin: automatic == nil ? nil : Manifest.automaticOrigin,
            presetVersionID: automatic?.presetVersionID,
            globalPlotDefaults: automatic == nil ? nil : candidate.display.globalPlotDefaults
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

    /// Redraws the figure from a stored matrix alone (no Dataset needed): used for PDF export.
    static func render(stored: StoredPlot, styleDefaults: [String: String]) throws -> HeatmapRenderPipeline.Output {
        let m = stored.manifest
        let channel = ProcessedAFMChannel(
            sourceChannelID: m.input.channelID, values: stored.values, canonicalUnit: m.unit,
            displayLabel: m.channelLabel, configuration: m.processingConfiguration, warnings: m.warnings
        )
        let dataset = CanonicalAFMDataset(
            sourceRef: "", title: m.title, xCoordinates: m.xCoordinates, yCoordinates: m.yCoordinates, channels: [],
            sourceMetadata: .init(sourceFilePath: "", waveName: "", sourceWidth: m.nX, sourceHeight: m.nY, rawNote: "")
        )
        var display = m.displayState
        display.titleOverride = m.resolvedTitle
        let payload = try AFMHeatmapPayloadBuilder.build(
            dataset: dataset, processed: channel, options: .init(workflowID: WorkflowKey.afm.rawValue, title: m.resolvedTitle, scaleBar: m.scaleBar)
        )
        return try HeatmapRenderPipeline.render(.init(
            payload: payload, colorScaleMode: display.colorScaleMode, zDomainState: display.zDomainState,
            chartStyle: WorkbenchChartStyle.from(styleParams: m.globalPlotDefaults ?? styleDefaults), showColorbar: display.showColorbar,
            showTitle: display.showTitle, interpolationMode: display.interpolationMode,
            colorbarTickStyleOverride: .zHeightTicks(unit: m.unit)
        ))
    }
}
