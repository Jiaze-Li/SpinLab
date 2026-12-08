# Workbench Module Capability Map

> Status: reverse lookup map for Gate 8.4 physical-layout work. This document supplements `MODULE_BOUNDARIES.md`; it does not replace ownership authority.

## Purpose

Use this file when the question is capability-first:

```text
I need to change X. Which module owns it? Which doc and source files should I inspect first?
```

This is intentionally different from `MODULE_BOUNDARIES.md`, which is ownership-authority-first. The source directory a file sits in records its region, shell or workflow.

## How to Read This Map

- **Capability / task** is the phrase a developer or agent is likely to search for.
- **Owner** is the architectural owner.
- **Layer** is one of Main Board, Module, Workflow, or cross-domain bridge.
- **Start docs** are the first architecture documents to read.
- **Primary files today** use the current repository layout. Some files are expected to move during Gate 8.4.
- **Target physical home** is the intended location after physical module layout normalization.

If this map conflicts with `MODULE_BOUNDARIES.md`, `MODULE_BOUNDARIES.md` wins.

## Core Routing Table

| Capability / task | Owner | Layer | Start docs | Primary files today | Notes |
|---|---|---|---|---|---|
| Workbench shell composition | Main Board | Main Board | `SHELL_BLOCKS.md`, `MAIN_BOARD_LAYOUT.md`, `MODULE_BOUNDARIES.md` | `Workbench/Shell/State/WorkflowWorkspaceRegistry.swift`, `WorkflowWorkspaceLeftColumn.swift`, `WorkflowWorkspaceRightColumn.swift`, `WorkflowWorkspaceResultArea.swift` | Shell mounts modules and workflow content; it should not own workflow physics. |
| Workflow dispatch / workspace view registration | Main Board / Workflow Assembly | Main Board + Workflow | `WORKFLOW_ASSEMBLY.md`, `WORKFLOW_EXTENSION.md` | `Workbench/Shell/State/WorkflowWorkspaceRegistry.swift`, workflow workspace views | Registry dispatches views; workflow records define semantics. |
| Workbench facade / module wiring | Main Board facade | Main Board | `MODULE_BOUNDARIES.md` | `Workbench/Shell/State/WorkbenchFeatureStore.swift` | Mixed by design today. Do not split without an explicit decision. |
| Main measurement search | Main Search | Common module | `modules/MEASUREMENT_SEARCH.md`, `MODULE_BOUNDARIES.md` | `Workbench/Shell/State/WorkbenchMainSearchRuntime.swift`, `Workbench/Shell/Logic/SearchWorkflowMeasurementsUseCase.swift`, `Shared/Domain/WorkflowSearchModels.swift`, `Workbench/Shell/UI/WorkflowHitRow.swift` | Search returns hits and snapshots; it must not infer workflow physics. |
| Search snapshot consumed by analysis | Main Search + workflow analysis entry | Module + Workflow | `modules/MEASUREMENT_SEARCH.md`, `WORKFLOW_EXTENSION.md` | `Workbench/Shell/State/WorkbenchSearchSnapshot.swift`, workflow stores' `runAnalysis` paths | Analysis must consume run-scoped search/selected-hit snapshots, not workflow-local mirrors as canonical input. |
| Selection / selected IDs | Selection | Common module | `MODULE_BOUNDARIES.md`, `STATE_OWNERSHIP.md` | `Workbench/Shell/State/WorkbenchSelectionRuntime.swift`, `Workbench/Shell/State/WorkbenchSelectedHitsSnapshot.swift`, `Workbench/Shell/State/WorkflowWorkspaceProvider.swift` | Selection owns selected IDs only, not search, ingestion, or physics. |
| Select all denominator | Selection + Main Board facade | Common module + facade | `MODULE_BOUNDARIES.md` | `WorkbenchSelectionRuntime.swift`, `WorkbenchFeatureStore.swift` | Denominator is passed explicitly; do not recompute inside workflow stores. |
| Secondary / auxiliary input search | Secondary Input Search | Optional module | `MODULE_BOUNDARIES.md`, `WORKFLOW_ASSEMBLY.md` | `Workbench/Shell/State/WorkbenchSecondaryInputSearchRuntime.swift`, `ThreeOmegaWorkspaceStore+RTSelection.swift` | Module owns slot state; Workflow Assembly owns the auxiliary file meaning and analysis contribution. |
| Cartesian XY plot payload contract | Plot System | Common module group | `modules/PLOT_SYSTEM.md`, `WORKFLOW_EXTENSION.md` | `Workbench/Plot/Contracts/WorkbenchResultContracts.swift` | Payload carries x/y series arrays, axis mapping, labels, metadata, and capability flags. |
| Render pipeline | Plot System | Common module group | `modules/PLOT_SYSTEM.md` | `Workbench/Plot/Pipeline/WorkbenchRenderPipeline.swift` | Pipeline orchestrates style merge, legend auto-resolution, series reversal/order checks, and PNG output. |
| Legend auto-resolution / automatic legend labels | Plot System distributed legend capability | Common module group | `modules/PLOT_SYSTEM.md`, `WORKFLOW_EXTENSION.md` | `Workbench/Plot/Legend/LegendDimensionResolver.swift`, `Workbench/Plot/Pipeline/WorkbenchRenderPipeline.swift`, `WorkbenchResultContracts.swift` | Resolver reads `WorkbenchPlotSeries.metadata`. It must not parse filenames, sidecars, search hits, or workflow-local state. |
| Manual legend label rename | Plot Controls + Plot Preservation | Common module group | `modules/PLOT_SYSTEM.md`, `STATE_OWNERSHIP.md` | `WorkbenchSeriesOrderPanel.swift`, `TabRenderManager.swift`, `TabRenderState` | Per-series label overrides are tab display state, not workflow physics. |
| Series reorder / curve order | Plot Controls + Plot Preservation + workflow renderer opt-in | Common module + Workflow opt-in | `modules/PLOT_SYSTEM.md`, `WORKFLOW_EXTENSION.md` | `WorkbenchSeriesOrderPanel.swift`, `WorkbenchSeriesOrderKeyResolver.swift`, `TabRenderManager.swift`, workflow plot renderers | Reorderable payloads need stable `sourceRef`; workflow renderer must apply order before render. |
| Series overlay contract | Plot System | Common module group | `modules/PLOT_SYSTEM.md` | `WorkbenchPlotSeriesOverlay.swift`, `WorkbenchRenderPipeline.swift`, `WorkbenchChartRenderer.swift` | Parent-anchored overlays are display-only additions. They must stay out of legend inference, reorder, and stacking semantics. |
| Legend drag position | Plot Canvas + Plot Preservation | Common module group | `modules/PLOT_SYSTEM.md`, `STATE_OWNERSHIP.md` | `WorkbenchPlotCanvas.swift`, `TabRenderManager.swift`, `WorkbenchPlotLayout.swift` | Canvas emits interaction; Plot Preservation owns tab state. |
| Point label visibility | Plot Canvas + Plot Preservation | Common module group | `modules/PLOT_SYSTEM.md` | `WorkbenchPlotCanvas.swift`, `TabRenderManager.swift`, `WorkbenchResultContracts.swift` | Point labels are opt-in display behavior for scatter-like series. |
| Copy PNG | Plot Canvas | Common module group | `modules/PLOT_SYSTEM.md` | `WorkbenchPlotCanvas.swift`, `Workbench/Plot/Contracts/WorkbenchPlotRenderScale.swift` | Copy PNG copies the canvas's current imageData directly; no re-render, no scale menu. Live render defaults to `WorkbenchPlotRenderScale.display` (3x) via the render pipeline. |
| Controls Surface (Common / Plot / Specific) | Plot Controls | Common module group | `specs/06_WORKBENCH_CONTROLS_UI.md`, `modules/PLOT_SYSTEM.md` | `WorkbenchControlsSurface.swift`, `WorkbenchControlsRegistry.swift` | Shared control host; workflow-specific controls enter only as typed Specific content built by the workflow adapter. |
| Font defaults | Global Plot Defaults / Plot System | Common module group | `STATE_OWNERSHIP.md`, `modules/PLOT_SYSTEM.md` | `WorkbenchGlobalPlotDefaultsProviding`, `WorkbenchFeatureStore.swift`, plot controls | Font defaults are shared across workflows, not workflow pack state. |
| Axis range override | Plot Controls + Plot Preservation | Common module group | `modules/PLOT_SYSTEM.md`, `STATE_OWNERSHIP.md` | `WorkbenchAxisRangeControls.swift`, `TabRenderManager.swift`, `WorkbenchPlotLayout.swift` | Axis range is display override, not raw data mutation. |
| Stack offset / stacked chart gap | Workflow Assembly plot semantics + Plot Controls surface | Workflow + module host | `WORKFLOW_ASSEMBLY.md`, `modules/PLOT_SYSTEM.md` | `CartesianXYPlotControls.swift`, workflow stores/renderers | Control surface is shared; applicability and renderer consumption are workflow-owned. |
| Heatmap render path | Plot System heatmap path | Common module group | `modules/PLOT_SYSTEM.md` | `Workbench/Plot/Heatmap/*` | Heatmap is parallel to Cartesian XY; do not extend XY payloads for heatmap data. |
| Dual-axis render path | Plot System dual-axis path | Common module group | `modules/PLOT_SYSTEM.md`, `modules/DUAL_AXIS_CONTROL_CONTRACT.md`, `WORKFLOW_EXTENSION.md` | `Workbench/Plot/DualAxis/DualAxisPlotPayload.swift`, `DualAxisPlotLayout.swift`, `DualAxisChartRenderer.swift`, `DualAxisRenderPipeline.swift` | DualAxis is parallel to Cartesian XY and Heatmap. Must not extend `WorkbenchPlotPayload` for secondary-axis data. Workflow-specific semantics enter only through explicit DualAxis payloads. |
| Dual-axis plot controls / display state | Plot Controls + Plot Preservation | Common module group | `specs/06_WORKBENCH_CONTROLS_UI.md`, `modules/PLOT_SYSTEM.md`, `STATE_OWNERSHIP.md` | not implemented yet | Owns title/X/left-Y/right-Y label override, X/left-Y/right-Y range override, left/right series style, marker policy, and axis color policy for DualAxis charts. Must read captured display snapshots; must not infer workflow physics. |
| RSM heatmap payload construction | RSM Workflow Assembly | Workflow | `workflows/rsm/DRAFT_ASSEMBLY.md`, `modules/PLOT_SYSTEM.md` | RSM heatmap payload builder / RSM workspace files | RSM supplies scientific grid data; Plot System renders heatmap. |
| Pack save / restore lifecycle | Pack Restore | Common module + workflow pack contracts | `modules/PACK_RESTORE.md`, `STATE_OWNERSHIP.md` | `Workbench/Shell/State/AnalysisVault.swift`, `Shared/Domain/AnalysisPack.swift`, workflow pack contracts | Restore is cross-module orchestration; workflow pack result must include ingestion result. |
| Workflow pack config/result | Workflow Assembly | Workflow | `WORKFLOW_EXTENSION.md`, `modules/PACK_RESTORE.md` | `<Workflow>PackContracts.swift` | Workflow owns what its pack means; common Pack Restore owns lifecycle. |
| Save active chart to Library | Save module / Workbench-to-Library bridge | Cross-domain bridge | `MODULE_BOUNDARIES.md`, Library artifact docs | `Workbench/Shell/Logic/SaveActiveChartToLibraryUseCase.swift`, `PersistChartArtifactUseCase.swift`, `PersistMeasurementDataUseCase.swift`, `WorkbenchResultContracts.swift` | Workbench generates artifacts; Library owns storage namespace and cleanup invariants. |
| Active chart provider | Save + Plot output bridge | Common module / provider | `modules/PACK_RESTORE.md`, `modules/PLOT_SYSTEM.md` | `ActiveChartProviding`, workflow stores | Provider surfaces chart data without giving Save ownership of plot state. |
| Warning log / user-visible warnings | Warning Display / Run Trace | Common module | `MODULE_BOUNDARIES.md`, `WORKFLOW_EXTENSION.md` | warning/run-trace provider files, workflow stores | Physics-specific warning causes belong to workflow; display/run-trace state belongs to module. |
| Analysis lifecycle / runAnalysis state | Analysis Lifecycle | Common module / workflow entry | `WORKFLOW_EXTENSION.md`, `MODULE_BOUNDARIES.md` | workflow stores' `runAnalysis`, shared run trace providers | Existing docs treat running/message/warning/trace as non-physics lifecycle state. |
| Workflow-specific parsing | Workflow Assembly | Workflow | workflow assembly docs, `WORKFLOW_EXTENSION.md` | workflow parsers / ingestion use cases | Parser meaning belongs to workflow. |
| Workflow-specific plot renderer | Workflow Assembly | Workflow | workflow assembly docs, `WORKFLOW_EXTENSION.md` | `AHEPlotRenderer`, `XYRotationPlotRenderer`, `ThreeOmegaPlotRenderer`, `IVPlotRenderer`, `RTPlotRenderer` | Renderer owns domain transform and data-to-module-payload conversion. |
| Generic power-law fit use case | PowerLawFit | Optional module | `modules/POWER_LAW_FIT.md`, `MODULE_BOUNDARIES.md` | `Workbench/Modules/PowerLawFit/*` | Reusable numeric fit engine; no IV, workflow, unit, channel, or rendering semantics. |
| Workflow-specific title template | Workflow Assembly + Plot Preservation override layer | Workflow + module | `WORKFLOW_ASSEMBLY.md`, `modules/PLOT_SYSTEM.md` | workflow stores, `WorkbenchTitleResolver`, `TabRenderManager` | Default template is workflow-owned; inline override is tab state. |
| Workflow registration | Workflow Assembly + Main Board | Workflow + Main Board | `WORKFLOW_EXTENSION.md`, `WORKFLOW_ASSEMBLY.md` | `WorkflowKey.swift`, `WorkflowDefinition.swift`, `WorkflowRegistry.swift`, `WorkflowWorkspaceRegistry.swift` | Rule Book id is canonical; workspace registry mounts implementation. |
| Library sidecar / condition projection | Library/Inbox boundary + Main Search | Cross-domain bridge | `modules/MEASUREMENT_SEARCH.md`, Library sidecar docs | `SpinLabFileSidecar.swift`, `WorkflowSearchModels.swift`, search use case | Search consumes sidecar fields; Workbench must not become sidecar schema owner. |

## Capability Search Keywords

Use these synonyms when searching this map or the repository:

| Search phrase | Prefer this capability row |
|---|---|
| auto legend, legend guess, legend dimension, legend labels | Legend auto-resolution / automatic legend labels |
| curve order, reorder curves, series order, stacked order | Series reorder / curve order |
| drag legend, legend position | Legend drag position |
| copy image, export PNG, scale PNG | Copy PNG |
| selected files, select all, denominator | Selection / selected IDs; Select all denominator |
| auxiliary input, secondary file, RT input for 3ω | Secondary / auxiliary input search |
| pack, restore, analysis pack, reload chart | Pack save / restore lifecycle |
| save chart, save metric, Library artifact | Save active chart to Library |
| heatmap, colorbar, colormap, grid render | Heatmap render path |
| dual-axis, two y axes, secondary y axis, left/right y axis | Dual-axis render path; Dual-axis plot controls / display state |
| workflow renderer, x/y units, plot semantics | Workflow-specific plot renderer |
| file parser, ingestion, raw data columns | Workflow-specific parsing |

## Gate 8.4 Usage Rule

Before moving a file, use this map to classify its capability and owner.

A Gate 8.4 move-only commit should state:

```text
Capability: <row name from this map>
Owner: <owner from this map>
Target home: <target physical home>
Behavior change: none
```

If the file does not fit any row, do not guess. Add or revise a capability row first, then perform the move in a later commit.
