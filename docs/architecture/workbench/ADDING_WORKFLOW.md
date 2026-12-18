# Adding a Workflow

This is the single guide for adding or extending a Workbench workflow. [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md) defines the contract fields a workflow declares. Every workflow also meets the per-type contract in [specs/02_STRUCTURE.md](../../../specs/02_STRUCTURE.md) §3: one computation entry in its `Logic/` folder that the page calls.

> **Controls layout, composition and ownership** (Common / Plot / Workflow Specific, responsive rules, extension rules) are defined solely in [`specs/06_WORKBENCH_CONTROLS_UI.md`](../../../specs/06_WORKBENCH_CONTROLS_UI.md). This document does not restate them; where it disagrees, that spec wins.

## The Model in One Sentence

The **Workflow Assembly** is the workflow's contract: it declares what this workflow contributes. Common modules own every shared mechanism. Adding a workflow means adding a new Assembly and wiring it into a fixed set of registration surfaces; nothing in the common architecture changes.

## Ownership

| Owner | Owns |
|---|---|
| **Workflow Assembly** | Workflow-specific semantic contract: data interpretation, physics/analysis logic, plot semantics, metric definitions, unit conversions, workflow-specific warnings, and workflow-specific persistence semantics. |
| **Modules** | Reusable Workbench capabilities mounted and called by the Main Board. A module owns its own canonical state; it does not own workflow physics meaning. |
| **Main Board** | Mounts and coordinates modules and Workflow Assemblies. Stays generic. Does not parse raw files, does not own workflow physics, does not own module internals. |

**Reusable Capability Rule.** New reusable capability must not be hidden inside the first workflow that needs it. If a step produces something a second workflow could use (a render pipeline, a save path, a slot mechanism), design it as a module boundary from the start. The first workflow is a validation case, not an owner.

### Do Not Change Common Workbench Architecture for a New Workflow

Adding a workflow is a content addition, not an architecture change. The following must not change when adding a workflow:

- Main Board shell layout or readiness logic
- Common search module behavior or result model
- Common plot shell geometry, legend mechanics, or copy-PNG behavior
- Pack / restore shell schema or vault write path
- Save / export shell artifact path logic or metric persistence structure
- Any module boundary in [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md)

If the new workflow seems to require a change to common architecture, stop and classify the request using the Dispatch Rules in the Workbench [INDEX.md](INDEX.md). The change belongs either in the workflow's Assembly (workflow-owned content) or in a separate architecture change (new module or shell extension) made first. Do not merge workflow content into shared mechanism.

## Steps

The steps are conditional: a workflow that does not save to the Library skips the save part of step 8, and one that reuses an existing render path with no new module work skips most of step 2. Steps 6–9 often overlap, and step 4 may be revisited when implementation reveals gaps in the adapter contract.

### 1. Intake and data probe

- Collect at least one representative raw data file from the experimenter.
- Identify the measurement instrument, file format, and any known format variations.
- Confirm what physical quantity is measured, under what conditions, with what parameters swept. Write a one-paragraph experiment summary naming the measurement axes and independent variable(s).
- Parse the file to identify header / metadata fields; column names and units as written; multi-segment or multi-block structure; encoding, delimiter and line-ending quirks; known edge cases (empty sweeps, repeated headers, truncated files). Output a field map (column → unit → observed range → notes).

**Accepted when** the product owner confirms the experiment summary and every ambiguous field in the field map is resolved.

### 2. Capability classification and module readiness

Answer before writing code:

1. Does this workflow use an existing render path (Cartesian XY) or require a new one (e.g. heatmap)?
2. Does it require a new save path or can it reuse an existing one?
3. Does it require auxiliary file slots beyond the primary search?
4. Does any capability it needs not yet exist as a module?

Classify each display need as **Covered** (the Plot System already supports it), **Workflow-owned** (data transform, unit conversion, label wording in the workflow renderer) or **Common change required**.

- For each module the workflow uses, confirm its read surface, state ownership and pack/restore contract are documented in [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md). A module that does not exist yet is designed and documented there before any workflow code is written.
- **[HARD]** If any item is **Common change required**, stop this workflow. Extend the common Plot System or module in a separate change first; only then resume from step 3.

### 3. Canonical dataset contract

Translate the field map into a named, typed domain schema: name each domain quantity in plain English (not raw file-column names), assign SI or display units, decide which fields are mandatory or optional, and define the sweep identity (what uniquely identifies one sweep in a multi-sweep file). Record it as a dataset contract (e.g. [`datasets/AFMDatasetContract.md`](datasets/AFMDatasetContract.md)) or in the workflow's Assembly record.

**Accepted when** the product owner accepts the contract. No ingestion code is written before this.

### 4. Workflow Assembly record

Write `workflows/<id>/ASSEMBLY.md` before any Swift change. It declares the fields in [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md):

- Workflow Identity: stable workflow id. The canonical value lives in `workflow.json` (Rule Book); the typed code projection is a `WorkflowKey` case.
- Physics Function: scientific model, measurement inputs, expected outputs.
- Input Adapter Contract (accepted formats, parser entry point, column/index mapping, unit conversion, sidecar condition injection, adapter output type, warning policy); see [WORKFLOW_ASSEMBLY.md § Input Adapter Contract](WORKFLOW_ASSEMBLY.md#input-adapter-contract). Name the adapter output type before the parser file exists.
- Analysis pipeline (parse → ingest → transform/fit/scale → render payload → metric).
- Optional panels / optional contributions beyond the default set.
- Plot Defaults: how the result is displayed by default.
- Save Metadata Provider: how a saved chart is interpreted later.
- Pack Metadata Provider: how the full workspace is restored later (even if deferred).
- Validation / warning policy and Required Tests.

Default modules attach automatically. Do not redeclare them in the Assembly.

**[HARD]** Implementation does not begin until the product owner explicitly accepts the Assembly, and the acceptance is recorded (e.g. a comment in the PR or issue). Any later deviation from the accepted Assembly returns here for re-acceptance.

### 5. Registration and wiring

Adding a workflow touches exactly these surfaces. There is no plugin or single-file registration mechanism; each surface is explicit.

| Surface | What it registers | File |
|---|---|---|
| Workflow identity enum | Typed workflow key; Workbench kind classification | `SpinLabDomain/Workflow/WorkflowKey.swift` + `Workbench/Shell/State/WorkbenchWorkflowKind.swift` |
| Workflow definition | Display name, condition-field definitions | `Rules/Logic/WorkflowDefinitionStore.swift` + `config/workflow.json` |
| Workspace registry | Maps workflow ID to the concrete workspace view | `Workbench/Shell/State/WorkflowWorkspaceRegistry.swift` |
| Feature store search dispatch | Adds workflow-ID case to measurement search routing | `Workbench/Shell/State/WorkbenchFeatureStore.swift` |
| Feature store workspace store | Registers the workflow's workspace store | `Workbench/Shell/State/WorkbenchFeatureStore.swift` |

Implementation checklist:

1. Add the `workflow.json` entry in the Rule Book and the matching `WorkflowKey` case in `WorkflowKey.swift`. The Rule Book `id` is canonical; `WorkflowKey` is its typed code projection. Unregistered keys show `NotImplementedWorkflowView`.
2. Create `<Name>IngestionContracts.swift`: domain result struct (`Codable`, `Hashable`, `Sendable`).
3. Create `Ingest<Name>SelectionsUseCase.swift`: stateless ingestion from search hits to result.
4. Create `<Name>PackContracts.swift`: `PackConfig` (UI state snapshot) + `PackResult` (must include `ingestionResult`). This is the Pack Metadata Provider implementation.
5. Create `<Name>WorkspaceStore.swift`: `@MainActor @Observable final class` conforming `WorkbenchWorkspaceProviding`.
6. Create `<Name>WorkspaceView.swift`: thin view wrapping `WorkflowWorkspaceShell` with workflow-specific optional panel or contribution content.
7. Register the store in `WorkbenchFeatureStore` and the view in `WorkflowWorkspaceRegistry`.
8. Add the search case in `WorkbenchFeatureStore.runWorkflowMeasurementSearch()`.

| Artifact | Destination |
|---|---|
| Workspace store | `Sources/SpinLabApp/Workbench/Workflows/<Name>/State/<Name>WorkspaceStore.swift` conforming `WorkbenchWorkspaceProviding` |
| Workspace view | `Sources/SpinLabApp/Workbench/Workflows/<Name>/UI/<Name>WorkspaceView.swift` wrapping `WorkflowWorkspaceShell` |
| Ingestion use case | `Sources/SpinLabApp/Workbench/Workflows/<Name>/Logic/Ingest<Name>SelectionsUseCase.swift` |
| Pack contracts | `Sources/SpinLabApp/Workbench/Workflows/<Name>/Logic/<Name>PackContracts.swift` (`PackConfig` + `PackResult`) |
| Ingestion contracts | `Sources/SpinLabApp/Workbench/Workflows/<Name>/Logic/<Name>IngestionContracts.swift` |

Main Board wiring stays in shell/registry files. It belongs to no Workflow Assembly or module, and no physics logic enters the shell.

### 6. Controls

Normal flow: declare Plot Mode → provide the workflow adapter → provide Specific controls → Common/Plot are assembled by `WorkbenchControlsSurface` → pass the Controls Contract tests and `scripts/check_controls_contract.sh`.

1. Add the case to `WorkbenchWorkflowKind`; the compiler then requires `controlsPlotModes` (a non-empty set of `WorkbenchPlotMode`) and a `controlsDescriptor` adapter in `WorkbenchControlsRegistry.swift`; there is no legacy mount and no allow-list.
2. In the workflow's `…WorkspaceView`, mount with `WorkflowWorkspaceLeftColumn(…, controls: store.controlsDescriptor(…), …)`. Cartesian XY workflows reuse `standardControlsDescriptor` (`WorkbenchStandardControlsAdapter.swift`) and Heatmap workflows `heatmapControlsDescriptor` (`WorkbenchHeatmapControlsAdapter.swift`), adding only their Specific content; the closures carry the workflow's re-render and snapshot-flush policy.
3. Put workflow-only inputs into `WorkbenchSpecificContent` (groups → rows → typed inputs, or a `WorkbenchLeafInput` view). Do not place containers or measure width.
4. A new Plot Mode needs its own shared Plot component and contract tests first (spec CS-14).

`tickTargetX` and `tickTargetY` are approximate tick targets, not exact tick counts. Preferred UI wording: `X tick target` / `Y tick target`, or `Approx. X ticks` / `Approx. Y ticks`.

### 7. Pipeline and plot

Deliver the Input Adapter producing the typed domain dataset, the analysis/render pipeline from dataset to plot payload, and the render integration (existing module, or the new module from step 2). A new render path is a module owned by Plot System, not by the workflow. Assembly-owned layers (parse → domain dataset → plot payload) stay separate from Plot System-owned layers (plot payload → rendered output); workflow code does not implement colormap, colorbar, or canvas geometry.

| The shared Plot System owns | Workflow renderers own |
|---|---|
| font family, font-size rendering | domain-specific data transformations |
| tick formatting and tick overlap protection | physical unit conversion |
| axis drawing, label drawing | workflow-specific default labels |
| legend layout | workflow-specific controls |
| PNG rendering | workflow-specific pack persistence |
| layout measurement consistency | data-to-`WorkbenchPlotPayload` conversion |

Examples: the figure font ([specs/05](../../../specs/05_PLOT_RULES.md)), compact scientific tick labels and x-axis tick overlap protection belong to the common Plot System. IV Peak/RMS current basis and IV A-to-mA display conversion belong to the IV workflow. Library workflow override belongs to sidecar. Library set membership belongs to `MeasurementSet`.

**Cartesian XY payload checklist.** Every Cartesian XY renderer that emits `WorkbenchPlotPayload` populates semantic series identity, not only x/y data. Each `WorkbenchPlotSeries` provides, when available:

- `sourceRef`: stable input file path or source reference.
- `sampleID`: stable sample identifier.
- `metadata`: workflow/domain metadata needed by shared plot features.

Shared plot modules consume this payload metadata. They do not infer workflow metadata from filenames, sidecars, search hits, or workflow-local state. In particular, `LegendDimensionResolver` reads `WorkbenchPlotSeries.metadata`; if metadata is missing, automatic legend dimension resolution cannot run correctly. Do not patch `LegendDimensionResolver` or common Plot System code to recover missing workflow metadata; missing metadata is a workflow payload bug.

If the workflow supports multi-series reordering: set `seriesReorderable: true` on `WorkbenchPlotPayload`, store order in `TabRenderState` through `TabRenderManager`, and apply `seriesOrder` inside the workflow renderer before calling `WorkbenchRenderPipeline`.

### 8. Pack / restore and save to Library

Pack / restore:

- Workflow-owned pack state model (source file identity, workflow-specific parameters, active view or equivalent).
- Plot System-owned display state codec (display overrides, not scientific semantics).
- Restore sequence verified by integration tests.
- Forbidden persisted state documented: rendered pixels, layout objects, derived state that can be re-derived. Restore re-derives rendered output from the source, not from stored pixels or layout objects.

Save to Library:

- Assembly-owned save metadata projection (title, semantic params, source identity, axis labels).
- Save use case integration: `SaveActiveChartToLibraryUseCase` for Cartesian XY, or a workflow-specific use case for non-Cartesian paths. The save use case does not infer metric names, units, or semantic identity; these come entirely from the Assembly projection.
- The Cartesian XY save path and non-Cartesian save paths are not merged. A non-Cartesian workflow uses a dedicated save use case; it does not conform to `ActiveChartProviding` or produce `WorkbenchPlotPayload`.

When adding a new control, decide its scope first (global plot default, per-workflow, per-tab, per-source, sidecar, measurement set), then persist it in that owner:

- Old packs must load safely. Use `decodeIfPresent` with safe defaults for newly added pack fields.
- Migrate legacy auto-generated labels only when the saved label matches a known old auto label. Never overwrite manual user label overrides silently.
- Raw imported data is not modified for display-unit changes; do display scaling in workflow renderers.

State scope: global plot defaults are shared across workflows; `chartStyleOverrides` / `styleParams` are render-time transport; `TabRenderState` is per-tab / per-source display state; workflow pack config remains workflow-specific.

### 9. Validation and boundary check

- Run the Required Tests defined in the Assembly.
- Load the representative data file from step 1 and verify the plot output matches expected physics.
- Confirm pack/restore round-trips (save a chart, reload, verify identical render) and that existing workflows do not regress.
- Boundary check: the Assembly implements no colormap, colorbar, canvas geometry or series reorder logic; the Plot System holds no physics assumptions about the workflow; the save use case derives no metric names or units; pack state serializes no rendered pixels, layout objects or canvas state; any reusable capability from step 2 is extracted to a module, not hidden in the workflow store.

**Accepted when** all Required Tests pass and the product owner confirms the plot output on the representative dataset.

### 10. Documentation

The Assembly record, [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md) (new module sections or boundary corrections) and [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md) (only for a new Assembly contract pattern) describe what is implemented, not what is planned. Then follow [AGENTS.md › Change closeout](../../../AGENTS.md#change-closeout).

## [HARD] Main Board Invariants

- New workflows use the Main Board (`WorkflowWorkspaceShell`). Do not build standalone two-column views.
- `runAnalysis()` is the sole entry point for trace commit. Restore and rerender paths do not commit trace.
- `PackResult` includes `ingestionResult` so that restore can rerender without re-ingestion.
- Main Board-triggered analysis entry consumes `WorkbenchSearchSnapshot` as canonical search input.
- Workflow analysis entry consumes a run-scoped selected-hit snapshot and does not use workflow-local `cachedSearchResults` as primary selection input or treat such mirrors as canonical search state.
- The Physics Function does not own running / message / warning / trace state. Those belong to the Analysis Lifecycle Module.
- Analysis does not mutate Search Module state, Selection Module state, or tab override state.

## See also

- [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md): contract model and field definitions
- [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md): common module ownership and forbidden mutations
- `workflows/*/ASSEMBLY.md`: per-workflow Assembly records; [RSM](workflows/rsm/DRAFT_ASSEMBLY.md) is an example of a non-Cartesian render path
