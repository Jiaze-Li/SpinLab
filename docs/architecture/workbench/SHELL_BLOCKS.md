# Workbench - Workflow, Assembly, Main Board, Modules

> First-read architecture overview for the Workbench shell.

## Purpose

This document names the stable top-level model. Detailed contracts live in:

- [MAIN_BOARD_READINESS.md](MAIN_BOARD_READINESS.md)
- [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md)
- [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md)
- [WORKFLOW_EXTENSION.md](WORKFLOW_EXTENSION.md)
- [WORKBENCH_ROADMAP.md](WORKBENCH_ROADMAP.md)
- [MAIN_BOARD_LAYOUT.md](MAIN_BOARD_LAYOUT.md) - implementation-level placement notes only
- `modules/`

## Architecture Model

```
Workflow
└── Workflow Assembly
    └── Main Board
        └── Modules
```

## Workflow

A workflow is the analysis title / analysis type. Examples include AHE, XY Rotation, 3ω, and future SOT.
It is not the Main Board and not a module.

## Workflow Assembly

A Workflow Assembly is the workflow-owned semantic contract for one workflow. It declares workflow-specific differences, overrides, contracts, and ownership; common Main Board and default module behavior stay out of Assembly. Adding a workflow means adding a new Workflow Assembly under that workflow's own docs.

It declares:

- Workflow identity / search hints
- Data / physics mapping
- Analysis pipeline
- Optional workflow contributions
- Plot semantics / overrides
- Validation / warning policy
- Persistence / pack-restore metadata
- Required behavior tests

It does not own:

- Main Board layout
- Readiness
- Search logic
- Selection logic
- Analyze lifecycle logic
- Save / Pack implementation
- Plot module internals

## Modules

A Module is a reusable capability with explicit ownership and read surfaces. Default modules are always present. Optional panels or contributions are declared by the active Workflow Assembly and mounted by the Main Board. Ownership, forbidden mutations, and module-specific boundaries live in [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md).

## Main Board

The Main Board is the persistent Workbench shell. It owns only readiness, layout, and module mounting. It reads the active Workflow Assembly, mounts or calls modules, and coordinates shell-level decisions across the mounted modules. It does not own scientific workflow logic or workflow assembly content.

## Layout

Layout is pure spatial structure: where things appear. It is implementation-level only. Injection points are shell implementation details, not formal architecture layers. Slot, Region, and Mount Surface are not part of the stable model.

The app-wide workspace is a stable three-pane `AppWorkspaceShell` (Navigation / Primary / Detail), not a new split container for each workflow. Workflow and area switches replace pane *content*, preserving the same SwiftUI environment and shell identity. `WorkspaceLayoutState` alone persists the left/right user-preferred widths on completed divider drags; window resize, layout observation, and workflow switches use its pure `layout(for:)` projection and never overwrite those preferences. The center pane width is derived, not persisted.

Current implementation: `Sources/SpinLabApp/UI/AppWorkspaceShell.swift` and `WorkspaceLayoutState.swift`; regression coverage: `Tests/SpinLabAppTests/AppWorkspaceShellContractTests.swift` and `WorkspaceLayoutStateContractTests.swift`. The [layout ownership incident record](WORKBENCH_LAYOUT_OWNERSHIP_AUDIT.md) explains the historical split reconstruction and unbounded AppKit correction-loop failures; its retired `AppColumnShell`/`NSSplitView` APIs are **not** current requirements.

## Cross-Links

- [Main Board Readiness](MAIN_BOARD_READINESS.md)
- [Module Boundaries](MODULE_BOUNDARIES.md)
- [Workflow Assembly](WORKFLOW_ASSEMBLY.md)
- [Workflow Extension](WORKFLOW_EXTENSION.md)
- [Workbench Roadmap](WORKBENCH_ROADMAP.md)
- [Main Board layout notes](MAIN_BOARD_LAYOUT.md)
- `modules/MEASUREMENT_SEARCH.md`
- `history/gate7/SELECTION_DENOMINATOR_AUDIT.md`
- `modules/PLOT_SYSTEM.md`
- `modules/PACK_RESTORE.md`
- `workflows/three-omega/THREE_OMEGA_PHYSICS.md`

## Code Map

- `Sources/SpinLabApp/Features/Workbench/WorkflowWorkspaceLeftColumn.swift` — composes the shared left workspace column around search, controls, and results
- `Sources/SpinLabApp/Features/Workbench/SelectedHitsLayout.swift` — pure responsive width policy computing the Selected Hits pane width from the current Primary pane width
- `Sources/SpinLabApp/Features/Workbench/WorkflowWorkspaceSearchSection.swift` — mounts the search field, library-root line, and search-adjacent slot content
- `Sources/SpinLabApp/Features/Workbench/WorkflowWorkspaceActionBar.swift` — routes search, selection, analyze, and pack-load actions from the shared action row
- `Sources/SpinLabApp/Features/Workbench/WorkflowWorkspaceResultsList.swift` — renders the searchable hit list and empty-state messaging
- `Sources/SpinLabApp/Features/Workbench/SelectedHitsTray.swift` — compact tray panel showing selected hit display cards after search results change, with per-row remove and basket clear
- `Sources/SpinLabApp/Features/Workbench/WorkbenchStandardControlsAdapter.swift` — reads a Cartesian XY workflow store and builds the shared Controls Surface descriptor (AHE, IV, RT, XY Rotation, 3ω)
- `Sources/SpinLabApp/Features/Workbench/WorkbenchHeatmapControlsAdapter.swift` — reads a Heatmap workflow store and builds the shared Controls Surface descriptor (AFM, RSM)
- `Sources/SpinLabApp/Features/Workbench/HeatmapTitleResolution.swift` — resolves the Heatmap title (manual title, then Title Template through the shared resolver, then the source default) and lists the template tokens the data supports
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaSpecificControls.swift` — 3ω's Controls adapter (Plot Mode per tab) and Specific content (Transport Geometry, Fit Range, RAHE Method, Auxiliary Input)
- `Sources/SpinLabApp/Features/Workbench/WorkflowWorkspaceRightColumn.swift` — composes the shared right workspace column around results, traces, warnings, and workflow extras
- `Sources/SpinLabApp/Features/Workbench/WorkflowWorkspaceResultArea.swift` — wires result header, pack loading, and plot canvas presentation for the shared result stack
- `Sources/SpinLabApp/Features/Workbench/WorkbenchLoadPackPopover.swift` — presents saved-analysis loading and vault-row editing in the shared pack popover
- `Sources/SpinLabApp/Features/Workbench/WorkbenchWarningPanel.swift` — renders the shared warning log disclosure and empty-state panel
- `Sources/SpinLabApp/Features/Workbench/WorkflowWorkspaceStatusBlock.swift` — composes the shared lower-right trace and warning block
- `Sources/SpinLabApp/Features/Workbench/WorkbenchPlotActionStrip.swift` — shared Clear Plot action strip mounted inside the shared result header
- `Sources/SpinLabApp/Features/Workbench/AHEWorkspaceStore.swift` — owns AHE selection, plot, warning, pack, and render state
- `Sources/SpinLabApp/Features/Workbench/AHEWorkspaceView.swift` — mounts the AHE workflow shell and workflow-specific panels
- `Sources/SpinLabApp/Features/Workbench/AHESpecificPlotControls.swift` — AHE's Controls adapter and Specific content (Metric Overrides: Hc and R_AHE pre-persist overrides)
- `Sources/SpinLabApp/Features/Workbench/AHEWorkspaceStore+ResultCandidates.swift` — builds per-Sample Hc / R_AHE assignment offers from the latest run and judges whether a candidate is still current
- `Sources/SpinLabApp/Features/Workbench/AHEWorkspaceStore+FormalPlot.swift` — gives the AHE workspace its formal Plot save, replace and Open-target behaviour on standard Datasets
- `Sources/SpinLabApp/Features/Workbench/AHEResultAssignmentSection.swift` — AHE results area listing each Sample's Hc / R_AHE with an explicit "Write to Sample Result…" action
- `Sources/SpinLabApp/Features/Workbench/AHEResultAssignmentSheet.swift` — confirmation panel: pick Definition and value, see unit conversion and old→new, then write through the Result service
- `Sources/SpinLabApp/Features/Workbench/OverlaySnapshot.swift` — stores decoupled overlay pack data for RAHE rendering
- `Sources/SpinLabApp/Features/Workbench/WorkbenchActiveTabPersistence.swift` — stable tab IDs and the single tab-change entry for remembering each workflow's active tab
- `Sources/SpinLabApp/Features/Workbench/IVWorkspaceStore.swift` — owns IV analysis, pack, and render state for the IV workflow assembly
- `Sources/SpinLabApp/Features/Workbench/IVWorkspaceView.swift` — mounts the IV workflow shell and workflow-specific control content
- `Sources/SpinLabApp/Features/Workbench/IVSpecificPlotControls.swift` — IV's Controls adapter and Specific content (Input, Channel Assignment, Fitting, Angular Analysis)
- `Sources/SpinLabApp/Features/Workbench/IVPowerLawFitAdapter.swift` — IV-owned adapter wiring the generic PowerLawFit module and WorkbenchPlotSeriesOverlay contract into IV: channel selection, Peak/RMS + A→mA/V→mV conversion, IV harmonic labels, and overlay projection
- `Sources/SpinLabApp/Features/Workbench/IVAngularFitAdapter.swift` — IV-owned adapter wiring the generic AngularFit module and WorkbenchPlotSeriesOverlay contract into the Angular plot: builds a fit-line overlay anchored to the existing Angular scatter series, additive-only
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaRenderedPlots.swift` — carries rendered 3ω plot images, layouts, and pipeline warnings
- `Sources/SpinLabApp/Features/Workbench/RTWorkbenchTab.swift` — defines RT tab identities and stable persistence keys
- `Sources/SpinLabApp/Features/Workbench/RTWorkspaceStore.swift` — owns RT analysis, pack, render, and save state for the RT workflow assembly
- `Sources/SpinLabApp/Features/Workbench/RTWorkspaceStore+FormalPlot.swift` — gives the RT workspace its formal Plot input capture and Open-target restore on standard Datasets
- `Sources/SpinLabApp/Features/Workbench/XYCurvesFormalPlotSaving.swift` — shares formal XY-curves Plot save, replace and retry identity between the workflows that store that format
- `Sources/SpinLabApp/Features/Workbench/RTWorkspaceView.swift` — mounts the RT workflow shell and workflow-specific plot controls
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkbenchTab.swift` — defines 3ω tab identities and stable persistence keys
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+Analysis.swift` — runs 3ω selection ingestion, rendering, and trace capture
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+FitRanges.swift` — manages 3ω fit range rows
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+ManifestCache.swift` — builds 3ω manifest payloads from rendered analysis state
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+Pack.swift` — builds 3ω pack configs, results, and overlays
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+Persistence.swift` — saves the active 3ω chart to Library
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+Plotting.swift` — keeps 3ω series ordering and render-order helpers
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+RTSelection.swift` — manages 3ω RT search selection and sidecar rebuilds
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+RelatedCharts.swift` — refreshes 3ω related-chart caches from library indices
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+DualAxisControls.swift` — bridges 3ω temperature-dependence results into DualAxis tab controls and manifest-free tab outputs
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+Rendering.swift` — rerenders 3ω tabs and scaling outputs from cached state
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+Scaling.swift` — runs 3ω scaling analysis from geometry and fit ranges
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore+Selection.swift` — owns 3ω selection clearing and search-hit toggling
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceStore.swift` — owns core 3ω workspace state, analysis lifecycle, and caches
- `Sources/SpinLabApp/Features/Workbench/ThreeOmegaWorkspaceView.swift` — mounts the 3ω workflow shell and workflow-specific panels
- `Sources/SpinLabApp/Features/Workbench/WorkbenchEnvironment.swift` — carries the workbench file-system and library access dependencies
- `Sources/SpinLabApp/Features/Workbench/WorkbenchRunTraceProviding.swift` — defines the workspace-level read surface for the most recent run trace
- `Sources/SpinLabApp/Features/Workbench/WorkbenchReadAdapter.swift` — projects workspace state into a read-only shell-facing snapshot
- `Sources/SpinLabApp/Features/Workbench/WorkbenchResultHeaderShell.swift` — renders the shared result header, Clear Plot action strip, and save actions
- `Sources/SpinLabApp/Features/Workbench/FormalPlotSaveBar.swift` — shows the New Plot and Replace Plot actions with the recommended default and the reason when saving is unavailable
- `Sources/SpinLabApp/Features/Workbench/FormalPlotSelectorSheet.swift` — shared searchable Plot Selector that groups replaceable plots by relevance and confirms the old-to-new replacement
- `Sources/SpinLabApp/Features/Workbench/AFMWorkspaceStore+FormalPlot.swift` — gives the AFM workspace its formal Plot save, replace and Open-target behaviour
- `Sources/SpinLabApp/Features/Workbench/WorkbenchTracePanel.swift` — renders the shared run-trace disclosure
- `Sources/SpinLabApp/Features/Workbench/WorkbenchMeasurementsPanel.swift` — renders SampleWorkTracker summaries as a GroupBox panel with refresh, loading, error, and empty states
- `Sources/SpinLabApp/Features/Workbench/WorkbenchMeasurementsSampleRow.swift` — renders one SampleWorkSummary row: display title, per-workflow cells, and unknown-workflow warning
- `Sources/SpinLabApp/Features/Workbench/WorkbenchMeasurementsWorkflowCell.swift` — renders one WorkflowWorkSummary as a status badge (noData/todo/partial/done) with compact file count
- `Sources/SpinLabApp/Features/Workbench/WorkbenchView.swift` — Workbench root shows WorkbenchMeasurementsPanel directly; workflow child selections open the corresponding workspace
- `Sources/SpinLabApp/Features/Workbench/WorkflowHitRow.swift` — renders the shared search-result row
- `Sources/SpinLabApp/Features/Workbench/WorkflowWorkspaceProvider.swift` — defines workspace-view and shell-facing workbench contracts
- `Sources/SpinLabApp/Features/Workbench/WorkbenchSaveCoordinating.swift` — shared async save orchestration protocol; owns the common Task body (outcome, trace, message, refreshRelatedCharts) and the per-workflow didCompleteSave hook
- `Sources/SpinLabApp/Features/Workbench/WorkflowWorkspaceRegistry.swift` — dispatches workflow IDs to workspace views
- `Sources/SpinLabApp/Features/Workbench/WorkbenchControlsRegistry.swift` — declares each workflow kind's Plot Modes and its Controls adapter dispatch (exhaustive) for the Controls Contract (`specs/06_WORKBENCH_CONTROLS_UI.md`)
- `Sources/SpinLabApp/Features/Workbench/NotImplementedWorkflowView.swift` — placeholder view rendered when a Rule Book workflow is recognized but has no workspace implementation yet
- `Sources/SpinLabApp/Features/Workbench/XYRotationWorkspaceStore.swift` — owns XY Rotation search, analysis, and render state
- `Sources/SpinLabApp/Features/Workbench/XYRotationWorkspaceView.swift` — mounts the XY Rotation workflow shell through the shared Controls Surface
- `Sources/SpinLabApp/Features/Workbench/RSMWorkspaceStore.swift` — owns RSM search, file parsing, heatmap payload build, and render state; passes nil layout to canvas
- `Sources/SpinLabApp/Features/Workbench/XYRotationSpecificControls.swift` — XY Rotation's Controls adapter and Specific content (Data Correction, Plot Annotation, per-file φ calibration)
- `Sources/SpinLabApp/Features/Workbench/RSMWorkspaceView.swift` — mounts the RSM workflow shell through the shared Controls Surface
- `Sources/SpinLabApp/Features/Workbench/RSMSpecificControls.swift` — RSM's Controls adapter and Specific content (View Selection with HL/KL/HK, RSM axis controls)
- `Sources/SpinLabApp/Features/Workbench/AFMWorkspaceStore.swift` — owns AFM search, IBW ingestion, processing (Plane Level/Line Flatten/Zero), heatmap payload build, and render state; passes nil layout to canvas
- `Sources/SpinLabApp/Features/Workbench/AFMWorkspaceView.swift` — mounts the AFM workflow shell through the shared Controls Surface
- `Sources/SpinLabApp/Features/Workbench/AFMPlotControls.swift` — AFM's Controls adapter and Specific content (Data Channel, Processing, Plot Decoration/Scale Bar)
