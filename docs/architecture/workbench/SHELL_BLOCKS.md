# Workbench - Shell Blocks

> First-read overview of the Workbench: the four-level model, the Main Board (readiness and layout), and where each block of code starts.

## Model

```
Workflow
└── Workflow Assembly
    └── Main Board
        └── Modules
```

- **Workflow** — the analysis type (AHE, IV, RT, XY Rotation, 3ω, RSM, AFM). It is neither the Main Board nor a module.
- **Workflow Assembly** — the workflow-owned semantic contract: identity, data/physics mapping, pipeline, plot semantics, persistence meaning. See [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md); per-workflow records live in `workflows/<id>/ASSEMBLY.md`.
- **Main Board** — the persistent shell. It owns only readiness, layout and module mounting. It reads the active Assembly, mounts or calls modules, and owns no scientific logic and no Assembly content.
- **Module** — a reusable capability with its own canonical state and explicit read surfaces. Default modules are always mounted; optional ones are declared by an Assembly. Ownership and forbidden mutations: [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md).

Adding a workflow: [ADDING_WORKFLOW.md](ADDING_WORKFLOW.md).

## Workflow Dispatch

`WorkbenchWorkflowKind` (7 cases) is the typed identity. `WorkbenchFeatureStore.workflowKind(for:)` is the only mapping from a raw workflow ID to a kind. `WorkflowWorkspaceRegistry.leftContent` / `rightContent` switch on the kind; an ID with no kind shows `NotImplementedWorkflowView`.

## Readiness

Readiness is a derived, read-only, non-persistent projection of module-owned state; it must never become a second canonical state.

`WorkbenchReadinessProjection` (`Shell/State/WorkbenchReadinessProjection.swift`) carries `searchResultCount`, `selectedCount`, `isRunning` and the flags `hasFoundData` / `hasSelectedData`. Result and saved state are not part of it: the result header reads the store directly (below).

`WorkflowWorkspaceActionBar` gates Select All on `hasFoundData`, Analyze on `hasSelectedData`, and shows progress on `isRunning`. These stay direct, outside readiness:

- library-root search preflight and the search-running check in the action bar;
- `store.hasAnalysisResult` for pack-analysis availability in the result header;
- `matchingVaultPack`, `activePackID` and vault saved-state logic;
- Load Pack availability and unsaved-analysis prompts (workflow-local vault behavior).

## Layout

Layout is spatial placement only and is not an architecture layer.

- The app workspace is one stable three-pane `AppWorkspaceShell` (Navigation / Primary / Detail; `Shared/UI/AppWorkspaceShell.swift`). Workflow and area switches replace pane content and keep the same SwiftUI environment and shell identity; no workflow builds its own split container or standalone two-column view.
- `WorkspaceLayoutState` alone persists the left/right preferred widths, and only on completed divider drags. Window resize, layout observation and workflow switches use its pure `layout(for:)` projection and never overwrite those preferences. The center width is derived, never persisted. Guards: `AppWorkspaceShellContractTests`, `WorkspaceLayoutStateContractTests`. Retired `AppColumnShell` / `NSSplitView` designs are not requirements ([incident record](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/WORKBENCH_LAYOUT_OWNERSHIP_AUDIT.md)).
- A workflow view composes `WorkflowWorkspaceLeftColumn(workflowID:store:workbench:controls:searchExtra:leftExtra:actionBarTrailing:)` and `WorkflowWorkspaceRightColumn(workflowID:store:workbench:rightExtra:)`. Its only injection points:

| Injection point | Placement |
|---|---|
| `searchExtra` | inside the search section |
| `actionBarTrailing` | trailing end of the action bar (e.g. the tab picker `WorkbenchWorkflowTabPicker`) |
| `leftExtra` | below the search section, above the hit list |
| `rightExtra` | right column, between the result area and the trace/warning block |

- Controls render in the right column's result area: `WorkflowWorkspaceResultArea` gets the descriptor from `WorkbenchWorkflowKind.controlsDescriptor` (`WorkbenchControlsRegistry.swift`) and mounts `WorkbenchControlsSurface`; Controls rules are in [specs/06](../../../specs/06_WORKBENCH_CONTROLS_UI.md).
- The right column stacks the result area (header, save bars, specific controls, figure pager, plot canvas), `rightExtra`, then `WorkflowWorkspaceStatusBlock` (run trace + warnings). A workflow adds rows of its own to the trace through `runTraceDetails` (none by default).

## Where to Start

One row per block. What a single file does is stated in the comment at its top, or on its main type.

| Block | Responsible for | Start with |
|---|---|---|
| `Workbench/Shell/UI/` | The page every workflow shares: search, hit list, result area, trace and warnings, Measurements overview | `WorkbenchView.swift`, `WorkflowWorkspaceLeftColumn.swift`, `WorkflowWorkspaceRightColumn.swift` |
| `Workbench/Shell/State/` | Search, selection, workflow dispatch, readiness, saved analyses | `WorkbenchFeatureStore.swift`, `WorkflowWorkspaceProvider.swift` |
| `Workbench/Shell/Logic/` | Work any workflow can use: measurement search, saving to the Library, run trace, automatic plots | `SearchWorkflowMeasurementsUseCase.swift`, `SaveActiveChartToLibraryUseCase.swift` |
| `Workbench/Workflows/<Name>/` | One workflow: `Logic/` calculates, `State/` holds the workspace, `UI/` composes the page | `Logic/<Name>PlotComputation.swift`, `State/<Name>WorkspaceStore.swift`, `UI/<Name>WorkspaceView.swift` |
| `Workbench/Plot/` | Drawing: payload to image, controls, legend, export | [PLOT_SYSTEM.md](modules/PLOT_SYSTEM.md), `Pipeline/WorkbenchRenderPipeline.swift` |
| `Workbench/Modules/` | Fits and projections that know no workflow | [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md), the module's `…UseCase.swift` |
