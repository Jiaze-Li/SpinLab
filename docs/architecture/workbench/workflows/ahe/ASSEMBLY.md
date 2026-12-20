# AHE Workflow Assembly

Anomalous Hall effect: Hall resistance versus applied field, with Hc and R_AHE extracted
per sample. Common search, selection, lifecycle, plot and save mechanics are not
restated here.

## Identity

- Workflow ID `ahe` (`WorkflowKey.ahe`); display name and match token `AHE` from the Rule
  Book (`Sources/SpinLabApp/config/workflow.json`). No secondary input slots.
- Receives both legacy sidecar hits and standard Dataset hits (`WorkbenchV2InputRegistry`).

## Input Adapter

| Field | Contract |
|---|---|
| Legacy input | PPMS `.dat`, with or without a `[Header]`/`[Data]` preamble before the `Comment,...` header, loaded by `PPMSDATLoader().load(fileURL:)` into `LoadedMeasurement` |
| Legacy mapping | `AHEAxisDetector`: x = raw `Magnetic Field (Oe)` converted to T through `UnitBook`; y = `Bridge N Resistance (Ohms)` for the selected channel (`AHEChannel` ch1–ch3 → bridge 1–3) |
| Standard input | the store's standard-input resolver; x = the unique `externalMagneticField` sweep-axis column, y = the unique DC transverse `rxy` column of the selected channel; channels must be confirmed for the Sample |
| Output | `AHEIngestionResult` from `IngestAHESelectionsUseCase`: one `WorkbenchPlotSeries` per selected sample × channel, x in T, y in Ω, metadata from the shared builder, label `sample | channel | temperature` |

Warnings (each skips that sample × channel, never falls back to another column): parse
failure; bridge with no data; channels not confirmed or channel not in the Sample; field not
canonical Tesla or resistance not canonical ohm; missing or ambiguous semantic column; no
valid paired rows. Conditions changed since search → one warning, stored data used.

## Analysis

`AHEPlotComputation.analyze` (the one computation entry, used by Analyze, restyle and pack
restore):

1. Ingest as above.
2. `AHEBackgroundCorrectionUseCase` removes the ordinary-Hall linear background: the
   high-field segments with the largest and smallest mean y are fit independently and their
   slopes averaged (falls back to the branch-sign method when fewer than two segments have
   enough points). It runs before any display transform, so metrics and the plot read the same
   corrected signal, never a stacked one.
3. `ExtractAHEMetricsUseCase` per series (keyed by `sampleID`): Hc = mean of |largest positive|
   and |most negative| mid-level crossings (mean |crossing| if only one side; nearest point to
   mid-level if none); R_AHE = half the difference of the median plateaus beyond 80 % of |H|max,
   else half the y range. A curve with fewer than two paired points remains available
   for plotting. It produces a warning and contributes no metrics to either save path.
   A computed zero remains valid.
4. `BuildAHEResultCandidatesUseCase` offers a sample's Hc / R_AHE for Sample Result assignment
   only when that sample has exactly one curve.
5. `BuildAHEPlotPayloadUseCase` builds the single-tab payload; the field axis display unit
   follows [PLOT_DISPLAY_SPEC.md](../../PLOT_DISPLAY_SPEC.md).

Cancelling a run advances its render revision and clears both busy flags immediately.
Late results and errors cannot replace a newer run or a pack loading error.

## Plot

Single tab (`AHEWorkbenchTab.ahe`), Cartesian XY path, shared Cartesian XY controls (no tab
picker). Specific controls: Hc and R_AHE manual overrides (`AHESpecificPlotControls`).
Default title template `#tab #device #sample`; Gap default `minGapFraction` 0.

## Results and Save

- Hc (T) and R_AHE (Ω) are AHE-owned. `buildActiveChartMetrics()` maps the extracted values to
  `PendingMetricEntry` and applies `pendingMetricOverride` / `pendingRAHEOverride` only when the
  active chart is single-sample; overrides are save-time only and cleared after a successful save.
- Results area (`AHEResultAssignmentSection`) opens the shared `SampleResultAssignmentSheet`;
  writing a Sample Result changes no analysis, pack or plot state.
- Formal Plot save through `XYCurvesFormalPlotHost` on a standard Library; legacy save
  otherwise ([PACK_RESTORE.md](../../modules/PACK_RESTORE.md)).

## Pack

`AHEPackConfig`: `titleTemplate`, `showPlotGrid`, `minGapFraction`, `legendAnchor`,
`seriesRenderMode`, `chartStyleOverrides`, `tabStates`, `cachedSearchResults`,
`selectedSearchResultIDs`, `searchQueryText`. Decoding rejects packs that carry the retired
axis-override keys. `AHEPackResult.ingestionResult` is optional: a nil result (legacy pack)
re-runs analysis once from a canonical snapshot. Saved metrics and override candidates are
never packed.

## Tests

`V321AHEIngestionAxisDetectionTests`, `V5111ExtractAHEMetricsUseCaseTests`,
`V5114AHEMetricSourceTests`, `V341ManualOverrideCaptureTests`,
`V537AHESearchSnapshotConsumptionTests`, `V537WorkflowShellPhase4Tests`,
`V537PackRestoreModuleBoundaryTests`, `V537SaveModuleBoundaryTests`.
