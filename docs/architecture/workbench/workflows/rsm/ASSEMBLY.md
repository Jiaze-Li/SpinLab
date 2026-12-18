# RSM Workflow Assembly

X-ray reciprocal space maps: one heatmap figure per selected HKL scan, drawn in one of three
2D views. Heatmap rendering and display state: [PLOT_SYSTEM.md](../../modules/PLOT_SYSTEM.md).
Lifecycle for new workflows: [ADDING_WORKFLOW.md](../../ADDING_WORKFLOW.md).

## Identity

- Workflow ID `rsm` (`WorkflowKey.rsm`). The workspace resolves only when the active Rule Book
  defines `rsm` (`WorkspaceWorkflowIDResolver`). The bundled `config/workflow.json` defines it
  (file-name token `rsm`), so new Rule Books have it; an existing Rule Book needs it added in
  the Rules Book.
- Receives standard Dataset hits (`WorkbenchV2InputRegistry`) and legacy file paths. No
  secondary input slots.
- Multi-select; one figure per selected hit, paged through `WorkbenchFigureSet`.

## Input Adapter

- `RSMFigureInput.load` is the single read point. A standard (V2) ref goes through
  `LibraryAssetService.resolveMeasurementInput`; it refuses a trashed owning sample and a
  Dataset not confirmed as `rsm`, and warns (still reads) when the original source payload is
  missing or damaged. Without a ref, `RSMTextLoader` reads the file path.
- `RSMTextLoader` (Library/Assets) owns the raw grammar: lines starting `#` or `;` are
  comments; the header is the first line whose whitespace tokens contain `H`, `K` and `L`;
  the intensity column is the first token in `Detector` / `Intensity` / `Counts` / `I`
  (case-insensitive). It knows nothing of views or plotting.
- Errors abort the whole load (no row skipping): `empty`, `missingRequiredColumns(found:)`,
  `malformedRow(lineNumber:content:)` for a short row or a non-numeric H/K/L/intensity field.
- `RSMDataParser.interpret` transposes the loaded columns into `CanonicalRSMDataset`.

Rules:

- All lab-, vendor- and instrument-specific column mapping stays inside the input adapter;
  format dispatch keys on file schema (columns, header, extension), never on vendor or lab
  name. Provenance may ride along as opaque metadata but never changes field values.
- The adapter only maps columns and converts types: no analysis, normalization or coordinate
  transformation. Raw column names never reach Main Board, common plot or common save code.

## Canonical Dataset

`CanonicalRSMDataset { points, title, sourceRef, detectorColumnName }`, with
`CanonicalRSMPoint { h, k, l, detector }`.

- `h`, `k`, `l` are stored as read, with no unit conversion (source unit undeclared).
- `detector` is raw intensity. Derived intensity (log, normalized) is never stored; it is a
  render-time choice (`colorScaleMode`).
- `detectorColumnName` is the raw intensity label, capitalized (`Detector` when absent).
- No speculative fields; Q-space or other axis abstractions are not part of the dataset.

## Views

| View | Fixed index | X | Y |
|---|---|---|---|
| `hl` (default) | K | H | L |
| `kl` | H | K | L |
| `hk` | L | H | K |

- `RSMViewClassifier` (the one implementation; `CanonicalRSMDataset.recommendedView` /
  `isViewCompatible` delegate to it): an axis is fixed when every point is within 1e-9 of the
  first. Recommended view: H fixed → KL, K fixed → HL, L fixed → HK, otherwise HL.
- Fresh analysis (`adaptView: true`): a chosen view the scan cannot show is replaced by the
  recommended view with a warning; the user's choice (`chosenView`) stays for the next scan.
- Pack restore (`adaptView: false`) keeps the saved view.
- `RSMViewSelector` (segmented HL/KL/HK) shows a warning icon when the active view is
  incompatible with the loaded data.

## Plot

```
RSMFigureInput → RSMPlotComputation.run → RSMDataParser.interpret → CanonicalRSMDataset
  → RSMHeatmapPayloadBuilder → HeatmapPlotPayload → HeatmapRenderPipeline → PNG + PDF + layout
```

- `RSMPlotComputation` is the page-independent entry (`run`, `renderCandidate`, `payload`);
  it reads no page state and no file. Display settings change labels, colour mapping and
  styling, never the grid.
- `RSMHeatmapPayloadBuilder`: points must form a complete rectangular grid in the view
  (`pointCount == nX × nY`, axis values grouped within 1e-9); a duplicate cell or a missing
  cell throws `irregularGrid`, an empty dataset throws `emptyDataset`. No partial grid is drawn.
- Default colormap `rsmTurbo`; precedence: display override → builder default.
- Z label: user override, else `publicationZLabel` (`Detector` or empty → the diffraction
  intensity label; any other name kept as is). X/Y labels come from `RSMView`.
- The store keeps `renderedImageData` / `renderedPdfData` / `renderedLayout`;
  `activeLayout` is nil and `activeAxisHitGeometry` comes from the heatmap layout.
- Controls (`RSMSpecificControls`): specific groups View Selection and Z Label; X/Y labels,
  tick counts and Axis/Ticks fonts are Shared Axes / Shared Typography via
  `heatmapControlsDescriptor`.

## Save

- Formal Plot: `SingleFigureFormalPlotSaving` (`RSMWorkspaceStore+FormalPlot.swift`), only
  for a standard Dataset analysis (`RSMAnalysisCapture`) whose candidate matches the active
  view; encoded by `RSMPlotCodec` (`rsm_plot_v1`).
- Chart save: `RSMSaveProjection` (workflow ID, title, view, detector column, X/Y/Z labels,
  source identity, semantic params) → `SaveRSMChartToLibraryUseCase` via `executeRSMSave`.
  RSM never uses the Cartesian `SaveActiveChartToLibraryUseCase`; `activeChartManifestPayload`
  is nil. The save module never infers RSM identity, metrics or units.

## Pack and Restore

- `RSMPackState { schemaVersion, sourceFileIdentity, detectorColumnName, activeView }`; decode
  accepts legacy `importedFileReference` and `view`, and an unknown view decodes to `hl`.
- `RSMPackConfig` adds `displayState` (`HeatmapTabRenderState`), search cache/query/selection,
  `analyzedHit` and `analyzedNumericDisplay`. `RSMPackResult` is empty.
- Never persisted: PNG/PDF bytes, `HeatmapPlotLayout`, CoreGraphics artifacts, canvas state,
  XY `TabRenderState` fields, or any value re-derivable from the source. Heatmap display state
  carries no RSM semantics; RSM state carries no renderer internals.
- Restore order: workflow state and display state → search state → re-read the source
  (`RSMFigureInput.load`) → `RSMPlotComputation.run(adaptView: false)` → render → commit
  run trace. With no `sourceFileIdentity`, only state is restored.
- Failure is explicit: a missing or unreadable source, a schema error or an irregular grid
  sets `packRestoreErrorMessage`, clears `activePackID` and shows the error; no placeholder
  data or heatmap is produced.

## Tests

`RSMPlotComputationTests`, `V3iRSMTextLoaderMigrationTests`, `V559RSMVocabularyLabelMigrationTests`,
`V820RSMHeatmapPayloadBuilderTests`, `V820RSMWorkflowWiringTests`, `V820HeatmapRenderPathTests`,
`V821RSMPackStateTests`, `V823RSMPackRestoreRuntimeTests`, `V824RSMSaveToLibraryTests`,
`V825HeatmapTabRenderStatePersistenceTests`.
