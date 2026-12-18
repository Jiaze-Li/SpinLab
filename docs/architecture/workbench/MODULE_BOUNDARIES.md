# Workbench Module Boundaries

Ownership authority for Workbench modules. A module owns a reusable capability and its
canonical state; the Main Board mounts and calls modules; sibling modules never write each
other's canonical state. Adding a workflow that needs new capability:
[ADDING_WORKFLOW.md](ADDING_WORKFLOW.md) (Reusable Capability Rule).

## Concepts

- **Module** — reusable capability mounted by the Main Board, with its own canonical state
  and explicit read surfaces (snapshot, projection or provider protocol).
- **Default (common) module** — always loaded. **Optional module** — declared by a Workflow
  Assembly and mounted only for it. **Module group** — naming only; owns no state.
- **Assembly-owned** — workflow semantics: data interpretation, physics, plot semantics,
  metric definitions, units, workflow warnings, persistence meaning. Assembly-owned surfaces
  are never modules, even when the common shell hosts their controls.
- Cross-module changes flow through the Main Board (`WorkbenchFeatureStore` facade),
  explicit snapshots or provider protocols — never through shared mutable state.
- `WorkbenchFeatureStore` mixes facade, routing and module wiring by design; do not split it
  without an explicit decision.

## Modules

| Module | Kind | Canonical owner | Contract |
|---|---|---|---|
| Main Search | common | `WorkbenchMainSearchRuntime` (facade `WorkbenchFeatureStore`) | [MEASUREMENT_SEARCH.md](modules/MEASUREMENT_SEARCH.md) |
| Selection | common | `WorkbenchSelectionRuntime` | [MEASUREMENT_SEARCH.md](modules/MEASUREMENT_SEARCH.md) |
| Plot System (Canvas, Controls, Preservation) | common group | `TabRenderManager` and the render paths | [PLOT_SYSTEM.md](modules/PLOT_SYSTEM.md) |
| Pack / Restore, Save to Library | common | `AnalysisVault`, `AnalysisPackProviding`, `WorkbenchSaveCoordinating` (per-store implementations) | [PACK_RESTORE.md](modules/PACK_RESTORE.md) |
| Sample Work Tracker | common | `WorkbenchSampleWorkTrackerRuntime` | [SAMPLE_WORK_TRACKER.md](modules/SAMPLE_WORK_TRACKER.md) |
| Analysis Lifecycle, Warnings / Run Trace | common (state held per store) | workflow stores via `WorkbenchWorkspaceProviding` | below |
| Secondary Input Search | optional | `WorkbenchSecondaryInputSearchRuntime` | below; slot fields in [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md) |
| Analysis Overlay | optional | `WorkbenchAnalysisOverlayRuntime` | below |
| PowerLawFit, AngularFit | optional | `Workbench/Modules/PowerLawFit`, `Workbench/Modules/AngularFit` | below |

## Analysis Lifecycle

Each workflow store owns `ingestionResult` and workflow outputs, task handles,
`isAnalyzing` / `isPlotRendering`, `analysisMessage` / `plotMessage`, `warningLog`,
`currentRunTrace`, and caches such as `cachedInputFiles`, `cachedSampleKeys`,
`cachedConditionsBySampleKey`, `_titleTokens`.

- `runAnalysis(selectedHitsSnapshot:)` consumes `WorkbenchSelectedHitsSnapshot` and calls
  `commitRunTrace()` at the end. Physics (the Assembly's physics function) owns no running,
  message or trace state.
- Analysis never mutates search, selection or `TabRenderState`, never reads `TabRenderState`
  to choose inputs, and never writes Library or the pack vault.
- Rerender never commits a trace. Render output never replaces ingestion state; canvas
  interaction never mutates ingestion contracts; save never re-runs analysis.
- `clearPlot` / `clearResults` are workflow lifecycle cleanup. Search reset is
  `clearWorkflowMeasurementSearch(workflowID:)`; selection reset is `deselectAll`.
  Workflow extras (3ω `clearResults` also clears the RT slot) stay workflow-owned.

**Warnings / Run Trace.** `appendWarning(source:message:)` feeds `WorkbenchWarningLog`, which
coalesces identical source + message pairs so reruns don't stack entries. Display lives in
`WorkbenchTracePanel`, `BuildRunTraceProjectionUseCase` and `WorkbenchResultHeaderShell`;
workflows decide what a warning means, display never assigns scientific meaning.
`warningLog`, `analysisMessage`, `plotMessage`, `saveMessage` and `currentRunTrace` are
session-only and never packed. Save updates the trace from `outcome.trace` and never calls
`commitRunTrace()`. Restore rules: [PACK_RESTORE.md](modules/PACK_RESTORE.md).

## Secondary Input Search

`WorkbenchSecondaryInputSearchRuntime` owns slot state (`rtQuery`, `rtSearchResults`,
`isRTSearching`, `rtSearchMessage`, `showRTPopover`, `selectedRTHit`).
`ThreeOmegaWorkspaceStore` keeps the RT meaning, eligibility, analysis contribution,
forwarding properties, `pendingRTSidecarPath`, and `cachedRTFilePath` (derived from
`selectedRTHit`, not a restore input).

- The slot never writes Main Search state; slot state never enters `WorkbenchSearchSnapshot`.
- `selectedRTHit` is separate from `WorkbenchSelectionRuntime` and never enters
  `WorkbenchSelectedHitsSnapshot`.
- The module owns no physics, never triggers analysis, and is not shaped or named as an
  RT-only default; zero, one or many slots per workflow.

## Analysis Overlay

`WorkbenchAnalysisOverlayRuntime` owns overlay IDs and chip labels. The Assembly owns
eligibility, labels, snapshot-to-series mapping, warnings, saved-manifest and sample-key
policy, and metric exclusion ([WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md)). Overlays never
mutate the primary result or create a combined pack. They are session-only: 3ω restore and
`clearPlot` clear them. Consumer: 3ω RAHE (`addOverlay(id:)`, `OverlaySnapshot`).

## Fit Modules

PowerLawFit and AngularFit are pure numeric engines, workflow- and Plot-System-agnostic.
They own mode, typed configuration, input points, result, diagnostics and fit-line
geometry; they own no workflow semantics, harmonics, channels, units, labels, titles,
render state, series identity or pack format. Invalid or insufficient data returns a safe
failure result, never a throw.

- **PowerLawFit** — linear fit of y against xⁿ, mode `none`/`1`/`2`/`3`, optional
  `subtractIntercept`; result has slope, intercept, `rSquared`, line, diagnostics.
  `PowerLawFitStateSnapshot { configuration, input?, result? }` lets an Assembly persist its
  own copy; the module never owns a pack. `PowerLawFitRuntime` holds live state.
- **AngularFit** — y(Ψ) = c0 + a·cos(mΨ) + b·sin(mΨ) with free intercept, mode
  `none`/`harmonic`, fold m in the configuration.
- Consumer: IV (`IVPowerLawFitAdapter`, `IVAngularFitAdapter`). Fit-line rendering stays
  outside the modules; workflows never reimplement the regressions.

## Assembly-Owned Surfaces (not modules)

| Surface | Owner and rule |
|---|---|
| AHE Hc / R_AHE extraction, overrides | AHE (`ExtractAHEMetricsUseCase`); override candidates are save-time only |
| 3ω geometry, fit ranges, methods, scaling | 3ω (`ThreeOmegaGeometry`, `ThreeOmegaWorkspaceStore+FitRanges`, `+Scaling`, `ThreeOmegaScalingUseCase`, `ThreeOmegaScalingResult`); packed because restored scaling charts need them; fit ranges and the V3 method are in the scaling chart's `semanticParams`, so different fit configurations are separate chart identities, not overwrites |
| XY phi offset, centering, detrend | XY Rotation (`phiOffsetOverrides`, `centerBaseline`, `linearDetrend`, `AlignXYSeriesOrderUseCase`); packed and restored before rerender |
| Default title template, title tokens, Gap (`minGapFraction`) | each workflow; shown through shared controls |
| IV angle dependence | IV ([workflows/iv/ASSEMBLY.md](workflows/iv/ASSEMBLY.md)) |

**Metrics and save metadata.** Each Assembly declares its metrics, extraction, canonical
units, conditions, override policy, and chart-only versus chart-plus-metrics saving. The bridge
to the common save writer is `ActiveChartProviding.buildActiveChartMetrics()` returning
`PendingMetricEntry` values; common save code never invents or transforms metric meaning.
Saved metrics belong to Library artifacts, never to an `AnalysisPack`.

## Persistence, Identity and Non-Plot State

- `LibraryPathResolver` builds every root-relative path; `LibraryRootAccess` owns root
  discovery and security-scoped access. Search is never the write-path authority; save never
  depends on canvas internals.
- Identities: series identity for reorder comes from `WorkbenchSeriesOrderKeyResolver`
  (`seriesIdentityKey`, then `sourceRef`, `sampleID`, index; see PLOT_SYSTEM);
  `WorkflowMeasurementSearchHit.id` is a selection/UI identity; persisted charts use
  `WorkbenchChartIdentity.makeIdentityKey(from:)`. Legacy Int-string series keys are
  migrated in `TabRenderManager` (`TabRenderState` migration).
- The sidecar (`SpinLabFileSidecar`) owns measurement metadata and workflow routing
  (`autoDetectedWorkflow`, `workflowOverride`, `workflowSource`, `resolvedWorkflow`), never
  plot state. Set membership is `MeasurementSet.memberFileNames` in the Library model, never
  in the sidecar.

## Compatibility Bridges

Retained on purpose; remove one only with tests for the old path, the new path and pack decoding:

- `cachedSearchResults` — persistent search mirror (see MEASUREMENT_SEARCH); never a
  selected-hit fallback.
- `selectionReading` — `weak var selectionReading: (any SelectionReading)?` on every store,
  a non-canonical read for pack serialization and restore-time snapshot rebuilds; never live
  analysis input.
- `PendingMetricEntry` — untyped metric bridge to the save writer.
- `cachedRTFilePath` derived from `selectedRTHit`.

## Capability Lookup

| I need to change… | Read |
|---|---|
| shell layout, injection slots, dispatch, readiness | [SHELL_BLOCKS.md](SHELL_BLOCKS.md) |
| what a workflow declares; secondary slots; overlays | [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md) |
| search, selection, select-all denominator | [MEASUREMENT_SEARCH.md](modules/MEASUREMENT_SEARCH.md) |
| payloads, render paths, legend, series order, copy PNG/PDF, controls, display state, titles, global defaults | [PLOT_SYSTEM.md](modules/PLOT_SYSTEM.md) |
| axis labels, units, Tesla storage | [PLOT_DISPLAY_SPEC.md](PLOT_DISPLAY_SPEC.md) and specs/05 |
| pack, restore, Formal Plot / legacy save | [PACK_RESTORE.md](modules/PACK_RESTORE.md) |
| Measurements overview | [SAMPLE_WORK_TRACKER.md](modules/SAMPLE_WORK_TRACKER.md) |
| parsing, ingestion, physics, renderer of one workflow | `workflows/<id>/ASSEMBLY.md` |

## Tests

`V537AnalysisLifecycleBoundaryTests`, `V537SaveModuleBoundaryTests`,
`V537PackRestoreModuleBoundaryTests`, `V5114PackRestoreNoTraceCommitTests`,
`V326RunManifestTraceTests`, `V341ManualOverrideCaptureTests`,
`V4111SaveActiveChartToLibraryUseCaseTests`, `V5111ExtractAHEMetricsUseCaseTests`,
`V5114AHEMetricSourceTests`, `V41216ThreeOmegaScalingUseCaseTests`,
`V413ThreeOmegaFitUseCaseTests`, `V4112ThreeOmegaV3MethodTests`, `V420XYRotationTests`,
`V5111AlignXYSeriesOrderUseCaseTests`, `V323PlotParameterOverrideTests`,
`V328PlotUXFreezeTests`.
