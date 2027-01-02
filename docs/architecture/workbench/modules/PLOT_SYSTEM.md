# Workbench — Plot System

The Plot System turns a workflow's plot payload into pixels and PDF, keeps per-tab display
overrides, and hosts the shared plot controls. It owns no physics. Figure text, layout,
labels and units: [specs/05](../../../../specs/05_PLOT_RULES.md). Controls layout and
ownership: [specs/06](../../../../specs/06_WORKBENCH_CONTROLS_UI.md) — where this doc and
specs/06 disagree, specs/06 wins. Units and axis vocabulary in code:
[PLOT_DISPLAY_SPEC.md](../PLOT_DISPLAY_SPEC.md).

## Terms

| Term | Meaning |
|---|---|
| Cartesian XY render path | Line/scatter path: `WorkbenchPlotPayload` → `WorkbenchRenderPipeline` → `WorkbenchChartRenderer` + `WorkbenchPlotLayout` |
| DualAxis render path | One X axis, two independent Y axes |
| Heatmap render path | Grid / Z-value plot with colormap and colorbar |
| XY Rotation | A measurement workflow. Never call the Cartesian path the "XY workflow" or "XY render path" |
| Workflow Assembly | Workflow-owned semantics: parsing, physics, unit conversion, default labels, payload construction |

Sub-modules: **Canvas** (display + direct interactions + copy), **Controls** (editing
surfaces), **Preservation** (per-tab display state and rendered output, `TabRenderManager`).

## Render Paths

Rendering is organised by plot type, not by workflow. The three paths are parallel; none
is an extension of another.

| Path | Payload | Pipeline / renderer / layout | Display state | Users |
|---|---|---|---|---|
| Cartesian XY | `WorkbenchPlotPayload` / `WorkbenchPlotSeries` | `WorkbenchRenderPipeline` / `WorkbenchChartRenderer` / `WorkbenchPlotLayout` | `TabRenderState` | AHE; IV 1st/I, 2nd/I; RT R(T); XY Rotation Rxx/Rxy vs φ; every 3ω tab except T dependence |
| DualAxis | `DualAxisPlotPayload` | `DualAxisRenderPipeline` / `DualAxisChartRenderer` / `DualAxisPlotLayout` | `DualAxisDisplayState` | 3ω T dependence |
| Heatmap | `HeatmapPlotPayload` | `HeatmapRenderPipeline` / `HeatmapRenderer` / `HeatmapPlotLayout` (+ `HeatmapColorScale`, `HeatmapGridInterpolator`) | `HeatmapTabRenderState` | RSM, AFM |

```
workflow store builds payload
  → (Cartesian XY only) TabRenderManager.preparedDisplayState + buildPipelineInput
  → pipeline.render(Input)        — order/visibility, layout, renderer
  → renderer renderPNG / renderPDF from one shared drawCanvas
  → Output (imageData, pdfData, layout) → workflow store → canvas / export
```

- `TabRenderManager` assembles `Input`; it never calls a pipeline. The workflow store does.
- Every Cartesian XY tab goes payload accessor (`make*Payload`) → `tabs.buildPipelineInput`
  → `WorkbenchRenderPipeline.render`. No `PlotRenderer` method calls the pipeline itself.
- DualAxis and Heatmap build their `Input` directly, without `buildPipelineInput`.
- RSM and AFM do not use `TabRenderManager`: they store `renderedImageData` /
  `renderedPdfData`, and `activeLayout` is nil (no hit-testing).

Forbidden:

- adding heatmap or dual-axis fields to `WorkbenchPlotPayload`, or branching
  `WorkbenchRenderPipeline` for them;
- passing a fake `WorkbenchPlotLayout` for a non-Cartesian chart;
- storing heatmap or dual-axis display fields in `TabRenderState`;
- workflow stores holding renderer or layout internals beyond the pipeline `Output`
  (`imageData`, `pdfData`, `layout`);
- renderers inferring physics from workflow ID, tab name, axis-label text, sample metadata or
  series values;
- renderers reading live store state or mutating stores, controls or preservation state.

## Canvas

`WorkbenchPlotCanvas` is workflow- and path-independent. It takes one
`WorkbenchGraphicExportArtifacts { pngData, pdfData }` envelope and never learns which path
produced it.

- It may display `pngData`, copy PNG/PDF, route legend drag and point-label toggles where the
  path supports them. The canvas has no Library chart lookup or thumbnail popover.
- It must not render, compute axes/ticks/colour scales/layout, host text or style editors,
  own persistent overrides, reorder series by curve hit-test, or mutate search/library state.
- Copy PNG / Copy PDF write the current artifacts through `WorkbenchPasteboardWriter`
  (`copyPNG` / `copyPDF`), the only pasteboard writer. There is no copy-time re-render, so
  the copy matches the screen. Copy PDF is hidden when `pdfData` is nil.
- `WorkbenchWorkspaceProviding.activeExportArtifacts` builds the envelope from
  `activeImageData` / `activePdfData` for every store; RSM and AFM map those to
  `renderedImageData` / `renderedPdfData`.
- Every renderer's PDF is true vector: `renderPDF` reuses the same `drawCanvas` as
  `renderPNG`, and the heatmap draws each cell as a fill-rect. If a renderer ever embeds a
  raster image, its `pdfData` must become nil rather than a raster-in-PDF.
- Live renders use `WorkbenchPlotRenderScale.display` (3×).

## Controls

Every workflow mounts controls through `WorkbenchControlsSurface` (Common → Plot →
Specific) from a `WorkbenchControlsDescriptor` built by its adapter
(`WorkbenchStandardControlsAdapter` for Cartesian XY, `WorkbenchHeatmapControlsAdapter` for
AFM/RSM, dispatched by `WorkbenchControlsRegistry`). The workflow cannot place or rebuild
Common or Plot itself.

| Scope | Contents |
|---|---|
| Common | text, font, layout |
| Cartesian XY | line/scatter, tick density, X/Y range, series appearance, Gap, series order, point tags |
| DualAxis (`DualAxisPlotControls`) | title / X / left-Y / right-Y labels and ranges, left/right series style and markers, axis colour policy |
| Heatmap (`HeatmapPlotControls`) | colormap, Z/colorbar label, colour scale, Z range, colorbar |
| Workflow-specific | geometry, fitting, methods, file selectors — through Specific content |

- Controls edit display state only and never build scientific payloads.
- DualAxis and Heatmap do not get Cartesian Draw/Line/Scatter controls.
- Heatmap controls know nothing of RSM views, AFM surface levels or dataset compatibility.
- Result/status displays (3ω Scaling Status, Fit Results, Last Run Trace) stay in the right
  column, never in Specific content.
- `WorkbenchPlotTabPicker` (action bar) is the only plot navigation block.

## Preservation (Cartesian XY)

`TabRenderManager` is the single owner of `activeTab`, `tabStates`, `tabOutputs` and the
shared settings `showPlotGrid`, `seriesRenderMode`, `chartStyleOverrides`, `legendAnchor`.
`activeImageData`, `activePdfData`, `activeLayout`, `activeManifestPayload` and
`activeSeriesLabelOverrides` are projections over `tabOutputs`.

- No other module writes `TabRenderState` overrides or calls `clearStates()`. Workflow
  stores keep no second copy of rendered image, layout or manifest.
- `TabRenderState` holds `legendPoint`, `titleOverride`, `xLabelOverride`, `yLabelOverride`,
  `seriesLabelOverrides`, `hiddenSeriesKeys`, `hiddenPointLabelIndicesBySeries`,
  `seriesOrder`, `axisRangeOverride`, `tickOverride`, `showPointTags`, `showTitle`. Overrides
  may be source-scoped so stale labels don't leak across samples.
- `manifestPayload` is the full, source-safe payload for save/pack/library; `displayPayload`
  is render-faithful after filtering, order and offset.
- For a valid non-empty Cartesian `displayPayload`, the output must have non-nil `imageData`
  and `layout`. A custom path must apply the whole `TabRenderState` snapshot, never part of it.
- `legendPoint` = normalized legend-box origin relative to `plotRect`, for Cartesian XY and
  DualAxis. `buildPipelineInput` applies it; the 3ω DualAxis adapter passes the tab's
  `legendPoint` explicitly. Heatmap has no legend drag.
- Default legend position (no `legendPoint`, empty `legendAnchor`) is decided by `PlotLegendPlacement`
  from `WorkbenchPlotLayout.compute` and `DualAxisPlotLayout.compute` (the only two legend
  drawers; Heatmap has no legend): a clear corner, else top headroom via
  `PlotAxisBounds.resolve(topClearance:)` (DualAxis lifts both automatic upper bounds). Chosen positions bypass it (rule in specs/05).
  A saved Plot records the automatic placement in its manifest (`legendAutoPlaced`); `Manifest.redrawLegendAnchor` gives every stored-Plot redraw the anchor to use (top-right for a Plot saved before the mark).
- Legend drag: `PlotLegendDragGeometry` / `PlotLegendDragEngine` own geometry and clamping,
  the canvas owns detection and preview, `TabRenderManager` owns `legendPoint`.
- Plot-control changes never reset search or selection; overrides never read `tabOutputs`.

Store protocols: `WorkbenchPlottingStore` (canvas interactions, delegated to
`TabRenderManager`); `WorkbenchCartesianXYPlottingStore` (adds
`WorkbenchGlobalPlotDefaultsProviding`; heatmap stores don't conform);
`WorkbenchWorkspaceProviding` composes them and owns `currentRunTrace` (not part of the plot protocols). Main Board column views pass slots only and
never touch `TabRenderState` / `TabRenderManager` internals.

## Series, Legend, Overlays (Cartesian XY)

- Series identity: `WorkbenchSeriesOrderKeyResolver` uses metadata `seriesIdentityKey`, then
  `sourceRef`, then `sampleID`, then the original index.
- Reorder intent `updateSeriesOrder([key])` flows Plot Controls → workflow store → pipeline;
  the pipeline applies order; UI never rewrites geometry.
- `LegendDimensionResolver` resolves legend labels when the payload leaves
  `legendDimension` nil. It reads only `WorkbenchPlotSeries.metadata` (`temperature`,
  `field`, `device`, `harmonic`, `substrate`, `energy`, `pressure`, `thickness`, …) — never
  file names, search hits or workflow state. Workflow renderers must fill that
  metadata; workflow-local legend guessing is forbidden.
- `WorkbenchRenderPipeline` is the shared post-processing path (legend resolution,
  series-order mismatch detection); renderers route through it.
- A series is coloured by its position unless it sets `colorSlot`, and drawn dashed when `dashed`
  (a figure that compares fixed things keeps their colours; see [specs/05](../../../../specs/05_PLOT_RULES.md#combined-figures)). Both are optional, encoded only when set, and absent in every older payload.
- `WorkbenchPlotSeriesOverlay` anchors to a parent through `parentSeriesIdentityKey`. Overlays
  are excluded from legend inference, reorder and stacking; `displaySeries` is display-only
  and not encoded; an overlay whose parent is hidden or unresolvable is omitted.

## Heatmap

Plot System owns the payload type, pipeline, renderer, layout, colour scale, colorbar,
`HeatmapTabRenderState` and heatmap controls. The workflow owns grid construction, X/Y/Z
labels and units, view selection, warnings and pack/save metadata (RSM via
`RSMHeatmapPayloadBuilder`, AFM via `AFMHeatmapPayloadBuilder`).

`HeatmapTabRenderState`: `titleOverride`, `titleTemplate`, `xLabelOverride`,
`yLabelOverride`, `zLabelOverride`, `showColorbar`, `showTitle`, `colorScaleMode`,
`colormapKey`, `zDomainState`, `tickConfiguration`, `interpolationMode`. X/Y ranges are
data-derived. The PNG and layout are re-derived on restore, never stored as display state.
An invalid Z domain falls back to the auto (data) range via `HeatmapZDomain.resolve`; a
resolved clamp with lower ≥ upper fails that render with `HeatmapRenderError.invalidZRangeClamp`,
never a partial image.
Common save code never infers heatmap physics.

## DualAxis

Plot System owns the payload, layout, renderer, pipeline, `DualAxisDisplayState` /
`DualAxisDisplayStateSnapshot` (Plot/DualAxis/DualAxisDisplayState.swift), the controls and
generic template defaults (left/right axis paired with its series, line + markers, distinct
axis colours — display defaults, never physics). Rendering reads only payload + display
snapshot + global defaults. The payload has exactly two series; hidden-series and order
don't apply.

`DualAxisDisplayState`: `titleOverride`, `xLabelOverride`, `leftYLabelOverride`,
`rightYLabelOverride`, `axisRangeOverride`, `leftSeriesStyle`, `rightSeriesStyle`,
`axisColorPolicy`, `showTitle`.

3ω adapter: x = T, left = E_AHE^(3ω)/E_xx³, right = σxx. It owns labels, unit scaling,
point sorting and warnings, and never duplicates display state. `renderThreeOmegaTab` and
`rerenderTemperatureDependenceForDualAxisControlChange` both end in
`renderTemperatureDependence`; the 3ω pack stores `temperatureDependenceDisplayState`.

## State Scopes

| State | Owner | Rules |
|---|---|---|
| Global plot defaults (`WorkbenchChartStyle.globalPlotDefaultKeys`: titleFontSize, axisTitleFontSize, tickLabelFontSize, legendFontSize, pointLabelFontSize, plotFontName, plotBoldFontName, lineWidth, pointRadius, transparentBackground) | `WorkbenchFeatureStore.globalPlotDefaults`, pushed to every store | shared by all workflows, persist across relaunch, never in pack config; fonts resolve through `PlotTextPolicy.resolvedFontName` |
| `chartStyleOverrides` / style params | render-time transport | never encode physics; global defaults may be merged in, ownership stays separate |
| Per-tab overrides | `TabRenderState` / `DualAxisDisplayState` / `HeatmapTabRenderState` | independent of global defaults |
| Renderer style | `WorkbenchChartStyle` | default font family, font-size and tick parsing; no physics |
| Display units | `WorkbenchDisplayUnitSettings` on the store | see PLOT_DISPLAY_SPEC |
| Pack config | the workflow | new fields `decodeIfPresent` with safe defaults; raw data never changed for display |

**Titles.** Each workflow has a default template (its Assembly doc); the store and pack keep
an editable `titleTemplate`; `TabRenderState.titleOverride` is the inline override.
Resolution: template → `WorkbenchTitleResolver.resolve(template:tokens:)` → override wins.
The Workbench draws no title; titles only name saved Plots (specs/06 CS-9).

**Gap.** `minGapFraction` is a workflow-owned semantic parameter shown in the shared Cartesian
XY Plot section. DualAxis has no Gap.

**Temperature styling and Plot Standard primitives.** Visual rules live in [specs/05 § Combined figures](../../../../specs/05_PLOT_RULES.md#combined-figures); this paragraph lists only the Swift primitives. `PlotColorPalette` provides the 6-stop
blue-to-red linear gradient (`#1E3A8A` → `#B91C1C`) for temperature-varying curves. When
`WorkbenchRenderPipeline` detects a temperature-varying chart without explicit per-series
color overrides, it assigns `WorkbenchPlotSeries.colorHex` ascending by temperature and enables
right-end black curve labels (`WorkbenchPlotLayout.curveEndLabels`), suppressing the legend
box (`legendBoxRect == nil`) while keeping `legendRows` populated in canonical identity order.
`WorkbenchPlotSeries.hollowMarkers` draws white-filled, color-stroked circle markers (used for
`1st / I` curves alongside the `#000000` dashed linear-fit overlay, and for device-angle
comparisons). `WorkbenchMultiPanelRenderer.renderVertical` composes two panels vertically
with an aligned shared horizontal axis (`hideXAxisLabels` on the upper panel), and
`WorkbenchPolarCompanionRenderer.render` pairs a signed angle-dependence plot with a polar
`|value|` plot (filled red `+`, hollow blue `−`) when `styleParams["polarCompanion"] == "true"`
and at least 3 distinct angles exist. `styleParams["showZeroYLine"] == "true"` draws a thin
grey dashed horizontal reference line at `y = 0` when inside the y-axis range.

## Code

- `Sources/SpinLabApp/Workbench/Plot/` — `Canvas/` (`WorkbenchPlotCanvas`, `PlotCanvasMouseTracker`),
  `Contracts/` (`WorkbenchPlottingStore`, `WorkbenchResultContracts`, `WorkbenchPlotSeriesOverlay`,
  `WorkbenchPlotRenderScale`), `Pipeline/`, `Preservation/TabRenderManager.swift`, `Legend/`,
  `SeriesOrder/`, `Export/`, `Controls/Common`, `Controls/CartesianXY`, `ControlsSurface/`,
  `DualAxis/`, `Heatmap/`, `WorkbenchChartRenderer.swift`, `WorkbenchPlotLayout.swift`,
  `WorkbenchChartStyle.swift`, `WorkbenchFigureSet.swift`, plus `WorkbenchMultiPanelRenderer`
  and `WorkbenchPolarCompanionRenderer`.
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchControlsRegistry.swift` and the two adapters.
- `Sources/SpinLabApp/Workbench/Shell/Logic/HeatmapTitleResolution.swift` — saved Heatmap Plot name.
- `Sources/SpinLabApp/Library/Assets/Plot/HeatmapTabRenderState.swift`.

## Tests

`V531SeriesRenderModeTests`, `V532WorkbenchRenderPipelineTests`,
`V534LegendDimensionResolverTests`, `V535PointLabelVisibilityTests`,
`V535TabRenderStatePackTests`, `V535ScopeGateTests`, `V536CurveDragOrderTests`,
`V710PlotControlsMigrationTests`, `WorkbenchCopyPNGDirectCopyTests`,
`V537WorkflowShellPhase4Tests` and `V563WorkflowStateBoundaryTests` (preservation write
boundary), `V820HeatmapRenderPathTests`, `V820HeatmapCanvasSmokeTests`,
`DualAxisRenderPathTests`.
