import CoreGraphics
import Foundation

/// Unified render pipeline for all Workbench workflows.
///
/// Encapsulates the common sequence: display overrides → style merge → resolve options →
/// compute layout → apply series label overrides → render PNG.
///
/// Each workflow only needs to build a `WorkbenchPlotPayload` from its domain data,
/// then call `WorkbenchRenderPipeline.render(_:)` to get a PNG + layout.
enum WorkbenchRenderPipeline {

    struct Input: Sendable {
        /// Payload constructed by the workflow (raw data + initial styleParams).
        var payload: WorkbenchPlotPayload
        /// Base renderer options (canvas size, fixed axis range, etc.).
        var baseOptions: WorkbenchChartRenderer.Options = .init()
        /// Normalized legend position (nil = use anchor mode).
        var legendPoint: CGPoint?

        // ── Shell-level overrides (same for all workflows) ──────────

        /// Shared plot defaults across workflows.
        var globalPlotDefaults: [String: String] = [:]
        /// Global series render mode override.
        var seriesRenderMode: SeriesRenderMode = .line
        /// Chart style key-value overrides (font sizes, tick density, etc.).
        var chartStyleOverrides: [String: String] = [:]
        /// Per-series display label overrides keyed by series index.
        var seriesLabelOverrides: [Int: String] = [:]

        // ── Display-only overrides ──────────────────────────────────

        /// Override chart title text. Empty = use payload title.
        var titleOverride: String = ""
        /// Override x-axis display label. Empty = use payload axisMapping.xField.
        var xLabelOverride: String = ""
        /// Override y-axis display label. Empty = use payload axisMapping.yField.
        var yLabelOverride: String = ""
        /// Per-series hidden point-label indices for render-time label suppression.
        var hiddenPointLabelsBySeries: [Int: Set<Int>] = [:]
        /// Stable series keys hidden from display. Rendering/filtering is wired in a later commit.
        var hiddenSeriesKeys: [String] = []
        /// Additional styleParams patches (showGrid, legendAnchor, auxVerticalX, etc.).
        var styleParamsPatch: [String: String] = [:]
        /// Pixel density override for export at a non-default scale (nil = use baseOptions.pixelScale).
        var pixelScaleOverride: CGFloat? = nil
        /// Canonical visual series order keys.
        /// Contract: control chips and plot legend use this order top-to-bottom.
        /// Renderer-internal draw/stack order may differ and must be derived explicitly
        /// before rendering.
        var seriesOrder: [String]? = nil
        /// Per-tab axis range override. nil bounds fall back to auto-fit from data extents.
        var axisRangeOverride: AxisRangeOverride? = nil
        /// Per-tab Cartesian XY tick-count override. nil fields fall back to
        /// WorkbenchChartStyle defaults (chartStyleOverrides tickTargetX/Y or their built-in defaults).
        var tickOverride: PlotTickOverride? = nil
        /// When false, all per-series pointLabels are stripped before rendering and hit-target
        /// generation, except payloads that explicitly opt into default-visible point tags via
        /// styleParams["defaultPointTagsVisible"]. This lets a workflow keep its own scientific
        /// point annotations visible by default while still preserving the global point-tag toggle.
        var showPointTags: Bool = true
        /// Whether the chart title is drawn and reserves layout space. Default true.
        var showTitle: Bool = true
    }

    struct Output: Sendable {
        /// Rendered chart image as PNG data.
        let imageData: Data
        /// Rendered chart as vector PDF data, drawn from the same renderPayload/options/style/layout
        /// as `imageData` — not PNG-in-PDF, and not a second re-render.
        let pdfData: Data
        /// Layout with hit rects, plotRect, and rendererSize for canvas interaction.
        let layout: WorkbenchPlotLayout
        /// Full manifest-safe payload for persistence and downstream analysis.
        /// This retains the original series set and only carries non-destructive warnings.
        let manifestPayload: WorkbenchPlotPayload
        /// Display-faithful payload after visibility, stacking, labels, and overlays are resolved.
        let displayPayload: WorkbenchPlotPayload
        /// Warnings generated during the render pipeline (e.g. legend dimension ambiguity).
        let warnings: [String]
    }

    /// Executes the full render pipeline. Throws on renderer failure.
    static func render(_ input: Input) throws -> Output {
        let manifestPayload = input.payload
        var renderPayload = input.payload
        var pipelineWarnings: [String] = []

        // 1. Preserve the original payload for manifest/persistence.
        //    Render-specific mutations are applied only to renderPayload.
        let originalDisplaySeries = displayIdentitySeries(for: renderPayload)

        // 2. Apply shared plot defaults and styleParams patches.
        for (k, v) in input.globalPlotDefaults {
            renderPayload.styleParams[k] = v
        }
        for (k, v) in input.styleParamsPatch {
            renderPayload.styleParams[k] = v
        }
        if let pt = input.legendPoint {
            renderPayload.styleParams["legendX"] = "\(pt.x)"
            renderPayload.styleParams["legendY"] = "\(pt.y)"
        }

        // 3. Apply display-only overrides (title, axis labels)
        if !input.titleOverride.isEmpty { renderPayload.title = input.titleOverride }
        if !input.xLabelOverride.isEmpty { renderPayload.axisMapping.xField = input.xLabelOverride }
        if !input.yLabelOverride.isEmpty { renderPayload.axisMapping.yField = input.yLabelOverride }

        // 4. Apply render mode to unlocked series (locked series keep their own mode)
        renderPayload.series = renderPayload.series.map {
            guard !$0.renderModeLocked else { return $0 }
            var s = $0; s.renderMode = input.seriesRenderMode; return s
        }

        // 4a. Strip point tags when the feature toggle is off, except for payloads that
        // opt in via styleParams["defaultPointTagsVisible"] == "true". This is a generic
        // opt-in for workflow-owned scientific point labels intended to be visible by
        // default; the pipeline does not know which workflow set the flag.
        let hasPayloadPointLabels = renderPayload.series.contains { !$0.pointLabels.isEmpty }
        let keepDefaultPointTags = hasPayloadPointLabels
            && renderPayload.styleParams["defaultPointTagsVisible"] == "true"
        if !input.showPointTags && !keepDefaultPointTags {
            renderPayload.series = renderPayload.series.map { var s = $0; s.pointLabels = []; return s }
        }

        // 4c. Series order consistency check (v5.3.6):
        //     Reorderable payloads must carry unique series identities so order keys stay
        //     attached to stable series identity instead of render geometry.
        if renderPayload.seriesReorderable {
            let identities = WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: renderPayload.series)
            assert(Set(identities.map(\.identityKey)).count == identities.count,
                   "seriesReorderable payloads require unique series identity keys")
        }
        //     If the payload opts in to drag reordering and a seriesOrder was provided,
        //     verify the renderer already produced series in the expected order.
        //     input.seriesOrder is canonical visual (legend/chip) order; renderer-internal
        //     order only matches it when the payload does not reverse for stacking, so the
        //     check is skipped whenever reverseSeriesForLegend is set.
        if renderPayload.seriesReorderable,
           renderPayload.reverseSeriesForLegend == false,
           let expectedOrder = input.seriesOrder {
            if let warning = Self.detectSeriesOrderMismatch(renderPayload.series, expected: expectedOrder) {
                pipelineWarnings.append(warning)
            }
        }

        // 4d. Apply series visibility to the render payload only.
        //     The manifest payload remains complete for persistence and analysis.
        let visibility = applySeriesVisibility(to: renderPayload, hiddenSeriesKeys: input.hiddenSeriesKeys)
        renderPayload = visibility.payload
        if visibility.ignoredAllHidden {
            pipelineWarnings.append("series visibility ignored: all series were hidden")
        }

        // 4e. Reverse series only when the workflow needs bottom-to-top internal stacking.
        //     Legend and chip order are derived separately from the canonical visual order
        //     (input.seriesOrder), computed below from visibility.payload (pre-reversal).
        //     WARNING: do not use this reversal, or renderPayload.series order after it, to
        //     infer legend/chip order — that regression is exactly what this contract prevents.
        if renderPayload.reverseSeriesForLegend, renderPayload.series.count > 1 {
            renderPayload.series.reverse()
        }

        // 4f. Auto-resolve legend dimension from series metadata (v5.3.4).
        //     This is priority-2 of the shared LegendResolver contract (automatic tier-based
        //     resolution): when legendDimension is not pre-set and series carry metadata,
        //     LegendResolver.resolveDimension infers the distinguishing dimension and updates
        //     series labels accordingly. Priority-1 (user rename overrides) is applied later,
        //     at step 9, after layout has measured against these auto-resolved labels — see
        //     LegendResolver's "Pipeline-staged helpers" doc comment for why the two rules run
        //     at different points instead of one combined call.
        pipelineWarnings.append(contentsOf: Self.applyLegendDimensionResolution(to: &renderPayload))

        // 4g. Temperature-varying figures use the blue-to-red gradient and right-end curve labels
        //     instead of a legend box (specs/05_PLOT_RULES.md#combined-figures).
        if let tempColors = PlotColorPalette.resolveTemperatureStyling(
            for: renderPayload.series,
            legendDimension: renderPayload.legendDimension
        ) {
            for (index, hex) in tempColors where renderPayload.series[index].colorHex == nil {
                renderPayload.series[index].colorHex = hex
            }
            if renderPayload.styleParams["curveEndLabels"] == nil, input.legendPoint == nil {
                renderPayload.styleParams["curveEndLabels"] = "true"
            }
        }

        // 5. Merge chart style overrides into styleParams
        for (k, v) in input.chartStyleOverrides {
            renderPayload.styleParams[k] = v
        }

        // 6. Parse unified chart style
        var chartStyle = WorkbenchChartStyle.from(styleParams: renderPayload.styleParams)

        // 6a-pre. Apply per-tab tick-count override on top of styleParams-derived tick targets.
        // An explicit tick-count override is a more specific request than a payload-baked
        // fixed step and must take priority, or resolvedXTicks/niceTicks would keep honoring
        // the fixed step and the override would have no visible effect.
        if let x = input.tickOverride?.x {
            chartStyle.tickTargetX = PlotTickConfiguration.clamp(x)
            chartStyle.xTickStep = nil
        }
        if let y = input.tickOverride?.y {
            chartStyle.tickTargetY = PlotTickConfiguration.clamp(y)
            chartStyle.yTickStep = nil
        }

        // 6a. Apply global lineWidth override to unlocked series (locked series keep their own width)
        if let lw = chartStyle.lineWidth {
            renderPayload.series = renderPayload.series.map {
                guard !$0.renderModeLocked else { return $0 }
                var s = $0; s.lineWidth = lw; return s
            }
        }

        // 6b. Overlays (fit lines, etc.) currently bypass renderModeLocked entirely — they
        // never went through the check above. Apply the same global lineWidth override to
        // overlay series so fit-line overlays track the standard Line control like any other
        // line-rendered series, instead of being permanently stuck at whatever width their
        // producing module hardcoded.
        if let lw = chartStyle.lineWidth {
            renderPayload.seriesOverlays = renderPayload.seriesOverlays.map {
                var o = $0
                o.series.lineWidth = lw
                if o.displaySeries != nil { o.displaySeries?.lineWidth = lw }
                return o
            }
        }

        // 7. Resolve renderer options (dynamic padding based on y-tick label widths)
        let renderer = WorkbenchChartRenderer()
        var effectiveBase = input.baseOptions
        if let scale = input.pixelScaleOverride { effectiveBase.pixelScale = scale }
        // Apply per-tab axis range override to renderer options
        if let override = input.axisRangeOverride {
            if let v = override.xMin { effectiveBase.fixedXMin = v }
            if let v = override.xMax { effectiveBase.fixedXMax = v }
            if let v = override.yMin { effectiveBase.fixedYMin = v }
            if let v = override.yMax { effectiveBase.fixedYMax = v }
        }
        let opts = renderer.resolvedOptions(payload: renderPayload, base: effectiveBase, style: chartStyle)

        let legendSeriesOrder = WorkbenchSeriesOrderKeyResolver.resolveOrderKeys(
            input.seriesOrder,
            series: visibility.payload.series
        )
        let visibleDisplaySeries = displayIdentitySeries(for: visibility.payload)
        let seriesLabelOverrides = remapIndexedOverrides(
            input.seriesLabelOverrides,
            from: originalDisplaySeries,
            to: visibleDisplaySeries
        )
        let hiddenPointLabelsBySeries = remapIndexedOverrides(
            input.hiddenPointLabelsBySeries,
            from: originalDisplaySeries,
            to: visibleDisplaySeries
        )

        // 8. Compute layout BEFORE series label overrides (legendRow.originalLabel must be stable).
        //    Pass label overrides so measuredLabelWidth reflects the display (renamed) label,
        //    keeping drag-preview geometry correct for long-renamed series.
        let layout = WorkbenchPlotLayout.compute(
            options: opts, payload: renderPayload, legendPoint: input.legendPoint, style: chartStyle,
            seriesLabelOverrides: seriesLabelOverrides,
            legendSeriesOrder: legendSeriesOrder,
            showTitle: input.showTitle
        )

        // 9. Apply series label overrides — priority-1 of the shared LegendResolver contract
        //    (user rename always wins). This is the ONLY place after the Legend module has
        //    run that legend text is written, and it delegates the actual decision to
        //    LegendResolver.applyUserOverrides rather than deciding here.
        if !seriesLabelOverrides.isEmpty {
            let finalLabels = LegendResolver.applyUserOverrides(
                renderPayload.series.map(\.label),
                overrides: seriesLabelOverrides
            )
            renderPayload.series = zip(renderPayload.series, finalLabels).map { s, label in
                var copy = s; copy.label = label; return copy
            }
        }

        // 10. Render PNG and vector PDF (with optional polar companion for >= 3 distinct angles).
        var optsWithHidden = opts
        optsWithHidden.hiddenPointLabelsBySeries = hiddenPointLabelsBySeries
        let imageData: Data
        let pdfData: Data
        let finalLayout: WorkbenchPlotLayout
        if renderPayload.styleParams["polarCompanion"] == "true" {
            let polar = try WorkbenchPolarCompanionRenderer.render(
                payload: renderPayload, options: optsWithHidden, style: chartStyle, layout: layout
            )
            imageData = polar.imageData
            pdfData = polar.pdfData
            finalLayout = polar.layout
        } else {
            imageData = try renderer.renderPNG(payload: renderPayload, options: optsWithHidden, style: chartStyle, layout: layout)
            // 10a. Render the vector PDF artifact from the exact same renderPayload/options/style/layout
            //      used for the PNG above — same display-faithful render state, no second re-render.
            pdfData = try renderer.renderPDF(payload: renderPayload, options: optsWithHidden, style: chartStyle, layout: layout)
            finalLayout = layout
        }

        // 11. Attach pipeline warnings to semanticParams for store extraction (v5.3.4).
        var outputManifestPayload = manifestPayload
        if !pipelineWarnings.isEmpty {
            outputManifestPayload.semanticParams["_pipelineWarnings"] = pipelineWarnings.joined(separator: ";;")
        }

        return Output(
            imageData: imageData,
            pdfData: pdfData,
            layout: finalLayout,
            manifestPayload: outputManifestPayload,
            displayPayload: renderPayload,
            warnings: pipelineWarnings
        )
    }

    // MARK: - Private helpers

    /// Applies metadata-driven legend label resolution in the same way for both
    /// live rendering and manifest payload generation.
    ///
    /// This is priority-2 (automatic tier-based resolution) of the shared LegendResolver
    /// contract, applied in isolation (no user overrides — those are applied separately at
    /// step 9, see `LegendResolver`'s doc comment for why). The actual decision algorithm
    /// lives in `LegendResolver.resolveDimension`; this function only wires payload series
    /// metadata into that call and writes the result back onto the payload.
    @discardableResult
    static func applyLegendDimensionResolution(to payload: inout WorkbenchPlotPayload) -> [String] {
        guard payload.legendDimension == nil, payload.series.count > 1 else { return [] }

        let result = LegendResolver.resolveDimension(
            semanticLabels: payload.series.map(\.label),
            seriesMetadata: payload.series.map(\.metadata)
        )
        guard result.status != .notApplicable else { return [] }

        payload.legendDimension = result.legendDimensionDisplayName
        for i in payload.series.indices where i < result.labels.count {
            payload.series[i].label = result.labels[i]
        }
        return result.warnings
    }

    /// Returns a warning string if `series` order keys (filtered to those in `expected`)
    /// does not match `expected` order (filtered to those in `series`). Returns nil when consistent.
    static func detectSeriesOrderMismatch(_ series: [WorkbenchPlotSeries], expected: [String]) -> String? {
        let actual = WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: series).map { identity in
            (
                key: identity.identityKey,
                sampleID: identity.sampleID ?? "",
                sourceRef: identity.sourceRef ?? "",
                index: identity.originalIndex
            )
        }
        let actualKeys = actual.map(\.key)
        let resolvedExpected = resolveSeriesOrder(expected, actual: actual)
        let expectedFiltered = resolvedExpected.filter { id in actualKeys.contains(id) }
        let actualFiltered = actualKeys.filter { id in resolvedExpected.contains(id) }
        guard expectedFiltered != actualFiltered else { return nil }
        return "seriesOrder mismatch: renderer produced \(actualFiltered) but expected \(expectedFiltered). " +
               "Stack offsets are likely incorrect — fix the renderer to honor input.seriesOrder."
    }

    private static func applySeriesVisibility(
        to payload: WorkbenchPlotPayload,
        hiddenSeriesKeys: [String]
    ) -> (payload: WorkbenchPlotPayload, didFilter: Bool, ignoredAllHidden: Bool) {
        guard !hiddenSeriesKeys.isEmpty, !payload.series.isEmpty else {
            return (payload, false, false)
        }
        let identities = WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: payload.series)
        guard !identities.isEmpty else { return (payload, false, false) }
        let hidden = Set(hiddenSeriesKeys)
        let visibleSeries = payload.series.enumerated().compactMap { index, series in
            guard index < identities.count else { return series }
            return hidden.contains(identities[index].identityKey) ? nil : series
        }
        guard visibleSeries.count != payload.series.count else { return (payload, false, false) }
        if visibleSeries.isEmpty {
            return (payload, false, true)
        }
        var filtered = payload
        filtered.series = visibleSeries
        return (filtered, true, false)
    }

    private static func remapIndexedOverrides<V>(
        _ overrides: [Int: V],
        from sourceSeries: [WorkbenchPlotSeries],
        to targetSeries: [WorkbenchPlotSeries]
    ) -> [Int: V] {
        guard !overrides.isEmpty else { return [:] }
        let sourceIdentities = WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: sourceSeries)
        let targetIdentities = WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: targetSeries)
        guard !sourceIdentities.isEmpty, !targetIdentities.isEmpty else { return [:] }
        let targetIndexByIdentity = Dictionary(uniqueKeysWithValues: targetIdentities.enumerated().map { ($1.identityKey, $0) })
        var remapped: [Int: V] = [:]
        for (sourceIndex, value) in overrides {
            guard sourceIdentities.indices.contains(sourceIndex) else { continue }
            let identityKey = sourceIdentities[sourceIndex].identityKey
            guard let targetIndex = targetIndexByIdentity[identityKey] else { continue }
            remapped[targetIndex] = value
        }
        return remapped
    }

    private static func resolveSeriesOrder(
        _ order: [String],
        actual: [(key: String, sampleID: String, sourceRef: String, index: Int)]
    ) -> [String] {
        let byKey = Dictionary(uniqueKeysWithValues: actual.map { ($0.key, $0.index) })
        let bySampleID = Dictionary(grouping: actual, by: { $0.sampleID })
        let bySourceRef = Dictionary(grouping: actual, by: { $0.sourceRef })
        var consumed = Set<Int>()
        var result: [String] = []

        func append(index: Int) {
            guard consumed.insert(index).inserted else { return }
            result.append(actual[index].key)
        }

        for token in order {
            if let index = byKey[token] {
                append(index: index)
                continue
            }
            if let matches = bySourceRef[token], !matches.isEmpty {
                for match in matches {
                    append(index: match.index)
                }
                continue
            }
            if let matches = bySampleID[token], !matches.isEmpty {
                for match in matches {
                    append(index: match.index)
                }
            }
        }

        for item in actual where !consumed.contains(item.index) {
            append(index: item.index)
        }
        return result
    }
}
