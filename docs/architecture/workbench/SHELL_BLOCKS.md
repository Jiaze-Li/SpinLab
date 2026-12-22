# Workbench - Shell Blocks

> First-read overview of the Workbench: the four-level model, the Main Board (readiness and layout), and the code map of every Shell and Workflow Swift file.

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

`WorkbenchReadinessProjection` (`Shell/State/WorkbenchReadAdapter.swift`) carries `searchResultCount`, `selectedCount`, `isRunning` and the flags `hasFoundData` / `hasSelectedData`. Result and saved state are not part of it: the result header reads the store directly (below).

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
- The right column stacks the result area (header, save bars, specific controls, figure pager, plot canvas), `rightExtra`, then `WorkflowWorkspaceStatusBlock` (run trace + warnings).

## Code Map

- `Sources/SpinLabApp/Workbench/Shell/UI/WorkflowWorkspaceLeftColumn.swift` — composes the shared left workspace column around search, controls, and results
- `Sources/SpinLabApp/Workbench/Shell/Logic/FormalPlotCommitting.swift` — commits every Workbench formal Plot (New / Replace) and states when a single-figure store may save
- `Sources/SpinLabApp/Workbench/Shell/Logic/FormalPlotSaveMode.swift` — says whether a formal Plot save makes a new Plot or replaces a chosen one
- `Sources/SpinLabApp/Workbench/Shell/State/FormalPlotSaving.swift` — what a store offers so the shell shows the formal Plot save actions
- `Sources/SpinLabApp/Workbench/Shell/Logic/SelectedHitsLayout.swift` — pure responsive width policy computing the Selected Hits pane width from the current Primary pane width
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkflowWorkspaceSearchSection.swift` — mounts the search field, library-root line, and search-adjacent slot content
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkflowWorkspaceActionBar.swift` — routes search, selection, analyze, and pack-load actions from the shared action row
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkflowWorkspaceResultsList.swift` — renders the unified batch → sample → device data pane tree (with "All devices" selection row) and empty-state messaging
- `Sources/SpinLabApp/Workbench/Shell/Logic/WorkbenchDataPaneTree.swift` — pure grouping of search hits into the batch → sample → device data pane tree
- `Sources/SpinLabApp/Workbench/Shell/UI/SelectedHitsTray.swift` — compact tray panel showing selected hit display cards after search results change, with per-row remove and basket clear
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchStandardControlsAdapter.swift` — reads a Cartesian XY workflow store and builds the shared Controls Surface descriptor (AHE, IV, RT, XY Rotation, 3ω)
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchHeatmapControlsAdapter.swift` — reads a Heatmap workflow store and builds the shared Controls Surface descriptor (AFM, RSM)
- `Sources/SpinLabApp/Workbench/Shell/Logic/HeatmapTitleResolution.swift` — resolves the name of a saved Heatmap Plot (manual title, then a stored Title Template through the shared resolver, then the source default); the Workbench draws no title (specs/06 CS-9)
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/UI/ThreeOmegaSpecificControls.swift` — 3ω's Controls adapter (Plot Mode per tab) and Specific content (Transport Geometry, Fit Range, RAHE Method, Auxiliary Input)
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkflowWorkspaceRightColumn.swift` — composes the shared right workspace column around results, traces, warnings, and workflow extras
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkflowWorkspaceResultArea.swift` — wires result header, pack loading, and plot canvas presentation for the shared result stack
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchFigurePager.swift` — pages up and down through a figure set above the canvas
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchLoadPackPopover.swift` — presents saved-analysis loading and vault-row editing in the shared pack popover
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchWarningPanel.swift` — renders the shared warning log disclosure and empty-state panel
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkflowWorkspaceStatusBlock.swift` — composes the shared lower-right trace and warning block
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchPlotActionStrip.swift` — shared Clear Plot action strip mounted inside the shared result header
- `Sources/SpinLabApp/Workbench/Workflows/AHE/State/AHEWorkspaceStore.swift` — owns AHE selection, display, warning, pack, and result state and calls AHEPlotComputation for what a run computes
- `Sources/SpinLabApp/Workbench/Workflows/AHE/UI/AHEWorkspaceView.swift` — mounts the AHE workflow shell and workflow-specific panels
- `Sources/SpinLabApp/Workbench/Workflows/AHE/UI/AHESpecificPlotControls.swift` — AHE's Controls adapter and Specific content (Metric Overrides: Hc and R_AHE pre-persist overrides)
- `Sources/SpinLabApp/Workbench/Workflows/AHE/State/AHEWorkspaceStore+ResultCandidates.swift` — builds per-Sample Hc / R_AHE assignment offers from the latest run and judges whether a candidate is still current
- `Sources/SpinLabApp/Workbench/Workflows/AHE/State/AHEWorkspaceStore+FormalPlot.swift` — gives the AHE workspace its formal Plot save, replace and Open-target behaviour on standard Datasets
- `Sources/SpinLabApp/Workbench/Workflows/AHE/UI/AHEResultAssignmentSection.swift` — AHE results area listing each Sample's Hc / R_AHE with an explicit "Write to Sample Result…" action
- `Sources/SpinLabApp/Workbench/Shell/UI/SampleResultAssignmentSheet.swift` — confirmation panel: pick Definition and value, see unit conversion and old→new, then write through the Result service
- `Sources/SpinLabApp/Workbench/Shell/State/SampleResultAssignmentHost.swift` — what a Workbench store gives the Sample Result panel
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchActiveTabPersistence.swift` — stable tab IDs and the single tab-change entry for remembering each workflow's active tab
- `Sources/SpinLabApp/Workbench/Workflows/IV/State/IVWorkspaceStore.swift` — owns IV search, pack, and display state and calls IVPlotComputation for plot data
- `Sources/SpinLabApp/Workbench/Workflows/IV/UI/IVWorkspaceView.swift` — mounts the IV workflow shell and workflow-specific control content
- `Sources/SpinLabApp/Workbench/Workflows/IV/UI/IVSpecificPlotControls.swift` — IV's Controls adapter and Specific content (Input, Channel Assignment, Fitting, Angular Analysis)
- `Sources/SpinLabApp/Workbench/Workflows/IV/State/IVPowerLawFitAdapter.swift` — IV-owned adapter wiring the generic PowerLawFit module and WorkbenchPlotSeriesOverlay contract into IV: channel selection, Peak/RMS + A→mA/V→mV conversion, IV harmonic labels, and overlay projection
- `Sources/SpinLabApp/Workbench/Workflows/IV/State/IVAngularFitAdapter.swift` — IV-owned adapter wiring the generic AngularFit module and WorkbenchPlotSeriesOverlay contract into the Angular plot: builds a fit-line overlay anchored to the existing Angular scatter series, additive-only
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaRenderedPlots.swift` — carries rendered 3ω plot images, layouts, and pipeline warnings
- `Sources/SpinLabApp/Workbench/Workflows/RT/State/RTWorkbenchTab.swift` — defines RT tab identities and stable persistence keys
- `Sources/SpinLabApp/Workbench/Workflows/RT/State/RTWorkspaceStore.swift` — owns RT analysis, pack, render, and save state for the RT workflow assembly
- `Sources/SpinLabApp/Workbench/Workflows/RT/State/RTWorkspaceStore+FormalPlot.swift` — gives the RT workspace its formal Plot input capture and Open-target restore on standard Datasets
- `Sources/SpinLabApp/Workbench/Shell/Logic/XYCurvesFormalPlotSaving.swift` — shares formal XY-curves Plot save, replace and retry identity between the workflows that store that format
- `Sources/SpinLabApp/Workbench/Workflows/RT/UI/RTWorkspaceView.swift` — mounts the RT workflow shell and workflow-specific plot controls
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaBatchPlotRun.swift` — plots one inbox batch's 3ω Datasets with the applied plot settings and reports each figure
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaReadOnlyAnalysis.swift` — read-only JSON evidence for explicitly selected 3ω Datasets, Sources or Samples
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaResearchRecompute.swift` — recomputes a saved research update's numbers from the Datasets it recorded and lists every number that changed
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaExtractionTable.swift` — reads selected 3ω Datasets and writes R_AHE by HFE, by WA and Hc as one table file with a short summary
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaStandardFigureRun.swift` — reads selected 3ω Datasets, draws their loop figures with the shared pipeline and writes figures, curve values, a contact sheet and report into a folder
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkbenchTab.swift` — defines 3ω tab identities and stable persistence keys
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Analysis.swift` — runs 3ω selection ingestion, rendering, and trace capture
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+FitRanges.swift` — manages 3ω fit range rows
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+ManifestCache.swift` — builds 3ω manifest payloads from rendered analysis state
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Pack.swift` — builds and restores 3ω pack configs and results
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Persistence.swift` — saves the active 3ω chart to Library
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Plotting.swift` — keeps 3ω series ordering and render-order helpers
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+RTSelection.swift` — manages 3ω RT search selection and sidecar rebuilds
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+RelatedCharts.swift` — refreshes 3ω related-chart caches from library indices
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+DualAxisControls.swift` — bridges 3ω temperature-dependence results into DualAxis tab controls and manifest-free tab outputs
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Rendering.swift` — rerenders 3ω tabs and scaling outputs from cached state
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaRendererGlobalSettings.swift` — captures the rendering settings shared by all 3ω tabs for off-main rendering
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Scaling.swift` — runs 3ω scaling analysis from geometry and fit ranges
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore+Selection.swift` — owns 3ω selection clearing and search-hit toggling
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaWorkspaceStore.swift` — owns core 3ω workspace state, analysis lifecycle, and caches
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/UI/ThreeOmegaWorkspaceView.swift` — mounts the 3ω workflow shell and workflow-specific panels
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchEnvironment.swift` — carries the workbench file-system and library access dependencies
- `Sources/SpinLabApp/Workbench/Shell/Logic/WorkbenchRunTraceProviding.swift` — defines the workspace-level read surface for the most recent run trace
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchReadAdapter.swift` — projects workspace state into a read-only shell-facing snapshot
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchResultHeaderShell.swift` — renders the shared result header, Clear Plot action strip, and save actions
- `Sources/SpinLabApp/Workbench/Shell/UI/FormalPlotSaveBar.swift` — shows the New Plot and Replace Plot actions with the recommended default and the reason when saving is unavailable
- `Sources/SpinLabApp/Workbench/Shell/UI/FormalPlotSelectorSheet.swift` — shared searchable Plot Selector that groups replaceable plots by relevance and confirms the old-to-new replacement
- `Sources/SpinLabApp/Workbench/Workflows/AFM/State/AFMWorkspaceStore+FormalPlot.swift` — gives the AFM workspace its formal Plot save, replace and Open-target behaviour
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchTracePanel.swift` — renders the shared run-trace disclosure
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchMeasurementsPanel.swift` — renders SampleWorkTracker summaries as a GroupBox panel with refresh, loading, error, and empty states
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchMeasurementsSampleRow.swift` — renders one SampleWorkSummary row: display title, per-workflow cells, unknown-workflow warning and the 3ω coverage block
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchThreeOmegaBatchOverviewSection.swift` — displays scoped 2ω / 3ω batch-screening differences across Samples and hands off scoped Datasets to the 3ω Workbench
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchThreeOmegaCoverageView.swift` — shows one Sample's 3ω coverage facts and next-measurement options with their basis (display only)
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchMeasurementsWorkflowCell.swift` — renders one WorkflowWorkSummary as a status badge (noData/todo/partial/done) with compact file count; a cell with data is a button that opens that workflow with the sample selected and analyzed
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchView.swift` — Workbench root shows WorkbenchMeasurementsPanel directly; workflow child selections open the corresponding workspace
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkflowHitRow.swift` — renders the shared search-result row
- `Sources/SpinLabApp/Workbench/Shell/State/WorkflowWorkspaceProvider.swift` — defines workspace-view and shell-facing workbench contracts
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchWarningRecord.swift` — records a Workbench's warnings with its run trace and saved Plot parameters
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSaveCoordinating.swift` — shared async save orchestration protocol; owns the common Task body (outcome, trace, message, refreshRelatedCharts) and the per-workflow didCompleteSave hook
- `Sources/SpinLabApp/Workbench/Shell/State/WorkflowWorkspaceRegistry.swift` — dispatches workflow IDs to workspace views
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchControlsRegistry.swift` — declares each workflow kind's Plot Modes and its Controls adapter dispatch (exhaustive) for the Controls Contract (`specs/06_WORKBENCH_CONTROLS_UI.md`)
- `Sources/SpinLabApp/Workbench/Shell/UI/NotImplementedWorkflowView.swift` — placeholder view rendered when a Rule Book workflow is recognized but has no workspace implementation yet
- `Sources/SpinLabApp/Workbench/Workflows/XYRotation/State/XYRotationWorkspaceStore.swift` — owns XY Rotation search and display state and calls XYRotationPlotComputation for plot data
- `Sources/SpinLabApp/Workbench/Workflows/XYRotation/UI/XYRotationWorkspaceView.swift` — mounts the XY Rotation workflow shell through the shared Controls Surface
- `Sources/SpinLabApp/Workbench/Workflows/RSM/State/RSMWorkspaceStore.swift` — owns RSM search, file loading, view and display state; calls RSMPlotComputation and passes nil layout to canvas
- `Sources/SpinLabApp/Workbench/Workflows/RSM/State/RSMWorkspaceStore+FormalPlot.swift` — says what RSM saves as a formal Plot and how it is encoded
- `Sources/SpinLabApp/Workbench/Workflows/XYRotation/UI/XYRotationSpecificControls.swift` — XY Rotation's Controls adapter and Specific content (Data Correction, Plot Annotation, per-file φ calibration)
- `Sources/SpinLabApp/Workbench/Workflows/RSM/UI/RSMWorkspaceView.swift` — mounts the RSM workflow shell through the shared Controls Surface
- `Sources/SpinLabApp/Workbench/Workflows/RSM/UI/RSMSpecificControls.swift` — RSM's Controls adapter and Specific content (View Selection with HL/KL/HK, RSM axis controls)
- `Sources/SpinLabApp/Workbench/Workflows/AFM/State/AFMWorkspaceStore.swift` — owns AFM search, IBW ingestion, processing (Plane Level/Line Flatten/Zero), heatmap payload build, and render state; passes nil layout to canvas
- `Sources/SpinLabApp/Workbench/Workflows/AFM/UI/AFMWorkspaceView.swift` — mounts the AFM workflow shell through the shared Controls Surface
- `Sources/SpinLabApp/Workbench/Workflows/AFM/UI/AFMPlotControls.swift` — AFM's Controls adapter and Specific content (Data Channel, Processing, Plot Decoration/Scale Bar)
- `Sources/SpinLabApp/Workbench/Shell/Logic/AlignXYSeriesOrderUseCase.swift` — aligns XY series order across persisted state, selected hits, and legend display
- `Sources/SpinLabApp/Workbench/Shell/Logic/BuildRunTraceProjectionUseCase.swift` — builds the read-only run-trace projection from a persisted run manifest
- `Sources/SpinLabApp/Workbench/Shell/Logic/BuildSampleWorkSummariesUseCase.swift` — builds per-sample workflow progress summaries for the Sample Work Tracker
- `Sources/SpinLabApp/Workbench/Shell/Logic/EnvelopeBackgroundSlope.swift` — estimates the high-field linear background slope of a loop from its envelope segments
- `Sources/SpinLabApp/Workbench/Shell/Logic/LinearBackgroundCorrection.swift` — subtracts a shared high-field linear background from a Hall-type signal
- `Sources/SpinLabApp/Workbench/Shell/Logic/LoadLatestChartArtifactUseCase.swift` — loads the latest persisted chart artifact
- `Sources/SpinLabApp/Workbench/Shell/Logic/LoadRelatedChartsUseCase.swift` — loads persisted chart manifests and groups them by their input files
- `Sources/SpinLabApp/Workbench/Shell/Logic/PersistChartArtifactUseCase.swift` — persists a rendered chart artifact
- `Sources/SpinLabApp/Workbench/Shell/Logic/PersistMeasurementDataUseCase.swift` — persists measurement data and reports partial metric-write failures
- `Sources/SpinLabApp/Workbench/Shell/Logic/SaveActiveChartToLibraryUseCase.swift` — saves the active chart and its pending metrics to the Library
- `Sources/SpinLabApp/Workbench/Shell/Logic/WorkbenchSampleHandoff.swift` — picks one Sample's Datasets of a workflow (all devices) for the Measurements overview to open in the Workbench
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSampleHandoffCoordinator.swift` — opens a workflow with one Sample selected and runs its analysis once; also the shared show-selection path for saved plots
- `Sources/SpinLabApp/Workbench/Shell/Logic/SearchWorkflowMeasurementsUseCase.swift` — searches Library measurements and standard Datasets for a workflow's hits
- `Sources/SpinLabApp/Workbench/Shell/Logic/WorkbenchTitleResolver.swift` — builds measurement hit title tokens and resolves title templates against the tokens the current data provides
- `Sources/SpinLabApp/Workbench/Shell/Logic/WorkbenchV2InputRegistry.swift` — registers which workflows can consume standard Datasets
- `Sources/SpinLabApp/Workbench/Shell/Logic/ZurichLVMParserSupport.swift` — stateless shared helpers (`deriveIRms`, `mapLoadError`, `parseTemperatureToken`) used by the Zurich-LVM workflow parsers
- `Sources/SpinLabApp/Workbench/Shell/State/AnalysisVault.swift` — owns saved analysis packs in memory with optional disk persistence
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchFeatureStore.swift` — coordinates Workbench routing, search, selection, and workspace stores
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchAppContext.swift` — declares what the Workbench reads from the running app; App implements it
- `Sources/SpinLabApp/Workbench/Shell/State/SpinLabDataActor.swift` — runs registry, Library preview and workflow-search reads off the main thread
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchPerformanceDiagnostics.swift` — switches the temporary `[PERF]` rebuild and snapshot-flush logging on or off
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchMainSearchRuntime.swift` — owns main search session state
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSampleWorkTrackerRuntime.swift` — owns Sample Work Tracker loading state
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSearchSnapshot.swift` — exposes per-workflow search fields as one immutable value
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSecondaryInputSearchRuntime.swift` — owns session state for secondary-input search slots
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSelectedHitsSnapshot.swift` — exposes workflow-selected hits as a read-only value
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSelectionRuntime.swift` — owns selection state and the read surface workspace stores use
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchState.swift` — holds the Workbench state values
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchWorkflowKind.swift` — defines the typed identity of the concrete Workbench workflows
- `Sources/SpinLabApp/Workbench/Shell/State/WorkspaceWorkflowIDResolver.swift` — resolves workspace workflow IDs from the active Rule Book
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/AFMHeatmapPayloadBuilder.swift` — converts a processed AFM channel into a heatmap payload
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/AFMFigureInput.swift` — reads one selected AFM file into the computation input, with its Library capture
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/AFMPlotCodec+Rendering.swift` — encodes a computed AFM plot into the Library plot format and redraws a stored AFM plot
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/AFMPlotComputation.swift` — computes an AFM plot candidate from a standard matrix and explicit configuration
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/AFMSaveProjection.swift` — carries the metadata needed to save an AFM heatmap
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/AFMScaleBarSetting+Overlay.swift` — resolves the AFM scale bar choice into a heatmap overlay
- `Sources/SpinLabApp/Workbench/Shell/Logic/AutoPlotRunner.swift` — runs automatic plot attempts for every workflow with an auto-plot preset (AFM, 3ω) and reports what the user sees
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/Automation/AFMAutoPlotService.swift` — produces the automatic AFM plot for one Dataset and records its final state
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/Automation/ThreeOmegaAutoPlotPreset.swift` — holds the 3ω automatic-plot preset taken from the Workbench settings
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaAutoPlotWorkflow.swift` — draws and saves the automatic 3ω per-device and Sample comparison Plots through the Workbench figure path
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/Processing/AFMLineFlattenProcessor.swift` — fits and subtracts a polynomial from each fast-scan row
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/Processing/AFMPlaneLevelProcessor.swift` — fits and subtracts a least-squares plane
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/Processing/AFMProcessingPipeline.swift` — applies AFM processing steps in fixed order from the immutable source channel
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/Processing/AFMRobustPlaneProcessor.swift` — fits and subtracts an outlier-resistant plane
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/Processing/AFMZeroReferenceProcessor.swift` — subtracts the zero-reference offset after leveling and flattening
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/Processing/LinearSystemSolver.swift` — solves the small dense linear systems of AFM fitting
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/Processing/ProcessedAFMChannel.swift` — holds the derived channel matrix produced by processing
- `Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/SaveAFMChartToLibraryUseCase.swift` — saves an AFM chart to the Library
- `Sources/SpinLabApp/Workbench/Workflows/AFM/State/AFMPackState.swift` — persists the AFM channel and processing configuration for pack restore
- `Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/AHEAxisDetector.swift` — detects AHE data axes and defines persisted AHE metric keys
- `Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/AHEBackgroundCorrectionUseCase.swift` — removes the ordinary-Hall linear background from AHE series
- `Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/AHEIngestionContracts.swift` — defines AHE channel, selection, and ingestion result contracts
- `Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/AHEPackContracts.swift` — defines the AHE pack config and result snapshots
- `Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/AHEPlotComputation.swift` — runs one AHE analysis (ingestion, background correction, metrics, result verdicts, title, plot data) from explicit inputs, with no page state
- `Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/BuildAHEPlotPayloadUseCase.swift` — builds AHE plot payloads
- `Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/BuildAHEResultCandidatesUseCase.swift` — decides which Samples have an Hc / R_AHE trustworthy enough to offer for assignment
- `Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/ExtractAHEMetricsUseCase.swift` — extracts AHE Hc and R_AHE from sweep series
- `Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/IngestAHESelectionsUseCase.swift` — ingests selected AHE inputs and records which standard Datasets were read
- `Sources/SpinLabApp/Workbench/Workflows/IV/Logic/IngestIVSelectionsUseCase.swift` — ingests selected IV files into sweeps and channel state
- `Sources/SpinLabApp/Workbench/Workflows/IV/Logic/IVIngestionContracts.swift` — defines IV signal, sweep, and ingestion result contracts
- `Sources/SpinLabApp/Workbench/Workflows/IV/Logic/IVLVMParser.swift` — interprets IV LVM data
- `Sources/SpinLabApp/Workbench/Workflows/IV/Logic/IVPackContracts.swift` — defines the IV pack config and result snapshots
- `Sources/SpinLabApp/Workbench/Workflows/IV/Logic/IVChannelMappingPolicy.swift` — keeps the user's X/Y pick for a lock-in channel across samples and turns a differing detection into a warning
- `Sources/SpinLabApp/Workbench/Workflows/IV/Logic/IVPlotComputation.swift` — turns IV sweeps and explicit settings into plot data per tab, with no page state
- `Sources/SpinLabApp/Workbench/Workflows/IV/Logic/IVPlotRenderer.swift` — renders IV plots including angle-dependence views
- `Sources/SpinLabApp/Workbench/Workflows/RSM/Logic/CanonicalRSMDataset.swift` — defines the canonical reciprocal-space dataset
- `Sources/SpinLabApp/Workbench/Workflows/RSM/Logic/RSMDataParser.swift` — interprets loaded RSM text data into the canonical dataset
- `Sources/SpinLabApp/Workbench/Workflows/RSM/Logic/RSMFigureInput.swift` — loads one RSM scan from a V2 Dataset or legacy file and records its V2 capture
- `Sources/SpinLabApp/Workbench/Workflows/RSM/Logic/RSMHeatmapPayloadBuilder.swift` — converts an RSM dataset into a heatmap payload
- `Sources/SpinLabApp/Workbench/Workflows/RSM/Logic/RSMPlotCodec+Rendering.swift` — encodes a computed RSM candidate into a formal Plot and redraws stored RSM Plots for PDF export
- `Sources/SpinLabApp/Workbench/Workflows/RSM/Logic/RSMPlotComputation.swift` — computes the RSM heatmap from a loaded scan and explicit view and display settings
- `Sources/SpinLabApp/Workbench/Workflows/RSM/Logic/RSMSaveProjection.swift` — carries the metadata needed to save an RSM heatmap
- `Sources/SpinLabApp/Workbench/Workflows/RSM/Logic/RSMViewClassifier.swift` — classifies which reciprocal-space views a dataset supports
- `Sources/SpinLabApp/Workbench/Workflows/RSM/Logic/RSMViewSelector.swift` — presents the RSM view selector in the heatmap controls
- `Sources/SpinLabApp/Workbench/Workflows/RSM/Logic/SaveRSMChartToLibraryUseCase.swift` — saves an RSM chart to the Library
- `Sources/SpinLabApp/Workbench/Workflows/RSM/State/RSMPackState.swift` — persists the RSM state needed to re-open and rebuild the heatmap
- `Sources/SpinLabApp/Workbench/Workflows/RSM/UI/RSMView.swift` — defines which reciprocal-space axes map to the heatmap plane
- `Sources/SpinLabApp/Workbench/Workflows/RT/Logic/AnalyzeRTWorkflowUseCase.swift` — analyzes selected RT inputs from raw files or standard Datasets
- `Sources/SpinLabApp/Workbench/Workflows/RT/Logic/RTPackContracts.swift` — defines the RT pack config and result snapshots
- `Sources/SpinLabApp/Workbench/Workflows/RT/Logic/RTPlotComputation.swift` — reads the selected RT curves and builds the RT plot data from explicit settings
- `Sources/SpinLabApp/Workbench/Workflows/RT/Logic/RTPlotRenderer.swift` — builds and renders RT plot payloads
- `Sources/SpinLabApp/Workbench/Workflows/RT/Logic/RTPPMSDatParser.swift` — interprets PPMS data for RT bridges
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/IngestThreeOmegaSelectionsUseCase.swift` — ingests selected 3ω field-sweep and RT files
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaBatchOverview.swift` — computes page-independent scoped 2ω / 3ω batch-screening summaries across Samples and partitions active-round vs historical Sources
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaBatchOverviewLoader.swift` — reads the batch-screening overview from the Library and reports a folder, layout or catalog that cannot be read instead of an empty list
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaCoverageFacts.swift` — computes per-Sample 3ω coverage facts and basis-carrying next-measurement hints from recorded Dataset facts
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaCoverageLoader.swift` — reads the catalog and each 3ω Dataset's excitation columns into coverage input (read-only)
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaCoverageText.swift` — words coverage facts plainly and hints as options, never as gaps
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaDeviceAngleParser.swift` — parses a device or angle string into degrees
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFieldSweepResult.swift` — holds one temperature's processed field-sweep data
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFitUseCase.swift` — processes 3ω field sweeps (preprocessing) and calls the three extraction tools for their numbers
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaStandardReader.swift` — reads one 3ω field sweep from a standard Dataset by meaning
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaStandardScalingPlan.swift` — says what α/β needs and what is missing for sweeps read from standard Datasets
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaStandardRun.swift` — holds what a 3ω run on standard Datasets keeps besides its sweeps
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaStandardRun+Inputs.swift` — reads device dimensions and RT for a standard run and offers α/β for a Sample Result
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaStandardRun+FormalPlot.swift` — saves, reopens and redraws the 3ω field-sweep figures as formal Plots
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaFormalFigure.swift` — prepares, records and captures the 3ω figures saved as formal Plots, shared by the page and automatic plotting
- `Sources/SpinLabApp/Workbench/Shell/State/FormalPlotReopening.swift` — what a store offers so the Library can reopen a stored Plot into it
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/UI/ThreeOmegaStandardControls.swift` — shows what α/β still needs and offers α/β to the Sample Result panel
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaGeometry.swift` — defines the 3ω transport geometry
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaIngestionDomain.swift` — defines 3ω file kinds, V3 method, and ingestion results
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLVMParser.swift` — interprets 3ω LVM data
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPackContracts.swift` — defines the 3ω pack config and result snapshots
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaDisplayUnitSettings.swift` — holds, validates against the UnitBook, persists and restores the user's 3ω plot axis display units
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotComputation.swift` — turns 3ω data and explicit settings into plot data per tab, with no page state
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer.swift` — builds 3ω plot payloads
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer+SampleComparison.swift` — builds the 3ω RAHE comparison plot across devices and temperatures
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaStandardFigureContract.swift` — defines the JSON of the standard 3ω figure set: figures, coverage rows, inputs, curve values and size budget
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaStandardFigureSet.swift` — reads each 3ω sweep's raw and processed loop and the field-direction runs of a loop
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaStandardFigureSet+Coverage.swift` — groups the devices of a Sample at one temperature and accounts for every Sample, temperature and harmonic
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaStandardFigureSet+Layout.swift` — orders, labels and colours the loops of one group of devices and draws their figures in the requested views
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaStandardFigureSet+Extractions.swift` — the HFE lines, R_AHE and Hc of a loop, only when a request asks for them
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLoopDrawing.swift` — the one entry that turns loops into drawable series and applies the optional vertical offset
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaStandardFitView.swift` — the HFE lines the fit view of the batch figures draws next to each loop
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLoopExtraction.swift` — R_AHE by HFE, R_AHE by WA and Hc as three separate tools on plain loop values
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaContactSheet.swift` — tiles the pictures of a batch into contact sheet pages
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaHarmonicReport.swift` — Builds the per-angle display curves, window voltages and exploratory 1ω check that a sealed research figure carries.
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaStandardFigureSet+VersusTemperature.swift` — builds R_AHE and Hc against temperature per Sample and harmonic through the Sample comparison
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaSampleComparison.swift` — groups fitted 3ω sweeps by device, temperature and current and reports participation and repeats
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaPlotRenderer+DualAxis.swift` — renders the 3ω temperature-dependence dual-axis plot
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingResult.swift` — defines 3ω scaling points, fit ranges, and segments
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingUseCase.swift` — computes the 3ω scaling-law analysis
- `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaStackOffsetUseCase.swift` — computes 3ω stacked-series offsets and filters hidden series
- `Sources/SpinLabApp/Workbench/Workflows/XYRotation/Logic/IngestXYRotationSelectionsUseCase.swift` — ingests selected XY Rotation files into angle sweeps
- `Sources/SpinLabApp/Workbench/Workflows/XYRotation/Logic/XYRotationDATParser.swift` — interprets XY Rotation DAT data
- `Sources/SpinLabApp/Workbench/Workflows/XYRotation/Logic/XYRotationIngestionContracts.swift` — defines XY Rotation file kinds, angle sweeps, tabs, and ingestion results
- `Sources/SpinLabApp/Workbench/Workflows/XYRotation/Logic/XYRotationLVMParser.swift` — interprets XY Rotation LVM data
- `Sources/SpinLabApp/Workbench/Workflows/XYRotation/Logic/XYRotationPackContracts.swift` — defines the XY Rotation pack config and result snapshots
- `Sources/SpinLabApp/Workbench/Workflows/XYRotation/Logic/XYRotationPlotComputation.swift` — turns XY Rotation sweeps and explicit settings into plot data per tab, with no page state
- `Sources/SpinLabApp/Workbench/Workflows/XYRotation/Logic/XYRotationPlotRenderer.swift` — builds XY Rotation plot payloads
