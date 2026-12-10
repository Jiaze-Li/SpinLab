# Library Artifacts and Previews

## Artifact Storage Layout

Workbench writes analysis results (charts, metric data) into the Library measurement directory under a `_spinlab/` subdirectory. Library owns the storage namespace and cleanup invariants; Workbench owns generation.

Boundary rule `SP-007`: Workbench writes Library `_spinlab` artifacts/indexes; Library owns storage namespace and cleanup invariants. Do not bypass `LibraryPathResolver` for root-relative path construction.

`LibraryPathResolver` is shared across Library and Workbench (`SP-008`). Use it for root-relative paths. Avoid hand-built absolute/relative path logic.

## Plot Index and Chart Discovery

When Library loads a measurement, `LoadMeasurementPlotIndexUseCase` reads the `_spinlab/` plot index file to discover available charts and metric artifacts. `LoadRelatedChartsUseCase` resolves related chart paths for multi-chart measurements.

`MeasurementPlotPreviewPanel` renders the chart preview using the resolved artifact paths. It does not re-run analysis; it reads persisted artifacts only.

## Stale and Recompute Banners

`RecomputeStaleBannerView` displays when a stored artifact is detected as stale (source data changed after last analysis). `RecomputePreviewPanel` hosts the recompute trigger UI.

Recompute is a Workbench operation — Library only displays the stale state and routes the user to Workbench for re-analysis.

## Preview Computation Service

`LibraryPreviewComputationService` orchestrates background preview loading for the detail panel. It is an App-layer service, not a FeatureStore concern, to keep async I/O off the observable class.

`LibraryViewComputationService` is the UI-layer bridge that triggers preview loading and surfaces results to the view.

`LibrarySheets` contains the sheet presentation modifiers used by Library views (e.g., edit sheet, preview sheet).

## Workbench Write Boundary

Workbench writes chart artifacts via `SaveActiveChartToLibraryUseCase` (owned by Workbench). Library surfaces the results via the preview pipeline. Cross-boundary details: `docs/architecture/INDEX.md` Workbench → "Save chart/metrics to Library" row; risk `SP-007`.

## Saved 3ω α/β Units

A saved 3ω α/β is the physical value in its `canonicalUnit`, marked `valueIsPhysical`. Older V1 records that carry the plot multiplier are converted once when the Library is opened writable (`AlphaBetaUnitConversion`): the original `measurement_data.json` is first copied under `_spinlab/backups/`, each converted record ID is listed in `_spinlab/migrations/alpha_beta_converted_record_ids.json` after its file is written, and `_spinlab/migrations/alpha_beta_physical_units.json` records that the pass is complete.

## Invariants

- Library reads persisted artifacts only; it does not re-run analysis.
- All artifact path construction goes through `LibraryPathResolver` — no hand-built absolute/relative paths.
- Stale state is display-only in Library; recompute is a Workbench operation.

## Tests

Start with `V41217MeasurementPlotIndexTests.swift`.

## Code Map

- `Sources/SpinLabApp/Library/UI/MeasurementPlotPreviewPanel.swift` — chart preview panel; renders persisted artifact by resolved path
- `Sources/SpinLabApp/Library/UI/RecomputePreviewPanel.swift` — recompute trigger UI panel
- `Sources/SpinLabApp/Library/UI/RecomputeStaleBannerView.swift` — stale artifact banner (display only; recompute routes to Workbench)
- `Sources/SpinLabApp/Library/UI/LibrarySheets.swift` — Library sheet presentation modifiers (edit, preview sheets)
- `Sources/SpinLabApp/Library/UI/LibraryViewComputationService.swift` — UI-layer bridge for preview loading; surfaces results to view
- `Sources/SpinLabApp/Publish/WebLibraryPublishService.swift` — shells out to the separate web-library publish script, streams publish output, and returns the exit code for UI summarization
- `Sources/SpinLabApp/Library/Storage/LibraryPathResolver.swift` — root-relative path construction for artifact and sidecar locations (shared: Library + Workbench, SP-008)
- `Sources/SpinLabApp/Library/Logic/LibraryOpenTasks.swift` — on-disk work done when a Library is opened writable (V2 asset recovery, V1 α/β unit conversion)
- `Sources/SpinLabApp/Library/Logic/AlphaBetaUnitConversion.swift` — one-time conversion of saved 3ω α/β to physical units, with backup
- `Sources/SpinLabApp/Library/Logic/LoadMeasurementPlotIndexUseCase.swift` — reads _spinlab/ plot index to discover available charts
- `Sources/SpinLabApp/Library/Storage/WorkbenchResultRecords.swift` — stored formats of Workbench results per sample: run manifests, results index, measurement-plot index and measurement data store (Workbench writes them, Library reads them)
- `Sources/SpinLabApp/Library/Storage/WorkbenchArtifactIdentity.swift` — chart and metric identity keys used in those stored formats
- `Sources/SpinLabApp/Library/Assets/Plot/` — stored formal-plot formats and the display state they freeze (`XYCurvesPlotCodec`, `TabRenderState`, `HeatmapTabRenderState`); encoding and redrawing stay in the Workbench (`*+Rendering.swift`)
- `Sources/SpinLabApp/Library/Assets/AFM/` — AFM source standardization (IBW reading, canonical dataset and its codec), the AFM plot format and the automatic-plot preset
- `Sources/SpinLabApp/Workbench/Shell/Logic/LoadRelatedChartsUseCase.swift` — resolves related chart paths for multi-chart measurements
- `Sources/SpinLabApp/Library/State/LibraryPreviewComputationService.swift` — preview group + actionable preview index pure computation
- `Sources/SpinLabApp/Library/Logic/ChartAssetAuditService.swift` — scans library root to classify chart assets as active, orphan, or missing; archives orphan files into deleted-charts/
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+ChartAudit.swift` — triggers chart asset audit and orphan archive operations; refreshes audit state
- `Sources/SpinLabApp/Library/UI/ChartAssetAuditView.swift` — chart audit sheet: shows counts, selectable orphan list, archive actions
