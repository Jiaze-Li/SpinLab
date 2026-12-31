# Library Artifacts and Previews

Workbench results (charts and metric data) stored in a V1 Library, and how Library shows them.

## Layout

`LibraryArtifactLayout` is the only owner of where artifacts live. It composes `LibraryPathResolver` for root-escape safety:

| Item | Path under the Library Root |
|---|---|
| Results index | `samples/<key>/_spinlab/results_index.json` |
| Measurement plot index | `samples/<key>/_spinlab/measurement_plot_index.json` |
| Measurement data | `samples/<key>/_spinlab/measurement_data.json` |
| Single-sample charts | `samples/<key>/charts/<name>.png` + `<name>.manifest.json` |
| Multi-sample charts | `_spinlab/multi-sample/charts/` |

- Library owns the storage namespace, index codecs and cleanup; Workbench owns generation, chart identity and overwrite semantics. The full boundary is the "Workbench→Library artifact storage boundary" bullet in [../INDEX.md](../INDEX.md).
- Build root-relative paths through `LibraryArtifactLayout` / `LibraryPathResolver`; no hand-built absolute or relative paths.
- A corrupt or unreadable index is an error, never read as empty (`LibraryChartIndexStore`, `LibraryMeasurementDataStore`).

## Writers and readers

- Workbench writes through `SaveActiveChartToLibraryUseCase`, `PersistChartArtifactUseCase`, `PersistMeasurementDataUseCase`, `SaveRSMChartToLibraryUseCase` and `SaveAFMChartToLibraryUseCase`.
- Library reads persisted artifacts only; it never re-runs analysis. `LoadMeasurementPlotIndexUseCase` reads the plot index; Workbench's `LoadRelatedChartsUseCase` loads related charts for its own panels.
- `MeasurementPlotPreviewPanel` is the hover popover on a Measurements Done row: thumbnails of every chart that used that file, with delete.
- `ChartAssetAuditService` classifies chart files as active, orphan or missing and archives orphans into `deleted-charts/`; a corrupt index makes nothing orphan-eligible.

## Recompute banner

`RecomputeStaleBannerView` shows "based on old rules" when a sidecar's rule fingerprint is stale; `RecomputePreviewPanel` shows the dry-run diff before a bulk recompute. This is sidecar recompute inside Library ([ARCHIVE_STORAGE.md](ARCHIVE_STORAGE.md#sidecar-v1)), not Workbench analysis.

## Saved 3ω α/β units

A saved 3ω α/β is the physical value in its `canonicalUnit`, marked `valueIsPhysical`. Older V1 records that carry the plot multiplier are converted once when the Library is opened writable (`AlphaBetaUnitConversion`): the original `measurement_data.json` is first copied under `_spinlab/backups/`, each converted record ID is listed in `_spinlab/migrations/alpha_beta_converted_record_ids.json` after its file is written, and `_spinlab/migrations/alpha_beta_physical_units.json` records that the pass is complete.

## Tests

Start with `V41217MeasurementPlotIndexTests.swift`.

## Code Map

- `Sources/SpinLabApp/Library/Storage/LibraryArtifactLayout.swift` — sole owner of artifact and index path layout under the Library Root
- `Sources/SpinLabApp/Library/Storage/LibraryPathResolver.swift` — root-relative path construction with root-escape checks (shared by Library and Workbench)
- `Sources/SpinLabApp/Library/Storage/LibraryChartIndexStore.swift` — chart index codec with missing-vs-corrupt read policy
- `Sources/SpinLabApp/Library/Storage/LibraryMeasurementDataStore.swift` — measurement data codec with missing-vs-corrupt read policy
- `Sources/SpinLabApp/Library/Domain/WorkbenchResultRecords.swift` — stored formats of Workbench results per sample: run manifests, results index, measurement-plot index and measurement data store (Workbench writes them, Library reads them)
- `Sources/SpinLabApp/Library/Storage/WorkbenchArtifactIdentity.swift` — chart and metric identity keys used in those stored formats
- `Sources/SpinLabApp/Library/Logic/LoadMeasurementPlotIndexUseCase.swift` — reads the measurement plot index to discover charts
- `Sources/SpinLabApp/Library/State/SamplePlotsOverviewState.swift` — sample grid refresh, index timestamp and load warnings
- `Sources/SpinLabApp/Library/State/WorkflowGalleryState.swift` — gallery queries, selection and detail loading
- `Sources/SpinLabApp/Library/UI/MeasurementPlotPreviewPanel.swift` — hover popover with chart thumbnails for one measurement file, with delete
- `Sources/SpinLabApp/Library/UI/RecomputePreviewPanel.swift` — dry-run diff of a sidecar recompute
- `Sources/SpinLabApp/Library/UI/RecomputeStaleBannerView.swift` — banner for sidecars computed with old rules
- `Sources/SpinLabApp/Library/Logic/LibraryOpenTasks.swift` — on-disk work done when a Library is opened writable (V2 asset recovery, V1 α/β unit conversion)
- `Sources/SpinLabApp/Library/Logic/AlphaBetaUnitConversion.swift` — one-time conversion of saved 3ω α/β to physical units, with backup
- `Sources/SpinLabApp/Library/Assets/Plot/` — stored formal-plot formats and the display state they freeze (`XYCurvesPlotCodec`, `TabRenderState`, `HeatmapTabRenderState`); encoding and redrawing stay in the Workbench (`*+Rendering.swift`)
- `Sources/SpinLabApp/Library/Assets/AFM/` — AFM source standardization (IBW reading, canonical dataset and its codec), the AFM plot format and the automatic-plot preset
- `Sources/SpinLabApp/Library/Logic/ChartAssetAuditService.swift` — classifies chart assets as active, orphan, or missing; archives orphan files into deleted-charts/
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+ChartAudit.swift` — triggers chart asset audit and orphan archive operations; refreshes audit state
- `Sources/SpinLabApp/Library/UI/ChartAssetAuditView.swift` — chart audit sheet: shows counts, selectable orphan list, archive actions
- `Sources/SpinLabApp/Publish/Logic/WebLibraryPublishService.swift` — runs the bundled web-library publish script for `PublishFeatureStore` and streams its output (owner: [Publish](../publish/INDEX.md))
