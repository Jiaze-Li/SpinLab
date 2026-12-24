# AFM Workflow Assembly

Atomic force microscopy maps: one heatmap figure per selected `.ibw` file, with surface
leveling, line flattening and zero reference. Input boundary and dataset:
[AFMDatasetContract.md](../../datasets/AFMDatasetContract.md). Heatmap rendering:
[PLOT_SYSTEM.md](../../modules/PLOT_SYSTEM.md).

## Identity

- Workflow ID `afm` (`WorkflowKey.afm`); Rule Book match tokens `afm`, `ibw`. Receives
  standard Dataset hits (`WorkbenchV2InputRegistry`). No secondary input slots.
- Multi-select; one figure per selected hit, paged through `WorkbenchFigureSet`.

## Processing

`AFMPlotComputation` is the computation entry (`resolveChannelID`, `process`, `run`, `render`).
`AFMProcessingConfiguration { activeChannelID, surfaceLevel, lineFlattenOrder, zeroReference }`,
all off by default; source Planefit/Flatten provenance never changes these defaults.

```
immutable source channel matrix
  → Surface Level: off | plane (least-squares plane) | robustPlane (Huber IRLS plane that
    down-weights tall features: weight 1 within k = 1.345·1.4826·MAD, else k/|r|)
  → Line Flatten: off | order0 | order1 | order2 (per-row polynomial against real X)
  → Zero Reference: none | mean | minimum (of finite pixels)
  → ProcessedAFMChannel → AFMHeatmapPayloadBuilder → HeatmapPlotPayload
```

- Every reprocess starts from the immutable `CanonicalAFMDataset` (`AFMProcessingPipeline.process`
  never takes a previous `ProcessedAFMChannel`), so toggling never compounds.
- Fits use real coordinates and the shared `LinearSystemSolver`; a singular or degenerate
  system is "insufficient data": warning, values unchanged. Non-finite cells are never touched.
- Channel: a fresh selection keeps the carried channel when the dataset has it, otherwise
  uses the default resolver and warns. An explicit run with a missing channel throws; it never
  substitutes another. Changing channel or processing never re-reads the file.
- Display-only changes re-render from the processed matrix and never change the configuration.

## Plot

Heatmap path. X/Y labels in µm; Z/colorbar label `"<channel display label> (<canonical
unit>)"`. Heatmap code contains no AFM branches and imports no AFM file. Shared Common and
Heatmap Plot controls (same as RSM); Specific groups in `AFMPlotControls`: Data Channel,
Processing (Surface Level, Line Flatten, Zero), Plot Decoration (scale bar:
`AFMScaleBarSetting` off/auto/manual µm with colour, display-only).

Run trace: source file, channel, processing settings, and the channel's `Planefit` note as the
instrument software wrote it (or that the file has none). The panel shows them as
`runTraceDetails`; the note is read from the dataset and is never saved with a figure. A channel
or processing change computes a new figure, so it commits a new trace; a display-only change
does not. Warnings go through `WorkbenchWarningLog`, so a repeated
Line Flatten warning across rows is one entry.

## Save, Pack, Automation

- Formal Plot save (`SingleFigureFormalPlotSaving`) writes format `afm_plot_v1` (`AFMPlotCodec`:
  PNG, lossless Float64 matrix, manifest; PDF is redrawn from the matrix, never stored).
  Legacy save: `SaveAFMChartToLibraryUseCase` with `AFMSaveProjection` (channel identity,
  semantic type, processing configuration in `semanticParams`); the common Cartesian save path
  learns nothing about AFM.
- `AFMPackConfig { packState: AFMPackState, displayState: HeatmapTabRenderState, search and
  selection state, analyzedHit, analyzedNumericDisplay }`; `AFMPackState { schemaVersion,
  sourceFileIdentity, processingConfiguration, scaleBar }`. `AFMPackResult.canonicalDataset`
  lets restore reprocess and re-render without re-reading the `.ibw`. Old packs decode missing
  fields to defaults; the legacy `planeLevelEnabled` key is read, never written.
- `AFMAutoPlotService` (headless): standard Dataset + applied `AFMAutoPlotPreset` →
  `AFMPlotComputation.run` → `AFMPlotCodec` → published Plot. `AFMAutoChannelSelector` is strict:
  no usable rule, no match or several matches skips with a reason, never another channel.

## Tests

`Tests/SpinLabAppTests/AFM/` (reader, adapter, plane/robust-plane/line-flatten/zero,
pipeline, payload builder, figure format, wiring, real-file acceptance) and
`AFMSpecificLayoutTests`.
