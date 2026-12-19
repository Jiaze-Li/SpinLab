import Foundation
import SpinLabDomain

/// Workbench side of `XYCurvesPlotCodec`: encoding plot series, decoding them back and redrawing.
extension XYCurvesPlotCodec {
    typealias StoredRenderer = @MainActor (StoredPlot, [String: String]) throws -> WorkbenchRenderPipeline.Output
    /// Workflows that draw their stored Plots register here (by workflow id), so shared code does not name a workflow.
    @MainActor static var storedRenderers: [String: StoredRenderer] = [:]

    struct StoredPlot {
        let manifest: Manifest
        let series: [WorkbenchPlotSeries]
        let png: Data
    }

    static func encode(
        series: [WorkbenchPlotSeries], bindings: [CurveBinding], inputs: [PlotInputRef], sampleUIDsByDataset: [String: String],
        png: Data, title: String, resolvedTitle: String, xAxisLabel: String, yAxisLabel: String,
        science: ScienceParameters, display: TabRenderState, showPlotGrid: Bool, legendAnchor: String,
        chartStyleOverrides: [String: String], globalPlotDefaults: [String: String],
        workflowID: String, workflowLabel: String, channelSummary: String, savedAt: Date, appVersion: String
    ) throws -> StandardizedDatasetContent {
        guard !series.isEmpty, series.count == bindings.count else {
            throw CodecError.invalidCurves("the curves and their inputs do not match")
        }
        var blob = Data()
        var curves: [Curve] = []
        for (curve, binding) in zip(series, bindings) {
            guard curve.x.count == curve.y.count, !curve.x.isEmpty else {
                throw CodecError.invalidCurves("curve '\(curve.label)' has no paired points")
            }
            for value in curve.x + curve.y {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { blob.append(contentsOf: $0) }
            }
            curves.append(Curve(
                identityKey: binding.identityKey, label: curve.label, sampleKey: curve.sampleID ?? "",
                sampleUID: binding.sampleUID, datasetID: binding.datasetID, channelID: binding.channelID,
                pointCount: curve.x.count, metadata: curve.metadata
            ))
        }
        let sortedInputs = inputs.sorted { ($0.datasetID, $0.channelID) < ($1.datasetID, $1.channelID) }
        let manifest = Manifest(
            schemaVersion: schemaVersion, format: format, title: title, resolvedTitle: resolvedTitle,
            savedAt: savedAt, appVersion: appVersion, workflowID: workflowID, workflowLabel: workflowLabel,
            xAxisLabel: xAxisLabel, yAxisLabel: yAxisLabel, channelSummary: channelSummary,
            inputs: sortedInputs.map {
                Input(datasetID: $0.datasetID, datasetRevision: $0.revision, channelID: $0.channelID,
                      sampleUID: sampleUIDsByDataset[$0.datasetID] ?? "")
            },
            sampleUIDs: Array(Set(sampleUIDsByDataset.values)).sorted(), curves: curves, science: science,
            display: display, showPlotGrid: showPlotGrid, legendAnchor: legendAnchor,
            chartStyleOverrides: chartStyleOverrides, globalPlotDefaults: globalPlotDefaults,
            curvesSHA256: AssetHashing.sha256Hex(blob), curvesByteLength: blob.count,
            legendAutoPlaced: legendAnchor.isEmpty && display.legendPoint == nil
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return StandardizedDatasetContent(format: format, files: [
            StandardizedFile(name: pngName, data: png),
            StandardizedFile(name: curvesName, data: blob),
            StandardizedFile(name: manifestName, data: try encoder.encode(manifest)),
        ])
    }

    static func decode(files: [String: Data]) throws -> StoredPlot {
        guard let manifestData = files[manifestName] else { throw CodecError.missingFile(manifestName) }
        guard let blob = files[curvesName] else { throw CodecError.missingFile(curvesName) }
        guard let png = files[pngName] else { throw CodecError.missingFile(pngName) }
        let manifest = try decodeManifest(manifestData)
        let expected = manifest.curves.reduce(0) { $0 + $1.pointCount * 16 }
        guard blob.count == manifest.curvesByteLength, blob.count == expected,
              AssetHashing.sha256Hex(blob) == manifest.curvesSHA256 else { throw CodecError.curvesMismatch }
        var series: [WorkbenchPlotSeries] = []
        var offset = 0
        blob.withUnsafeBytes { raw in
            func read(_ count: Int) -> [Double] {
                var values: [Double] = []
                values.reserveCapacity(count)
                for _ in 0..<count {
                    let bits = raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                    values.append(Double(bitPattern: UInt64(littleEndian: bits)))
                    offset += 8
                }
                return values
            }
            for curve in manifest.curves {
                let xs = read(curve.pointCount)
                let ys = read(curve.pointCount)
                series.append(WorkbenchPlotSeries(
                    label: curve.label, x: xs, y: ys, sourceRef: curve.datasetID,
                    sampleID: curve.sampleKey.isEmpty ? nil : curve.sampleKey, metadata: curve.metadata
                ))
            }
        }
        return StoredPlot(manifest: manifest, series: series, png: png)
    }

    /// Redraws the figure from the stored curves alone (no Dataset needed): used for PDF export.
    /// Stacking offsets are re-derived from the stored gap setting; the stored values are never altered.
    @MainActor
    static func render(stored: StoredPlot, styleDefaults: [String: String]) throws -> WorkbenchRenderPipeline.Output {
        let m = stored.manifest
        if m.workflowID == RTPlotRenderer.formalWorkflowID {
            return try RTPlotRenderer.renderStored(stored, styleDefaults: styleDefaults)
        }
        if let render = Self.storedRenderers[m.workflowID] {
            return try render(stored, styleDefaults)
        }
        guard let fieldUnit = m.science.fieldUnit else { throw CodecError.unsupportedManifest("no field unit") }
        let plan = SeriesVisualPlanner.plan(
            SeriesVisualPlanningInput(
                series: stored.series, visualSeriesOrder: m.display.seriesOrder,
                hiddenSeriesKeys: m.display.hiddenSeriesKeys,
                stackingPolicy: .uniformGapVertical(gapFraction: m.science.minGapFraction)
            )
        )
        let payloads = BuildAHEPlotPayloadUseCase().payloads(plan: plan, fieldUnit: fieldUnit, title: m.resolvedTitle)
        let tabs = TabRenderManager<AHEWorkbenchTab>(defaultTab: .ahe, showPlotGrid: m.showPlotGrid)
        tabs.chartStyleOverrides = m.chartStyleOverrides
        tabs.legendAnchor = m.redrawLegendAnchor
        tabs.restoreStates([AHEWorkbenchTab.ahe.rawValue: m.display], keepTitles: true) { AHEWorkbenchTab(rawValue: $0) }
        let input = tabs.buildPipelineInput(
            payload: payloads.displayPayload,
            globalPlotDefaults: m.globalPlotDefaults.isEmpty ? styleDefaults : m.globalPlotDefaults,
            for: .ahe
        )
        return try WorkbenchRenderPipeline.render(input)
    }
}
