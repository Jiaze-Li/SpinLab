# 3ω Workflow Assembly

Third-harmonic AHE: field sweeps fitted per temperature, RAHE / Hc versus temperature and device,
and the α/β scaling law with an RT curve. Physics and formulas:
[THREE_OMEGA_PHYSICS.md](THREE_OMEGA_PHYSICS.md); labels and display units:
[specs/05](../../../../../specs/05_PLOT_RULES.md#axis-labels-and-units),
[PLOT_DISPLAY_SPEC.md](../../PLOT_DISPLAY_SPEC.md). Common Workbench mechanics are not restated.

## Identity

- Workflow ID `3w` (`WorkflowKey.threeOmega`); match tokens `3w`, `123w` from the Rule Book
  (`Sources/SpinLabApp/config/workflow.json`). Search matches workflow ID, display name and
  canonical ID with `ω`/`Ω` → `w`. RT is its own workflow (`RT`, token `rt`).
- Takes legacy sidecar hits and standard Dataset hits (`WorkbenchV2InputRegistry`).
- Secondary input slot `rt` (`RT / Rxx(T)`), owned by `WorkbenchSecondaryInputSearchRuntime`:
  single select, required for scaling and every RT-dependent output, never backfills from Main
  Search, never triggers analysis. Persisted: `rtQuery`, `selectedRTHit`, `pendingRTSidecarPath`.
  Only RT standard Datasets are offered; legacy path hits are all offered and the restore bridge
  accepts a `3w` or RT sidecar, so the legacy path is not RT-only.

## Input Adapter

| Field | Contract |
|---|---|
| Legacy input | Zurich `.lvm` via `ThreeOmegaLVMParser.parse(fileURL:temperatureOverride:kindOverride:)` over `ZurichLVMLoader` (10–11 columns; positional indices never read outside the parser) |
| File kind | sidecar canonical ID (`rt`/`RT` → RT, `3w` → field sweep), else name (`_RT_` or `RT_` prefix → RT) |
| Field sweep | col 0 H (Oe), col 1 V1ω_X, col 5 Vnω_X, col 9 R_H; `I_rms` = mean(col 1 / col 9) over the first 20 valid rows; temperature from sidecar, else name `T_<value>K`; device from sidecar, else parent folder |
| RT curve | only from the `rt` slot, via `AnalyzeRTWorkflowUseCase` (LVM: col 0 T, col 9 Rxx; or PPMS `.dat`); an RT file in the main selection is not used and warns |
| Standard input | `ThreeOmegaStandardReader.read(_:harmonic:)`: columns by meaning only; field canonical T; harmonic n ≥ 2 (1ω takes part when recorded; a Dataset without 1ω gives the nω curve and leaves every 1ω result missing, with a warning); a row missing any signal is dropped, never interpolated |
| Units | H Oe → T once at fit entry (`ThreeOmegaFitUseCase.process`); results in SI; display conversion only in the renderer |
| Output | `ThreeOmegaIngestionResult` (`IngestThreeOmegaSelectionsUseCase`): sweeps sorted by T, `iRmsValues`, `rtResult`, device; several devices → `deviceMode` `angleSweep`, device `angle_sweep` |

`ParseError`: `markerNotFound`, `noDataRows` (also < 10 columns), `iRmsDerivationFailed`,
`temperatureNotFound`, `unsupportedLayout`. A failure is a per-file warning; no other column set
is tried.

## Analysis

`ThreeOmegaPlotComputation` is the one page-independent entry (Workbench, automatic plots, batch
runs): `ThreeOmegaFitUseCase` per sweep (preprocessing, then the three separate tools of `ThreeOmegaLoopExtraction`: R_AHE by HFE, R_AHE by WA and Hc, which `analyze extract` also runs alone); `ThreeOmegaSampleComparison` (RAHE across devices and
temperatures of one Sample; nothing scored, ranked, averaged or dropped); `ThreeOmegaScalingUseCase`
(points from sweeps, RT, geometry, `I_rms`, fit ranges, V3ω method; α/β per segment; no WA
fallback when HFE fails, [physics §3](THREE_OMEGA_PHYSICS.md#3-ahe-value-of-one-loop)).
`ThreeOmegaBatchOverview` and `ThreeOmegaCoverageFacts` reuse the same reader and fit.

Warnings: per-file parse / read failure ("Nothing was analysed" when no sweep remains); RT file in
the selection unused; no RT chosen (Rxx(T), Scaling Law unavailable); RAHE(1ω) or V3ω HFE/WA
divergence > 20 %; temperatures left off RAHE–T, for 1ω and nω alike, with the reason; mixed devices; conditions changed since search; incomplete geometry; per-T
skips (HFE unavailable, no RT near T, no `I_rms`, ρ or E ≤ 0, non-finite); < 2 points;
overlapping or degenerate segments.

## Standard (V2) Datasets: every device is plotted, α/β is per device

- Every field sweep is analysed and plotted, across devices and Samples. α/β is fitted for one
  device at a time (own dimensions and RT): the "α/β for" menu picks it (first by name at start)
  and Next Device steps on, so a Sample or batch is written device by device.
- RT choice order: the one a reopened Plot recorded; else the user's; else the Sample's only RT
  Dataset of the same device. Nothing else is guessed; a reopened Plot whose RT is gone gets
  none, the user chooses.
- The chosen RT stays while the run is about the same device of the same Sample (Analyze again,
  another harmonic, fewer temperatures); another device drops it and binds its own RT. Changing
  the harmonic re-analyses the shown selection.
- An RT Dataset with several channels (specs/03 K7) or no curve is refused, not bound.
- A doubt never refuses and never waits (specs/01 Core workflow contract; specs/03 K9): α/β is computed at once and the doubt shown
  beside it. Doubts: RT from another device or Sample; harmonic ≠ 3; a sweep with more than one
  loop (fitted as one).
- Grouping temperature uses the setpoint first, then a unique temperature column, then the registered condition. The standard reader separately reports finite measured temperatures across the Dataset and tracks omitted rows per harmonic. See [read-only analysis](../../../inbox/AGENT_CLI.md#read-only-3ω-analysis-spinlabinbox-agentanalyzev1) for control comparisons and phase coverage.
- Excitation current = the Dataset's excitation-current column (CSV records it; LVM
  standardization computes 1ω voltage / Hall resistance), never a typed condition or file name.
- The device table is never cached: plan, calculation, offered value and saved Plot each read it
  from the Sample; after a Library edit a value fitted with old dimensions cannot be written.
- Dimensions typed in the Workbench go to the device's row of the Sample's table; clearing one
  removes that override only. A device without complete dimensions is offered the last complete
  set used this session ("Use 30deg's Dimensions …"), copied only when the user presses it.
- α/β record how they were computed (`ThreeOmegaAlgorithm`, the one place that states the algorithm version; specs/03 K8).
  Each sweep carries the version that fitted it, so sweeps restored from an older analysis make the version and signal unknown.
- α/β in a Sample Result are physical values in the unit shown (α_SI × 10²², β_SI × 10¹⁸,
  `ThreeOmegaResultMetric`). Their doubts are shown in the write panel and stored as the Result's
  confirmations; a borrowed RT is recorded under its own Sample (specs/03 K8).
- Not computed: a missing harmonic; two signals for one harmonic; missing dimensions, RT,
  temperature or current; unexpected units; unreadable files; a file or Sample changed before a
  write. Only the part needing the missing piece stops.
- A standard run is not an Analysis Pack (`packSupported` false); it saves formal Plots.

V1 file selections are not covered by these rules.

## Plot

Tabs (`ThreeOmegaWorkbenchTab.visibleTabs`): RAHE (1ω and nω vs T, method per harmonic), AHE (1ω),
AHE (nω), RAHE(1ω) Dev, RAHE(nω) Dev (Sample comparison by temperature or by device), Hc, RT,
Scaling Law, T dependence (DualAxis). Legacy RAHE-vs-T tabs restore and are saved as `rahe`.

- Field sweeps stack by temperature, Gap-only: `minGapFraction` (default 0.15) is the only
  spacing parameter; old `stackOffsetMultiplier` is ignored, saved Gap kept (specs/06 CS-35a).
- Scaling Law: temperature point labels; R² is added to the plot title (seen on saved Plots) only for one full-range fit; the result panel shows R² for every segment.
- Default title template `#tab #method #device #sample #氧压 #能量`; series labels default to
  temperature. Render paths pass the legend anchor, grid and line mode from
  `ThreeOmegaRendererGlobalSettings` explicitly to `TabRenderManager.buildPipelineInput`.

## Results and Save

- `buildActiveChartMetrics()` emits `alpha`, `beta`, `r_squared` `PendingMetricEntry` only on the
  active Scaling Law tab, for the target `scalingTargetSampleKey` / `scalingTargetDevice`, in the
  fixed Sample Result units Ω·μm³·cm²·V⁻²·S⁻² (α_SI × 10²²) and Ω·μm³·V⁻² (β_SI × 10¹⁸)
  (`ThreeOmegaResultMetric`), independent of the plot's display units; the fit text on the plot
  uses the axis display units. Several fit ranges → Save asks which; replacing α/β asks first. Common
  save never infers 3ω physics, units or validity.
- Standard runs save field sweeps and the Sample comparison as formal Plots
  (`ThreeOmegaFormalFigure`) declaring harmonic, dimensions and RT (K10); α/β reach a Sample Result
  only through the confirm-write panel.
- `ThreeOmegaAutoPlotWorkflow` (preset `ThreeOmegaAutoPlotPreset`) and `ThreeOmegaBatchPlotRun`
  draw the same figures and write only Plots: never Sample Results, never a user-saved Plot, never
  a deleted Plot's data again.

## Standard figure set (headless)

`ThreeOmegaStandardFigureSet` (page-independent) and `ThreeOmegaStandardFigureRun` draw, for a selection of standard Datasets, the loops of
all devices of each Sample at the same temperature without the Workbench ([Agent command line](../../../inbox/AGENT_CLI.md#standard-3ω-figure-set-analyze-figures-spinlabinbox-agentanalyze-figuresv1)).
Each step takes plain values and knows nothing of the next: `ThreeOmegaStandardFigureSet` reads a loop (`ThreeOmegaStandardReader`, background
removal by `correctedLoop`; no fit), `+Coverage` groups loops and says why a combination is not drawn, `+Layout` orders, labels and
colours one group, and `ThreeOmegaLoopDrawing` turns lines into series with the shared `SeriesVisualPlanner` as the optional offset. The Workbench's
stacked plots (`ThreeOmegaPlotRenderer.makeStackedFieldSweepPayloads`) use the same `ThreeOmegaLoopDrawing`, so there is one loop-drawing entry.
Drawing, layout and grouping code uses no HFE, WA, Hc or fit (a test fails if it names one). The extractions (`+Extractions`: HFE lines,
R_AHE by HFE and WA, Hc; `+VersusTemperature`) run only when the request asks for them; their numbers are the Workbench's (a test holds `(b⁺ − b⁻)/2`
equal to the fit's). `ThreeOmegaContactSheet` tiles the pictures of a batch. `ThreeOmegaSampleComparison.Quantity` also compares Hc (`hc1omega`, `hc3omega`) across devices.
`WorkbenchPlotSeries.colorSlot` lets a fixed thing (0°) keep its colour, and `colorShade` tells its repeats apart (`ThreeOmegaMeasuredCondition.repeatNumbers` counts them once for all harmonics).
`ThreeOmegaResearchEvidence` turns one Dataset, harmonic and quantity (R_AHE by HFE or window average, or Hc) into the number of that extraction with its unit, measured conditions, signal and algorithm version, or the reason there is none. Saving a research update fills its evidence with it. `ThreeOmegaResearchRecompute` reads and fits the Datasets of a saved research update the same way, without drawing, and compares the numbers, units and conditions it stored with today's ([Agent command line](../../../inbox/AGENT_CLI.md#recomputing-a-saved-update-analyze-recompute-spinlabresearch-recomputev1)).

`ThreeOmegaHarmonicReport` supplements processed loop overlays for research submissions before sealing. Each eligible sweep contributes its field and voltage trace (1ω X, 2ω Y or 3ω X). These are the signals the standard reader gives to the figures and extractions as well. Multiple devices share one panel per harmonic and measurement condition. `ThreeOmegaMeasuredCondition` groups the loops of all harmonics of a Sample once; coverage draws from these groups and each loop figure records its own (`conditions.group`). A 1ω report also records the limits of its check. Every sweep stays visible even when a repeated device or incompatible field range prevents a pair statistic. The [report reader](../../../../WEB_LIBRARY.md#harmonic-batch-reports) uses 0° as the reference for the overview. Recompute checks the supplement when present in the saved figure.

## Pack

`ThreeOmegaPackConfig`: `device`, `geometry`, `fitRanges`, `v3Method`, `rahe1Method`,
`rahe3Method`, `rtFilePath`, `sampleBatchAndSubstrate`, `activeTab`, `titleTemplate`,
`minGapFraction`, `showPlotGrid`, `plotLegendAnchor`, `seriesRenderMode`, `tabStates`,
`chartStyleOverrides`, `temperatureDependenceDisplayState`, `displayUnits`, `cachedSearchResults`,
`selectedSearchResultIDs`, `selectedRTHit`, `rtQuery`, `searchQueryText`, `scalingTargetSampleKey`,
`scalingTargetDevice`. `ThreeOmegaPackResult`: `ingestionResult`, optional `scalingResult`
(restore rerenders without re-ingesting). RT identity is in the pack fingerprint. Restore rebinds
the slot from `selectedRTHit` or `pendingRTSidecarPath` (`cachedRTFilePath` is derived), else
leaves it unbound with a warning. Never packed: `persistenceOutcome`, saved metrics.

## Tests

`V400LVMParserFixtureTests`, `V400FitUseCaseTests`, `V400IngestionUseCaseTests`,
`V400ScalingUseCaseTests`, `V400DomainTests`, `V400PlotRendererTests`, `V400WorkspaceStoreTests`,
`V413ThreeOmegaFitUseCaseTests`, `V413ThreeOmegaHcExtractionTests`, `V4116ThreeOmegaRAHETests`,
`V4112ThreeOmegaV3MethodTests`, `V41216ScalingUseCaseTests`, `V41216PlotRendererScalingTests`,
`V564ThreeOmegaMagneticFieldStorageUnitTests`, `V3dThreeOmegaMeasurementMigrationTests`,
`ThreeOmegaDeviceAngleParserTests`, `P5bThreeOmegaStandardReadTests`, `P5bThreeOmegaStoreFlowTests`,
`P5bScalingPlanTests`, `P5bDeviceDimensionTests`, `P5bGeometryDeclarationTests`,
`P5bThreeOmegaRealDataTests`, `ThreeOmegaPlotComputationTests`, `ThreeOmegaSampleComparisonTests`,
`ThreeOmegaBatchOverviewTests`, `ThreeOmegaBatchOverviewLoaderTests`, `ThreeOmegaCoverageFactsTests`,
`ThreeOmegaCoverageLoaderTests`, `ThreeOmegaScalingMathLabelTests`, `ThreeOmegaScalingRedrawTests`,
`ThreeOmegaRAHEMethodTabCoverageTests`, `ThreeOmegaRAHEVsDeviceRendererTests`,
`ThreeOmegaRAHEVsDeviceManifestTests`, `ThreeOmegaFieldSweepManifestProvenanceTests`,
`ThreeOmegaUniformGapOffsetTests`, `GapOnlyStackingTests`, `V563ThreeOmegaFieldSweepSeriesOrderTests`,
`V563ThreeOmegaRAHESeriesOrderTests`, `V5118ThreeOmegaLabelMigrationRegressionTests`,
`V557ThreeOmegaRunTraceAxisLabelTests`, `V5115ThreeOmegaWorkspaceStoreCharacterizationTests`,
`V537ThreeOmegaSearchSnapshotConsumptionTests`, `V4111RTRestoreTests`,
`V537PackRestoreModuleBoundaryTests`, `V537SaveModuleBoundaryTests`, `ThreeOmegaAutoPlotTests`,
`ThreeOmegaBatchPlotRunTests`.
