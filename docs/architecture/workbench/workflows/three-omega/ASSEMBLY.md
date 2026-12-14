# 3-Omega Workflow Assembly

> Semantic assembly audit for the 3-Omega workflow.

## Reality Check

- Workflow ID: `3w`
- Runtime display name is loaded from `WorkflowDefinitionStore` / `config/workflow.json`.
- There is no runtime Assembly object. The workflow contract is distributed across registry dispatch, workspace view/store extensions, parser, fitting/scaling/render use cases, domain contracts, pack contracts, and tests.
- Common Main Board behavior stays out of this record: default search execution, selection mechanics, analyze/save lifecycle, plot-canvas internals, related-chart hover behavior, and default pack button behavior.
- 3ω is the only audited workflow with a workflow-specific secondary input search slot: an RT/Rxx(T) auxiliary input for scaling. It also has a current RAHE "Add Analysis" overlay surface on RAHE tabs, and the next target is a Scaling Law overlay fed by saved 3ω packs with `scalingResult`. These are current instances of the general optional Secondary Input Search / Analysis Overlay patterns, not hard-coded 3ω-only modules.

## Search Hints

| Semantic item | Current behavior | Trace |
|---|---|---|
| Workflow match token | Workflow config matches token `3w`; RT is a separate workflow config row matching token `rt`. | `Sources/SpinLabApp/config/workflow.json`; `Sources/SpinLabApp/Rules/Logic/WorkflowDefinitionStore.swift` |
| Search aliases | `3w` and `3omega` are search aliases; `ω`/`Ω` normalize to `w`. | `Sources/SpinLabApp/Workbench/Shell/Logic/SearchWorkflowMeasurementsUseCase.swift` |
| Secondary Input Search slot | 3ω declares one auxiliary search slot for RT/Rxx(T) input. It has independent query/results/selection state, persists the auxiliary query text, can select a dedicated auxiliary hit, and can rebuild that hit from a restored sidecar/file bridge. The semantic target is RT/Rxx(T), but the current runtime path is still generic and does not yet enforce an RT-only whitelist. Slot state is owned by `WorkbenchSecondaryInputSearchRuntime` (Gate 7.3); `ThreeOmegaWorkspaceStore` provides forwarding compatibility and workflow semantics. | `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSecondaryInputSearchRuntime.swift` (slot-state owner, Gate 7.3); `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift` (forwarding, workflow semantics); `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+RTSelection.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/UI/ThreeOmegaWorkspaceView.swift` |
| Result mirror | Main 3w search results use the common `cachedSearchResults` bridge for selection, title context, pack restore, and legacy fallback. The secondary input slot adds separate workflow-local state beyond the common bridge. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Pack.swift` |

## Secondary Input Search Slot Contract

Slot state is owned by `WorkbenchSecondaryInputSearchRuntime` (Gate 7.3). `ThreeOmegaWorkspaceStore` retains workflow semantics, RT eligibility/whitelist policy, analysis contribution, and forwarding compatibility properties.

| Contract field | 3ω instance |
|---|---|
| Slot ID | `rt` |
| Display label | `RT / Rxx(T)` |
| Query default / search hint / workflow filter | The stored query text is `rtQuery`; the slot hint points the user at RT/Rxx(T) auxiliary files. Current runtime behavior still routes through the generic search path and does not enforce an RT-only whitelist. |
| Allowed workflow IDs / file kinds | Target contract: `rt` file-kind / RT sweep files only. Current runtime: generic hits may still be accepted through the sidecar/search bridge, so this whitelist is not yet fully enforced. |
| Selection mode | Single-select. |
| Requiredness | Optional in the workspace, but required for scaling and any RT-dependent result surfaces. |
| Analysis contribution | The selected auxiliary RT hit supplies the Rxx(T) input used by scaling. It does not mutate Main Search and does not trigger analysis by itself. |
| Pack fingerprint | Yes. The auxiliary RT file identity participates in 3ω pack identity. |
| Persisted fields | `rtQuery`, `selectedRTHit`, and the stable sidecar bridge field (`pendingRTSidecarPath`). `cachedRTFilePath` is currently derived output from `selectedRTHit` / manifest snapshot, not a standalone restore input (deferred to Gate 7.6). Search results, message, and running state remain session-only. |
| Restore bridge behavior | Restore can rebind the slot from a pending sidecar path or cached file path, then rerender from the restored state. The bridge may accept current `3w` or `rt` auxiliary sidecars, so it is not yet an RT-only validator. |
| Warning behavior | Missing or invalid RT input warns that Rxx(T)-dependent outputs such as Scaling Law are unavailable. Invalid or ambiguous RT selection must not backfill from Main Search. |
| Multiple-slot support | 3ω uses one slot today, but the contract must support future workflows such as SOT declaring multiple independent auxiliary slots. |

## Input Adapter Surface

The 3ω Input Adapter converts raw Zurich Instruments `.lvm` files (both field-sweep and RT variants) into `ThreeOmegaLVMFile` values, then into the `ThreeOmegaIngestionResult` workflow-domain dataset. All downstream stages (fit, scale, render, overlay, save) consume `ThreeOmegaIngestionResult` only. The RT auxiliary input follows the same adapter path under the secondary input slot.

| Field | Current state |
|---|---|
| Accepted file formats | Zurich Instruments `.lvm` files only. Field sweeps and RT sweeps share the same parser; file kind is resolved at adapter time via sidecar or filename heuristic. |
| Parser entry point | `ThreeOmegaLVMParser.parse(fileURL:temperatureOverride:kindOverride:) throws -> ThreeOmegaLVMFile`. All positional column resolution and file-kind classification happen inside this call. |
| File-kind mapping | Adapter-owned resolution order: (1) `kindOverride` from sidecar canonical workflow ID (`rt` → RT, `3w` → field sweep); (2) filename heuristic (`_RT_` or `RT_` prefix → RT; otherwise field sweep). This dispatch is adapter-internal and must not be re-evaluated in ingestion or analysis stages. |
| Field-sweep column mapping | Positional mapping (adapter-owned): col 0 → H (Oe), col 1 → V1ω_X, col 5 → V3ω_X, col 9 → R_H. `I_rms = mean(col1 / col9)` over available rows. Minimum 10 columns required. These indices must not be re-referenced outside `ThreeOmegaLVMParser`. |
| RT-sweep column mapping | Positional mapping (adapter-owned): col 0 → T (K), col 9 → Rxx. RT files do not have a single field-sweep temperature. |
| Unit conversion | H (Oe) is carried as raw Oe in `ThreeOmegaLVMFile`; the renderer converts Oe → T (÷10000) for R(1ω)/R(3ω) plot axes. Scaling converts geometry units (nm/μm → m) and derives display units for σ and Y inside `ThreeOmegaScalingUseCase`. No unit conversion is performed by common plot or save modules. |
| Sidecar condition injection | Sidecar canonical workflow ID → file-kind override. `temperatureOverride` from sidecar temperature field → replaces filename-derived temperature. Device is resolved from filename convention inside the parser (`_device(from:)`). |
| Adapter output type | `ThreeOmegaLVMFile` (per file) → `ThreeOmegaIngestionResult` (assembled by `IngestThreeOmegaSelectionsUseCase`). Field sweeps and RT results are typed separately within `ThreeOmegaIngestionResult`. Fit results (`ThreeOmegaFieldSweepResult`) and scaling results (`ThreeOmegaScalingResult`) are produced by downstream analysis stages, not by the adapter. |
| Warning policy | `ThreeOmegaLVMParser.ParseError` covers: `markerNotFound`, `insufficientColumns`, `noDataRows`, `iRmsDerivationFailed`, `temperatureNotFound`. Parser throws are caught at the ingestion boundary and converted to per-file warnings in `ThreeOmegaIngestionResult.warnings`. Multiple RT files → warn and select by row count (unless a dedicated RT hit is selected via the secondary input slot). The adapter does not silently fall back to a different column set on parse failure. |

**Invariant check:**
- Main Board does not call `ThreeOmegaLVMParser`. ✅
- Common plot/save/overlay modules consume `ThreeOmegaIngestionResult`-derived values only. ✅
- Positional column indices are not re-referenced outside `ThreeOmegaLVMParser`. ✅
- Oe → T unit conversion is renderer-stage, not common-shell-stage. ✅
- Secondary RT input follows the same adapter path; slot state is workflow-local (`WorkbenchSecondaryInputSearchRuntime`), not Main Board state. ✅

## Data / Physics Mapping Contract

| Semantic item | Current behavior | Trace |
|---|---|---|
| Accepted file formats | Zurich Instruments `.lvm` files. Field sweeps and RT sweeps share the parser but differ by file kind. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLVMParser.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaIngestionDomain.swift` |
| Parser entry point | `ThreeOmegaLVMParser.parse(fileURL:temperatureOverride:kindOverride:)` parses positional numeric rows after `Tableau:` or first numeric line fallback. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLVMParser.swift` |
| Field-sweep column mapping | Column 0 H in Oe, column 1 V1ω_X, column 5 V3ω_X, column 9 R_H. `I_rms = mean(col1 / col9)`. Field-sweep temperature prefers sidecar override, then filename `T_<value>K`. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLVMParser.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaIngestionDomain.swift` |
| RT column mapping | For RT files, column 0 is temperature K and column 9 is Rxx. RT files have no single field-sweep temperature. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaIngestionDomain.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/IngestThreeOmegaSelectionsUseCase.swift` |
| File-kind mapping | Sidecar canonical workflow ID overrides filename heuristic: `rt` → RT sweep, `3w` → field sweep. Without override, filename containing `_RT_` or prefix `RT_` becomes RT; otherwise field sweep. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLVMParser.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/IngestThreeOmegaSelectionsUseCase.swift` |
| Unit conversions | Renderer converts H Oe to T for R(1ω)/R(3ω) plots. Scaling converts geometry nm/μm to m, sigma display units to `10^7 S^2/cm^2`, and Y display units to `Ω·μm^3·V^-2 × 10^2`. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingUseCase.swift` |
| Derived quantities | Fit use case derives R1ω/R3ω from voltage/current, centers, subtracts linear background, extracts V3ω_AHE by window average and high-field extrapolation, extracts RAHE/Hc, and stores sweep-level results. Scaling derives rho, sigma, E_xx, E3ω_AHE, scaling points, alpha/beta/R² segments. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFitUseCase.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingUseCase.swift`; `docs/architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md` |
| UI overrides | Geometry, fit ranges, V3ω method, RAHE methods, RT selection, Gap-only stacking, title template, grid, chart style, point labels, and series order are workflow-controlled state. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+FitRanges.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/UI/ThreeOmegaWorkspaceView.swift` |

## Analysis Pipeline

| Stage | Current behavior | Trace |
|---|---|---|
| Parse | Parse selected LVM files; sidecar conditions provide device/temperature/file kind when available. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLVMParser.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/IngestThreeOmegaSelectionsUseCase.swift` |
| Ingest | Deduplicate selected files, split field sweeps from RT files, fit each field sweep, sort by temperature, collect `I_rms` by temperature, and choose RT result from dedicated RT hit or longest RT file among selections. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/IngestThreeOmegaSelectionsUseCase.swift` |
| Transform/fit | Field-sweep fitting derives centered/background-subtracted R1ω/R3ω, V3ω_AHE, RAHE, and Hc. Scaling combines field sweeps, RT interpolation, geometry, I_rms, fit ranges, and selected V3 method. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFitUseCase.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingUseCase.swift` |
| Render payload | Renders field-sweep tabs, RAHE vs T tabs, Hc vs T, RT, and Scaling Law through `ThreeOmegaPlotRenderer` and the common render pipeline. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Scaling.swift` |
| Metrics | Scaling result carries alpha, beta, R², point count, and participating x values. RAHE/Hc are stored in field-sweep results. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFieldSweepResult.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingResult.swift` |
| Warnings/failure | Parse failures, HFE/WA divergence, multiple RT files, mixed device angles, missing RT, incomplete geometry, missing Rxx/I_rms, invalid rho/E/non-finite scaling, too few scaling points, fit-range overlap, and degenerate segment fits all produce warnings. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/IngestThreeOmegaSelectionsUseCase.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingUseCase.swift`; `Tests/SpinLabAppTests/V413ThreeOmegaFitUseCaseTests.swift`; `Tests/SpinLabAppTests/V41216ThreeOmegaScalingUseCaseTests.swift` |

## Standard (V2) Datasets: every device is plotted, α/β is per device

- A selection may cover several devices and Samples: every field sweep is analysed and plotted. α/β is fitted for one device at a time (each device has its own dimensions and RT): the "α/β for" menu picks the device (the first one by name to start with) and Next Device steps to the following one, so a whole Sample or batch is analysed once and written device by device. Moving to another device drops the RT chosen for the previous one and binds that device's own RT where there is exactly one; the dimensions edited are that device's.
- The RT curve is decided in this order: the one a reopened Plot recorded; else the one the user chose; else the Sample's RT Dataset of the same device when there is exactly one. The chosen RT is kept for the next analysis of the same device of the same Sample.
- A scientific doubt never refuses and never waits (specs/01, K9): it is shown beside α/β, which is computed at once. Doubts: the RT is from another device or another Sample than the sweeps; a harmonic other than 3 (the scaling formula assumes 3ω); a field sweep has more than one loop (all points are fitted as one loop).
- The excitation current is the Dataset's excitation-current column; every 3ω source format provides it (CSV records it, LVM standardization computes 1ω voltage / Hall resistance). The analysis never reads a typed condition or the file name for it.
- The device table is never cached: the plan, the calculation, an offered value and a saved Plot each read it from the Sample when they need it. After an edit in the Library, a value fitted with the old dimensions can no longer be written; analyse again.
- Clearing a dimension in the Workbench removes that override only; the device's row stays.
- A device with no complete dimensions is offered the last complete dimensions α/β used in this session for another device ("Use 30deg's Dimensions …"). Nothing is copied until the user presses it; then the three values are written into that device's row of the Sample's table, like a typed edit.
- A reopened Plot whose RT can no longer be found gets no RT: none is substituted, the user chooses.
- α/β written to a Sample Result are the physical values in the unit shown (α_SI × 10²², β_SI × 10¹⁸). The plot, its labels, the fit-result text and the V1 saved metrics still carry the plot's display multiplier.
- The RT the user chose stays while the analysis is about the same device of the same Sample (Analyze again, another harmonic, fewer temperatures); a run on another device drops it so that device's own RT can be bound. Changing the harmonic analyses the shown selection again.
- The doubts shown with a value go with it: in the conditions shown by the write panel, and stored as the confirmations of the Sample Result when the user writes it. A borrowed RT is recorded under its own Sample (specs/03 K8).
- Not computed, because there is nothing correct to compute or the data cannot be trusted: a harmonic the data does not have; two signals recording the same harmonic; missing dimensions, RT, temperature or current; unexpected units; unreadable files; a file or Sample that changed before a write. Only the part that needs the missing piece stops.

V1 file selections are not covered by these rules.

## Optional Contributions

| Contribution | Assembly-owned semantics | Trace |
|---|---|---|
| Secondary Input Search field/popover | Dedicated RT/Rxx(T) auxiliary selection is required for scaling when that file is not part of the main selection. This is the `rt` slot instance of the general optional module pattern, not a default RT module. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/UI/ThreeOmegaWorkspaceView.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+RTSelection.swift` |
| Geometry panel | Scaling requires Lxx, Lxy, and thickness geometry. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/UI/ThreeOmegaWorkspaceView.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaGeometry.swift` |
| Fit ranges panel | Scaling can fit full range or independent temperature ranges. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+FitRanges.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingUseCase.swift` |
| Scaling result panel | Displays alpha, beta, R², and segment status. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/UI/ThreeOmegaWorkspaceView.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingResult.swift` |
| RAHE overlay controls | RAHE tabs can overlay saved packs and choose RAHE extraction method per harmonic. This is the current overlay instance and stays display-only. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Pack.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift` |
| Scaling Law overlay controls | Scaling Law overlays selected 3ω packs with `scalingResult`, renders scaling data points and fit line(s), disables or rejects packs without `scalingResult`, and never creates a combined pack or mutates the primary scaling result. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Pack.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Scaling.swift` |

## Plot Contract / Overrides

| Semantic item | Current behavior | Trace |
|---|---|---|
| Common plot behavior | Plot canvas interactions, style editor, copy PNG, legend positioning, label overrides, and tab state preservation are common shell behavior. | `docs/architecture/workbench/modules/PLOT_SYSTEM.md`; `Sources/SpinLabApp/Workbench/Plot/Preservation/TabRenderManager.swift` |
| Tabs | Field-sweep R(1ω), field-sweep R(3ω), RAHE(1ω) and RAHE(3ω) across the devices of a Sample (by temperature or by device, from `ThreeOmegaSampleComparison`), Hc vs T, RT, and Scaling Law. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkbenchTab.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift` |
| Field-sweep axes | R(1ω)/R(3ω): x `H (T)` from Oe/10000; y `R(1ω) (Ω)` / `R(3ω) (Ω)`. Series are stacked by temperature, legend reversed, and reorderable. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift`; `Tests/SpinLabAppTests/V563ThreeOmegaFieldSweepSeriesOrderTests.swift` |
| RAHE/Hc axes | RAHE tabs use x `T (K)` and y `RAHE(1ω/3ω) (Ω)`. Hc tab uses x `T (K)` and y `Hc (Oe)`. RAHE method tag is part of title and semantic params for overlays. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift`; `Tests/SpinLabAppTests/V4116ThreeOmegaRAHETests.swift` |
| RT axes | RT tab uses x `T (K)` and y `Rxx (Ω)` from RT column 9. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift`; `Tests/SpinLabAppTests/V413ThreeOmegaFitUseCaseTests.swift` |
| Scaling axes and annotations | Scaling plot uses display-unit conversions and includes fit lines. R² is included in title only for a single full-range fit. Point labels are temperatures. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift`; `Tests/SpinLabAppTests/V41216ThreeOmegaPlotRendererTests.swift` |
| Title/legend | Default title template `#tab #method #device #sample` is Assembly-owned (Layer 1 of the three-layer title model; see `docs/architecture/workbench/modules/PLOT_SYSTEM.md`). The editable template state (`titleTemplate` on the workspace store) is workflow-store-owned boundary debt; the per-tab inline title override is `TabRenderState.titleOverride` (Plot Preservation-owned). Field-sweep series labels default to temperature. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift` |
| Gap-only curve spacing | `minGapFraction` (new-session default 0.15) is the sole Assembly-owned spacing parameter for stacked field sweeps: the net adjacent-curve gap is the largest peak-to-peak amplitude times Gap. The shared Cartesian XY Plot section exposes Gap; Temperature Dependence uses DualAxis with no Gap. Old Packs may contain `stackOffsetMultiplier`, which is ignored on load while the saved Gap is retained (CS-35a); the visual spacing may change without changing measured data. The 3ω workspace store owns and serializes only Gap. `legendAnchor` is captured manually in all 3ω rendering paths (read from `tabs.legendAnchor`, passed to `ThreeOmegaPlotRenderer.legendAnchor`) rather than through `TabRenderManager.buildPipelineInput` — a consequence of 3ω's custom renderer architecture, not a boundary violation. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Rendering.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift` |

## Validation / Warning Policy

- Parser errors identify missing marker/data rows, insufficient columns, temperature resolution failure, and I_rms derivation failure.
- Parse errors are converted to ingestion warnings with file names.
- Multiple RT files warn and choose the one with most rows unless a dedicated RT hit is selected.
- Missing RT warns that Rxx(T) and Scaling Law are unavailable.
- Scaling Law overlay packs without `scalingResult` are disabled or rejected clearly.
- Mixed device angles warn and switch device metadata to `angle_sweep`.
- Geometry must be complete and positive for scaling; incomplete geometry returns a warning and no scaling points.
- Scaling skips points with missing RT interpolation, missing I_rms, invalid rho/E values, non-finite results, or insufficient fit points, and reports why.
- Method divergence warnings exist for RAHE(1ω) HFE/WA and V3ω extraction methods.

## Persistence / Pack-Restore Contract

| State | Current persistence behavior | Trace |
|---|---|---|
| Analysis parameters | Saves device, geometry, fit ranges, V3 method, RAHE 1ω/3ω methods, RT file path, and sample display context. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPackContracts.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Pack.swift` |
| Display state | Saves active tab, title template, Gap fraction, grid flag, legend anchor, per-tab render states, and chart style overrides. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPackContracts.swift` |
| Overlay save policy | Session-only in pack/restore; current RAHE overlay may include overlay series/sample provenance in the saved chart artifact/manifest, while future Scaling Law overlays must explicitly declare saved-manifest/sample-key policy before implementation. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Pack.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift` |
| Search/selection state | Saves main cached search results, selected IDs, selected auxiliary RT hit, RT query, and main search query text. The auxiliary slot bridge is workflow-local, not Main Search-owned. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPackContracts.swift` |
| Overlay state | Session-only in v1; overlay pack IDs and snapshots are not serialized into pack content and restore clears them before rerender. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Pack.swift` |
| Result snapshot | Saves `ThreeOmegaIngestionResult` and optional `ThreeOmegaScalingResult` so restore can rerender without re-ingestion. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPackContracts.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Pack.swift` |
| Restore bridge | Restore reapplies search state, selected auxiliary RT hit or pending RT sidecar/file path, library root, and rerenders manifests. Restore writes through the forwarding/runtime path (`ThreeOmegaWorkspaceStore` forwarding → `WorkbenchSecondaryInputSearchRuntime`). `cachedRTFilePath` is derived output from `selectedRTHit` / manifest snapshot; standalone rebuild from `cachedRTFilePath` alone is not implemented (deferred to Gate 7.6). If the bridge does not resolve, the slot stays unbound and the workflow warns. | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Pack.swift`; `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+RTSelection.swift`; `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSecondaryInputSearchRuntime.swift` |

## Save Metadata / Metric Contract

Target owner: 3ω Assembly owns alpha, beta, R², and any RAHE/Hc semantics where the workflow exposes them. The common Save module owns the generic write path only.

| Concern | Current state |
|---|---|
| Metric definitions | Alpha, beta, and R² are Assembly-owned scaling metrics. RAHE/Hc remain Assembly-owned analysis outputs when present. |
| Current implementation surface | `ThreeOmegaScalingUseCase` computes `scalingResult`; `ThreeOmegaWorkspaceStore.buildActiveChartMetrics()` emits `PendingMetricEntry` records only for the active scaling tab, currently using record keys `alpha`, `beta`, and `r_squared` plus range/v3method/device conditions. `persistToLibrary()` forwards those entries to `SaveActiveChartToLibraryUseCase`. Overlay-derived metrics stay out of this projection in v1. |
| Forbidden ownership | Common save code must not infer 3ω physics, units, or when metrics are valid; it may only persist the provided projection. |
| Pack/restore implications | Geometry, fit ranges, V3/RAHE methods, RT state, and active tab restore so save-after-restore works, but `persistenceOutcome`, saved metric records, and overlay-derived metrics stay out of pack content. If scaling state is absent, no metrics are emitted. |
| Tests protecting current behavior | `V413ThreeOmegaFitUseCaseTests`, `V41216ThreeOmegaScalingUseCaseTests`, `V537SaveModuleBoundaryTests`, `V4111SaveActiveChartToLibraryUseCaseTests`, `V537PackRestoreModuleBoundaryTests`. |
| Extraction readiness | Medium. The workflow already derives the metrics, but the save bridge is still a generic `PendingMetricEntry[]` rather than an explicit save metadata projection. |
| Exit condition | 3ω exposes a typed save metadata projection for the scaling tab that names metrics, units, conditions, and semantic identity without common save code reading `scalingResult` or deriving physics. |

## Required Behavior Tests

| Behavior class | Current coverage | Missing / later consideration |
|---|---|---|
| Data mapping | Parser/ingestion tests cover field sweep, RT sweep, sorting, multiple RT selection, and RT warnings. | Add explicit sidecar kind override tests before changing RT/3w workflow-ID mapping. |
| Unit conversion | Fit/scaling tests cover current voltage/current and scaling formulas; plot renderer tests cover display payload behavior. | Add direct plot payload assertions for H Oe→T if field units change. |
| Analysis pipeline | Fit use case tests cover V3ω window/HFE, RAHE, Hc, RT render, ingestion sorting, and pipeline outputs. Scaling tests cover formula and fit behavior. | No single Assembly manifest test exists. |
| Warning/failure | Coverage includes multiple RT warnings, insufficient high-field points, empty sweeps, geometry/scaling failure classes, and renderer warning independence. | Add explicit tests for mixed device-angle warning if device-mode semantics change. |
| Pack/restore | Pack contracts, secondary input restore bridge, search snapshot consumption, field-sweep series order, and workflow state boundary tests cover restore-sensitive behavior. | Add restore tests around `selectedRTHit` vs `pendingRTSidecarPath` before extracting pack or Secondary Input Search modules. |
| Plot semantics | Renderer tests cover RAHE, scaling, stack offsets, point labels, series order, and tab-state override survival. | Add explicit R²-title single-vs-segment tests if scaling title rules change. |

## Findings Summary

- Common and out of Assembly: common Workbench search, selection, analyze/save lifecycle, plot-canvas internals, common render pipeline, and common pack button mechanics.
- Assembly-owned: `3w`/`3omega` identity and the `rt` secondary RT/Rxx(T) input contribution, LVM positional mapping, sidecar-driven file kind/device/temperature mapping, 3ω fitting/scaling formulas, geometry/fit-range/method state, multi-tab plot semantics, RAHE overlays, Scaling Law overlay eligibility and warnings, and auxiliary-input restore metadata.
- Currently implicit/distributed: the 3ω Assembly is partly explicit in physics docs but runtime behavior is spread across parser/use cases/store extensions; secondary input search is workflow-local state rather than a formal optional module; overlay eligibility is still assembly-declared rather than module-owned; scaling availability is warning-driven rather than readiness-gated.
- Later Gate 3 / Gate 7 consideration: Secondary Input Search may deserve module-boundary treatment, but extraction must preserve the general auxiliary-slot pattern and 3ω Assembly-owned semantics. Scaling warning policy should be locked further before moving analysis or pack/restore behavior into shared coordinators.
