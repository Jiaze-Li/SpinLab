# Workbench Architecture - Dispatch Entry

The model is Workflow → Workflow Assembly → Main Board → Modules. Region-level dispatch is
[docs/architecture/INDEX.md](../INDEX.md); this file routes inside the Workbench. Read
[SHELL_BLOCKS.md](SHELL_BLOCKS.md) first.

## Documents

| File | Covers |
|---|---|
| [SHELL_BLOCKS.md](SHELL_BLOCKS.md) | Model, Main Board readiness and layout, workflow dispatch, code map of every Shell/Workflow Swift file |
| [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md) | Assembly contract fields, input adapter, secondary input slots, analysis overlays |
| [ADDING_WORKFLOW.md](ADDING_WORKFLOW.md) | The single guide for adding or extending a workflow: steps, registration surfaces, Main Board invariants |
| [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md) | Module ownership, analysis lifecycle, fit modules, persistence and sidecar state, capability lookup |
| [PLOT_DISPLAY_SPEC.md](PLOT_DISPLAY_SPEC.md) | How the display rules in specs/05 are implemented (vocabulary, unit conversion, special cases) |
| [modules/MEASUREMENT_SEARCH.md](modules/MEASUREMENT_SEARCH.md) | Search, condition projection, result semantics |
| [modules/PLOT_SYSTEM.md](modules/PLOT_SYSTEM.md) | Render paths (Cartesian XY, DualAxis, Heatmap), canvas, controls, preservation, plot state scopes |
| [modules/PACK_RESTORE.md](modules/PACK_RESTORE.md) | AnalysisPack / AnalysisVault, save vs pack, restore |
| [modules/SAMPLE_WORK_TRACKER.md](modules/SAMPLE_WORK_TRACKER.md) | Read-only per-sample × per-workflow status and handoff |
| [datasets/AFMDatasetContract.md](datasets/AFMDatasetContract.md) | AFM input adapter and `CanonicalAFMDataset` |
| [workflows/ahe/ASSEMBLY.md](workflows/ahe/ASSEMBLY.md) | AHE workflow |
| [workflows/iv/ASSEMBLY.md](workflows/iv/ASSEMBLY.md) | IV workflow, IVAngleDependence |
| [workflows/xy-rotation/ASSEMBLY.md](workflows/xy-rotation/ASSEMBLY.md) | XY Rotation workflow |
| [workflows/afm/ASSEMBLY.md](workflows/afm/ASSEMBLY.md) | AFM workflow |
| [workflows/rsm/ASSEMBLY.md](workflows/rsm/ASSEMBLY.md) | RSM workflow |
| [workflows/three-omega/ASSEMBLY.md](workflows/three-omega/ASSEMBLY.md) | 3ω workflow |
| [workflows/three-omega/THREE_OMEGA_PHYSICS.md](workflows/three-omega/THREE_OMEGA_PHYSICS.md) | 3ω physics |

## Dispatch Rules

- Readiness, gating, layout or injection points: [SHELL_BLOCKS.md](SHELL_BLOCKS.md).
- Workflow assembly or registration: [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md), then the
  workflow's `workflows/*/ASSEMBLY.md`. Adding a workflow: [ADDING_WORKFLOW.md](ADDING_WORKFLOW.md).
- Module ownership, or who owns a capability: [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md).
- Adding or moving plot controls: [specs/06](../../../specs/06_WORKBENCH_CONTROLS_UI.md) is the
  sole ownership authority; then [modules/PLOT_SYSTEM.md](modules/PLOT_SYSTEM.md).
- Render path, Heatmap or DualAxis payload, renderer, display state or export:
  [modules/PLOT_SYSTEM.md](modules/PLOT_SYSTEM.md) before editing Swift.
- Adding a physical quantity to `WorkbenchPlotDisplayVocabulary`, changing an axis or legend
  label, or touching magnetic-field unit conversion:
  [specs/05 § Axis Labels and Units](../../../specs/05_PLOT_RULES.md#axis-labels-and-units)
  and [PLOT_DISPLAY_SPEC.md](PLOT_DISPLAY_SPEC.md) before editing Swift.
- Pack save or restore: [modules/PACK_RESTORE.md](modules/PACK_RESTORE.md).

Before a non-trivial change, route through the documents above. If a change conflicts with
[SHELL_BLOCKS.md](SHELL_BLOCKS.md), [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md) or
[MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md), stop and report before implementing.

## First-Read Files

| Task area | Start here | Then inspect |
|---|---|---|
| Readiness, gating, layout | `SHELL_BLOCKS.md` | `Workbench/Shell/UI/WorkbenchView.swift`; `Workbench/Shell/State/WorkflowWorkspaceRegistry.swift`; `Workbench/Shell/State/WorkflowWorkspaceProvider.swift` |
| Workflow assembly / registration | `WORKFLOW_ASSEMBLY.md` | `SpinLabDomain/Workflow/WorkflowKey.swift`; `Rules/Logic/WorkflowDefinition.swift`; `Rules/Logic/WorkflowRegistry.swift` |
| Module ownership | `MODULE_BOUNDARIES.md` | `Workbench/Shell/State/WorkflowWorkspaceRegistry.swift`; the workflow store |
| Search measurements | `modules/MEASUREMENT_SEARCH.md` | `Workbench/Shell/Logic/SearchWorkflowMeasurementsUseCase.swift`; `SpinLabDomain/WorkflowSearchModels.swift`; `SpinLabDomain/Sidecar/SpinLabFileSidecar.swift` |
| Save chart / metrics to Library | `MODULE_BOUNDARIES.md` | `Workbench/Shell/Logic/SaveActiveChartToLibraryUseCase.swift`; `Workbench/Shell/Logic/PersistChartArtifactUseCase.swift`; `Workbench/Plot/Contracts/WorkbenchResultContracts.swift` |
| Pack save / restore | `modules/PACK_RESTORE.md` | `Workbench/Shell/State/AnalysisVault.swift`; `SpinLabDomain/AnalysisPack.swift`; `Workbench/Plot/AnalysisPackProviding.swift` |

## Boundary Rules

| Shared point | Classification | Risk |
|---|---|---|
| Condition projection from Rules lives in Workbench store | `coordination_surface` (`SP-002`) | Verify the rule reload path when editing condition definitions or Workbench condition options. |
| Workbench search reads Library sidecars and Import semantics | `coordination_surface` (`SP-009`) | Sample key semantics affect search, ingestion and drawer matching together. |
| Workbench writes Library `_spinlab` artifacts/indexes | `coordination_surface` (`SP-007`) | Workbench owns generation; Library owns the storage namespace and cleanup invariants. |
| `LibraryPathResolver` shared across Library and Workbench | `legitimate_cross_cutting` (`SP-008`) | Use it for root-relative paths; no hand-built absolute/relative path logic. |
| Shared plot / workflow shells | shell candidates (`G-006`, `G-007`, `G-008`, `G-015`) | Do not extract more shell code without checking semantic equality across workflows. |

## Tests

Start with `V310WorkbenchFoundationTests`, `V320WorkflowSearchAcrossDrawersTests`,
`V330WorkbenchShellContractTests`, `V532WorkbenchRenderPipelineTests`,
`V4111SaveActiveChartToLibraryUseCaseTests`, `V413ThreeOmegaFitUseCaseTests`,
`V321AHEIngestionAxisDetectionTests`.

## Cross-Domain Boundaries

The Workbench has its own terms (Main Board lifecycle, workflow-independent plot capability,
workflow-specific contracts, persistence into Library-owned storage) rather than Inbox or
Library layer names. Cross-domain contracts live in:

- `specs/02_STRUCTURE.md` — the six layers and the per-measurement-type contract (one
  computation entry per type; the page only calls it)
- `specs/01_PRODUCT_RULES.md` — product promises (core workflow, registration invariants)
- `specs/03_DATA_MODEL.md` — sample-centred data model (Source/Dataset/Result/Plot)
- `specs/04_UI_RULES.md` — design tokens consumed by Workbench UI
- `docs/architecture/inbox/OUTPUT_CONTRACTS.md` — sidecar schema source of truth
- `docs/architecture/library/SIDECAR_AND_CONDITIONS.md` — sidecar display in Library
- `docs/architecture/library/ARTIFACTS_AND_PREVIEWS.md` — Library view of chart/metric artifacts
