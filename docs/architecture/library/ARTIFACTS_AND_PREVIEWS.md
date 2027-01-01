# Library Artifacts and Previews

Workbench stores formal Plots through `LibraryAssetService`. The Sample page shows saved figures without rerunning analysis. Its gallery starts from Plots associated with that Sample, including shared figures. Search uses the formal Plot matcher. Sorting and the multi-Sample filter only change the displayed list.

## Saved 3ω α/β units

3ω α/β are offered as physical values through Sample Results. Opening a Library does not rescale saved values.

## Tests

Start with `SampleGalleryTests.swift` and the formal Plot ranking tests.

## Code Map

- `Sources/SpinLabApp/Library/UI/SamplePlotsOverviewSection.swift` — formal Plot previews for the selected Sample
- `Sources/SpinLabApp/Library/UI/WorkflowGallery/SamplePlotsGallerySheet.swift` — expanded Sample gallery
- `Sources/SpinLabApp/Library/State/SampleGalleryState.swift` — formal Plot search, sorting and filtering
- `Sources/SpinLabApp/Library/Logic/LibraryOpenTasks.swift` — pending asset recovery on writable open
- `Sources/SpinLabApp/Library/Assets/Plot/` — stored formal-plot formats and the display state they freeze (`XYCurvesPlotCodec`, `TabRenderState`, `HeatmapTabRenderState`); encoding and redrawing stay in the Workbench (`*+Rendering.swift`)
- `Sources/SpinLabApp/Library/Assets/AFM/` — AFM source standardization (IBW reading, canonical dataset and its codec), the AFM plot format and the automatic-plot preset
- `Sources/SpinLabApp/Publish/Logic/WebLibraryPublishService.swift` — runs the bundled web-library publish script for `PublishFeatureStore` and streams its output (owner: [Publish](../publish/INDEX.md))
