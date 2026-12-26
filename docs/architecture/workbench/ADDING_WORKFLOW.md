# Adding a Workflow

The single guide for adding or extending a Workbench workflow. The contract fields a
workflow declares are in [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md); every workflow also
meets the per-type contract in [specs/02_STRUCTURE.md](../../../specs/02_STRUCTURE.md) §3
(one computation entry, `<Name>PlotComputation`, in its `Logic/` folder). Controls layout
and ownership: [specs/06](../../../specs/06_WORKBENCH_CONTROLS_UI.md) only — where this doc
disagrees, specs/06 wins.

New analysis features go to the agent command line, not the Workbench
([specs/02_STRUCTURE.md](../../../specs/02_STRUCTURE.md) §6). Use this guide to keep an
existing workflow working, or when Jack asks for a Workbench workflow.

## Prove independent outputs on the changed path

Use [the measurement contract](../../../specs/02_STRUCTURE.md#independent-outputs-and-reuse)
for the CLI as well as the page. Start with the existing computation entry points and their
tests. Identify the required inputs of each output and the existing functions that provide
them. When a similar function cannot be reused, explain the scientific difference in the PR.

Use the real caller with a controlled failure at a dependency. For example, fail metric
extraction after a valid curve has been prepared. Check the curve remains available, the
dependent output is unavailable with a reason, and the run finishes. Reverse the failure
where appropriate. Compare the healthy run with the existing reference. For asynchronous
changes, complete an old run last and check it cannot replace the new results. For shared
work, count calls with unchanged inputs and after an input change. A display edit should
only redraw. Exercise the applicable cases in the existing test suite.

## Model

A workflow is a new Workflow Assembly wired into a fixed set of registration surfaces.
Common modules own every shared mechanism; the Main Board stays generic, parses no raw
files and owns no physics.

**Reusable Capability Rule.** New reusable capability (a render path, a save path, a slot
mechanism) is designed as a module from the start, never hidden inside the first workflow
that needs it. The first workflow validates it; it does not own it.

Adding a workflow does **not** change: Main Board layout or readiness; common search
behavior or result model; plot geometry, legend mechanics or copy behavior; pack schema or
vault write path; save artifact paths or metric persistence structure; any boundary in
[MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md). If it seems to, stop and classify the need
with the dispatch rules in [INDEX.md](INDEX.md): it is either Assembly content or a
separate architecture change made first.

## Steps

Steps are conditional (a workflow that never saves skips the save part of step 8; one on an
existing render path skips most of step 2). Steps 6–9 often overlap; step 4 may be revisited.

1. **Intake and data probe.** Get at least one representative raw file. Write a
   one-paragraph experiment summary (quantity measured, conditions, swept parameters). Parse
   the file into a field map (column → unit → observed range → notes), covering header
   metadata, segments/blocks, encoding quirks and edge cases (empty sweeps, repeated
   headers, truncated files). *Accepted when* the product owner confirms the summary and
   every ambiguous field is resolved.

2. **Capability classification.** Decide: existing render path or a new one; existing save
   path or a new one; auxiliary input slots; missing modules. Classify each display need as
   **Covered**, **Workflow-owned** (transform, unit conversion, label wording) or **Common
   change required**. Every module used must have its read surface, state and pack contract
   documented in MODULE_BOUNDARIES; a missing module is designed and documented there first.
   **[HARD]** Any *Common change required* stops this workflow until that common change
   lands separately.

3. **Canonical dataset contract.** Name each domain quantity in plain English, assign
   units, mark mandatory/optional fields, define sweep identity. Record it as a dataset
   contract (e.g. [datasets/AFMDatasetContract.md](datasets/AFMDatasetContract.md)) or in
   the Assembly record. *Accepted when* the product owner accepts it; no ingestion code before.

4. **Assembly record.** Write `workflows/<id>/ASSEMBLY.md` before any Swift change, with
   the WORKFLOW_ASSEMBLY fields: identity (Rule Book id + `WorkflowKey` case), physics, Input
   Adapter Contract (name the output type before the parser exists), analysis pipeline,
   optional contributions, plot defaults (including the default title template), save and
   pack metadata, warnings, required tests. Do not redeclare default modules. **[HARD]**
   Implementation starts only after the product owner explicitly accepts the Assembly, with
   the acceptance recorded (PR or issue comment); any deviation returns here.

5. **Registration.** There is no plugin mechanism; touch each surface explicitly (paths
   under `Sources/`):

   | Surface | File |
   |---|---|
   | Typed key | `SpinLabDomain/Workflow/WorkflowKey.swift`; the only place that writes an id or changes its case. Compare ids with `matches` or `isSame` |
   | Rule Book entry (canonical id, display name, condition fields) | `SpinLabApp/config/workflow.json`, read by `WorkflowDefinitionStore` |
   | Workbench kind + exhaustive switches | `WorkbenchWorkflowKind` and its mapping from `WorkflowKey` (`Shell/State/WorkbenchWorkflowKind.swift`); the compiler then points at each switch |
   | Store property | `WorkbenchFeatureStore` (`workspace(for:)`) |
   | Library root and related charts | The store holds one `WorkbenchLibraryLink` (`Shell/State/WorkbenchLibraryLink.swift`) and keeps no root or loading code of its own |
   | View dispatch | `WorkflowWorkspaceRegistry` `leftContent` / `rightContent` (unknown IDs show `NotImplementedWorkflowView`) |
   | Search mirror projection / clear | `WorkbenchMainSearchRuntime` `projectSearchResults` / `clearSearchMirrors` |
   | Standard Dataset input | `WorkbenchV2InputRegistry` — without it the workflow gets no V2 hits |
   | Architecture rules | `scripts/architecture_rules.json` `"workflows"` |

   Files under `SpinLabApp/Workbench/Workflows/<Name>/`: `Logic/` — ingestion contracts,
   `Ingest<Name>SelectionsUseCase`, `<Name>PackContracts` (`PackConfig` + `PackResult`),
   `<Name>PlotComputation`, renderer; `State/<Name>WorkspaceStore` (`@MainActor @Observable
   final class` conforming to `WorkbenchWorkspaceProviding`); `UI/<Name>WorkspaceView`
   composing `WorkflowWorkspaceLeftColumn` and `WorkflowWorkspaceRightColumn`. Wiring stays
   in shell/registry files; no physics enters the shell.

6. **Controls.** Add the case's `controlsDescriptor` in
   `WorkbenchControlsRegistry.swift` (exhaustive, so it won't compile without it); the
   store's `controlsDescriptor(appState:globalPlotDefaults:)` reuses `standardControlsDescriptor`
   (Cartesian XY) or `heatmapControlsDescriptor` (Heatmap) and adds only its Specific content
   (`WorkbenchSpecificContent`: groups → rows → typed inputs, or a `WorkbenchLeafInput` view).
   Do not place containers or measure width. A new Plot Mode needs its own shared Plot
   component and contract tests first (specs/06 CS-14). Pass the Controls Contract tests and
   `scripts/check_controls_contract.sh`.

7. **Pipeline and plot.** Input Adapter → typed dataset → `<Name>PlotComputation` →
   payload → render path. Assembly layers (parse → dataset → payload) stay separate from Plot
   System layers (payload → output); a workflow never implements colormap, colorbar or canvas
   geometry. The Plot System owns font rendering, ticks and tick-overlap protection, axis and
   label drawing, legend layout, PNG/PDF rendering and layout measurement; the workflow
   renderer owns domain transforms, unit conversion, default labels, workflow controls and
   pack persistence. Example: IV Peak/RMS basis and A→mA display belong to IV.

   **Cartesian XY payload checklist.** Each `WorkbenchPlotSeries` carries `sourceRef`,
   `sampleID` and the `metadata` shared features need. `LegendDimensionResolver` reads only
   metadata; missing metadata is a workflow payload bug — never patch common Plot code to
   recover it. For reordering, set `seriesReorderable: true`; order lives in `TabRenderState`
   through `TabRenderManager` and the pipeline applies it.

8. **Pack, restore, save.**
   - Pack: workflow-owned pack state (source identity, parameters, active view) plus the
     Plot System display-state codec. `PackResult` holds what restore needs to rerender
     without re-ingesting where possible (`ingestionResult` for AHE/IV/XY/3ω, `rtResults` for
     RT, a canonical dataset for AFM; RSM re-reads its source). Never persist rendered
     pixels, layouts or other re-derivable state. Rules: [PACK_RESTORE.md](modules/PACK_RESTORE.md).
   - Save: the Assembly supplies the save metadata projection (title, semantic params,
     source identity, axis labels, metrics); the save use case infers nothing. Cartesian XY
     uses `SaveActiveChartToLibraryUseCase`; a non-Cartesian path gets its own use case
     (RSM, AFM) and is never merged into the Cartesian one. Every store still conforms to
     `ActiveChartProviding`.
   - New controls: decide scope first (global default, workflow, tab, source, sidecar,
     measurement set) and persist in that owner. New pack fields use `decodeIfPresent` with
     safe defaults; migrate a legacy label only when it equals a known old auto label, never
     over a manual override; never change raw data for display units.

9. **Validation.** Run the Assembly's required tests, load the step-1 file and check the
   physics, round-trip pack/restore, confirm no regressions. Boundary check: no colormap,
   colorbar, canvas geometry or reorder logic in the Assembly; no physics in the Plot System;
   no metric names/units derived by save; no pixels, layouts or canvas state in packs;
   reusable capability extracted to a module. *Accepted when* the tests pass and the product
   owner confirms the plot on the representative dataset.

10. **Documentation.** Update the Assembly record, MODULE_BOUNDARIES (new modules or
    boundary corrections) and WORKFLOW_ASSEMBLY (only for a new contract pattern) to describe
    what is implemented. Then follow [AGENTS.md › Change closeout](../../../AGENTS.md#change-closeout).

## [HARD] Main Board Invariants

- Workflows compose `WorkflowWorkspaceLeftColumn` / `WorkflowWorkspaceRightColumn` inside
  the app-wide `AppWorkspaceShell`; never a standalone two-column view.
- `runAnalysis(selectedHitsSnapshot:)` is the analysis entry and commits the trace.
  Cartesian XY restore and every rerender never commit a trace (RSM and AFM restore re-run
  processing and do).
- Analysis consumes the run-scoped `WorkbenchSelectedHitsSnapshot`, never workflow-local
  `cachedSearchResults` as input or canonical search state.
- The physics function owns no running, message, warning or trace state.
- Analysis never mutates search, selection or tab override state.
