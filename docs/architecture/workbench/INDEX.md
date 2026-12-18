# Workbench Architecture - Dispatch Entry

> Status: workbench docs aligned to the final model. The stable model is Workflow -> Workflow Assembly -> Main Board -> Modules. `SHELL_BLOCKS.md` is the first-read overview.
> Source: `docs/architecture/INDEX.md` handles region-level dispatch; this file handles Workbench region dispatch.

## Directory Layout

### Current Core Contracts

Active architecture contracts that must be read before making non-trivial changes.

| File | Role | Scope |
|---|---|---|
| `INDEX.md` | Dispatch entry | Start here for routing |
| `SHELL_BLOCKS.md` | Overview | First-read conceptual model |
| `MAIN_BOARD_READINESS.md` | Readiness contract | Derived readiness ladder and consumers |
| `WORKFLOW_ASSEMBLY.md` | Workflow contract | Per-workflow integration contract |
| `MODULE_BOUNDARIES.md` | Ownership authority | Module ownership, read surfaces, forbidden mutations |
| `ADDING_WORKFLOW.md` | Add-workflow entry | One-sentence model, do-not-change warning, five registration surfaces; links to WORKFLOW_EXTENSION.md for full checklist |
| `WORKFLOW_EXTENSION.md` | Workflow extension contract | Canonical workflow extension contract: implementation checklist, code placement, Plot System responsibilities, persistence rules, finalization rule |
| `STATE_OWNERSHIP.md` | Ownership contract | Shared plot defaults, per-tab state, packs, sidecar, and measurement set ownership |

Base module ownership rules, forbidden mutations, and transition state live in [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md). Specialized module docs supplement, not replace, `MODULE_BOUNDARIES.md`.

### Current Module Contracts

Active per-module contracts that supplement `MODULE_BOUNDARIES.md`.

| File | Role | Scope |
|---|---|---|
| `modules/MEASUREMENT_SEARCH.md` | Search module details | Sidecar field consumption, condition projection, workflow ID aliases, search result semantics |
| `modules/PLOT_SYSTEM.md` | Plot system entry contract | Workflow-independent plot shell, controls/preservation/export rules, and routing to render-path-specific contracts |
| `modules/HEATMAP_RENDER_PATH.md` | Heatmap render-path contract | Heatmap payload/layout/render/state boundaries; colorbar/colormap/Z-range ownership; RSM adapter boundary |
| `modules/DUAL_AXIS_CONTROL_CONTRACT.md` | DualAxis controls contract | DualAxis payload + display-state snapshot rule, target files, generic template scope, 3ω adapter boundary |
| `modules/PACK_RESTORE.md` | Pack / restore details | AnalysisPack / AnalysisVault, workspace vs Library save, restore as cross-module op, per-workflow pack contracts |
| `modules/RENDER_ROUTE.md` | Render route reference | How a plot payload goes from workflow state through `TabRenderManager` to the XY, DualAxis or Heatmap pipeline |
| `modules/SAMPLE_WORK_TRACKER.md` | Sample work tracker | Read-only per-sample × per-workflow status summary derived from Library facts |
| `modules/POWER_LAW_FIT.md` | PowerLawFit module | Optional, reusable numeric power-law fit engine |
| `modules/IV_ANGLE_DEPENDENCE.md` | IVAngleDependence module | IV-owned angle-dependence slope extraction |
| `datasets/AFMDatasetContract.md` | AFM dataset contract | AFM Input Adapter boundary and `CanonicalAFMDataset` |

### Current References

Up-to-date reference documents that are not full architecture contracts.

| File | Role | Scope |
|---|---|---|
| `WORKFLOW_EXTENSION_PROTOCOL.md` | Conditional workflow-onboarding reference | Read for new reusable module capabilities; `WORKFLOW_EXTENSION.md` remains the canonical workflow onboarding checklist |
| `MAIN_BOARD_LAYOUT.md` | Placement notes | Current shell injection points and placement names |
| `MODULE_CAPABILITY_MAP.md` | Capability reverse index | Lookup from capability/task to owning module, start docs, and current files |
| `PLOT_DISPLAY_SPEC.md` | Display-label/unit architecture | Physical quantity identity vs. unit dimension, magnetic-field display policy, special-case display transforms (Scaling Law, Temperature Dependence), `math:` markup rendering, and protected label/key boundaries — read before adding a quantity to `WorkbenchPlotDisplayVocabulary` or changing an axis/legend label anywhere in Workbench. `UNIT_LABEL_AUDIT.md` and `AHE_LABEL_KEY_AUDIT.md` are its pre-migration audit history, not current-state references. |

### Workflow Records

Per-workflow assembly specs and physics references.

| File | Role | Scope |
|---|---|---|
| `workflows/ahe/ASSEMBLY.md` | AHE workflow record | AMR/PHE assembly specification |
| `workflows/iv/ASSEMBLY.md` | IV workflow record | IV assembly specification |
| `workflows/three-omega/ASSEMBLY.md` | 3ω workflow record | 3-Omega assembly specification |
| `workflows/xy-rotation/ASSEMBLY.md` | XY workflow record | XY Rotation assembly specification |
| `workflows/three-omega/THREE_OMEGA_PHYSICS.md` | 3-Omega physics reference | 3-Omega physical model and derivation notes |
| `workflows/rsm/DRAFT_ASSEMBLY.md` | RSM future workflow draft | RSM adapter rules and CanonicalRSMDataset contract target (not yet implemented) |

## Reading Order

Covers current contracts and references only.

1. [SHELL_BLOCKS.md](SHELL_BLOCKS.md) - first-read overview of the stable architecture model
2. [MAIN_BOARD_READINESS.md](MAIN_BOARD_READINESS.md) - readiness and gating projection
3. [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md) - per-workflow integration contract
4. [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md) - module ownership boundaries and forbidden mutations
5. [MODULE_CAPABILITY_MAP.md](MODULE_CAPABILITY_MAP.md) - capability-first reverse lookup for owner/module/file discovery
6. [WORKFLOW_EXTENSION.md](WORKFLOW_EXTENSION.md) - canonical workflow extension contract: implementation checklist, code placement, and rules
7. [MAIN_BOARD_LAYOUT.md](MAIN_BOARD_LAYOUT.md) - implementation-level placement notes only
8. [modules/MEASUREMENT_SEARCH.md](modules/MEASUREMENT_SEARCH.md) - search semantics and condition projection
9. [modules/PLOT_SYSTEM.md](modules/PLOT_SYSTEM.md) - plot system entry contract and routing
10. [modules/HEATMAP_RENDER_PATH.md](modules/HEATMAP_RENDER_PATH.md) - heatmap payload/layout/render/state boundary
11. [modules/DUAL_AXIS_CONTROL_CONTRACT.md](modules/DUAL_AXIS_CONTROL_CONTRACT.md) - DualAxis controls, display-state snapshot, template, and 3ω adapter boundary
12. [modules/PACK_RESTORE.md](modules/PACK_RESTORE.md) - pack / restore lifecycle and write boundaries
13. [modules/RENDER_ROUTE.md](modules/RENDER_ROUTE.md) - how a plot gets from workflow state to the render pipeline
14. [STATE_OWNERSHIP.md](STATE_OWNERSHIP.md) - state ownership contract for plot defaults, tabs, packs, sidecars, and measurement sets

## Dispatch Rules

- If changing readiness, gating, or preflight behavior, read [MAIN_BOARD_READINESS.md](MAIN_BOARD_READINESS.md).
- If changing workflow assembly or registration, read [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md). Specific workflow assembly records live at `workflows/*/ASSEMBLY.md`.
- If changing module ownership, read [MODULE_BOUNDARIES.md](MODULE_BOUNDARIES.md).
- If adding or moving plot controls, follow [the Workbench Controls UI specification](../../../specs/06_WORKBENCH_CONTROLS_UI.md) as the sole ownership authority, then read [modules/PLOT_SYSTEM.md](modules/PLOT_SYSTEM.md) for render-path integration.
- If changing Heatmap payload, renderer, colorbar, colormap, display state, or RSM heatmap adapter behavior, read [modules/HEATMAP_RENDER_PATH.md](modules/HEATMAP_RENDER_PATH.md) before editing Swift.
- If changing DualAxis controls, display state, export behavior, or the 3ω Temperature Dependence adapter, read [modules/DUAL_AXIS_CONTROL_CONTRACT.md](modules/DUAL_AXIS_CONTROL_CONTRACT.md) before editing Swift.
- If adding a physical quantity to `WorkbenchPlotDisplayVocabulary`, changing an axis/legend label, or touching magnetic-field unit conversion, read [PLOT_DISPLAY_SPEC.md](PLOT_DISPLAY_SPEC.md) before editing Swift.
- If looking for who owns a capability or task, start with [MODULE_CAPABILITY_MAP.md](MODULE_CAPABILITY_MAP.md), then read the owning module/workflow docs it references.
- If adding a workflow, start with [ADDING_WORKFLOW.md](ADDING_WORKFLOW.md), then [WORKFLOW_ASSEMBLY.md](WORKFLOW_ASSEMBLY.md) and [WORKFLOW_EXTENSION.md](WORKFLOW_EXTENSION.md).
- If changing implementation injection points or placement details, read [MAIN_BOARD_LAYOUT.md](MAIN_BOARD_LAYOUT.md).

## Architecture Usage Rules

Before any non-trivial change, classify the task, record a routing note, and consult the relevant docs above. After implementation, report compliance briefly. If a planned change conflicts with `MAIN_BOARD_READINESS.md`, `WORKFLOW_ASSEMBLY.md`, or `MODULE_BOUNDARIES.md`, stop and report before implementing.

Full rules (routing note format, task routing table, compliance checklist, documentation sync table, deviation rule): see the Architecture Usage Rules section in any workflow doc; the canonical task routing table now lives inline in [WORKFLOW_EXTENSION.md](WORKFLOW_EXTENSION.md).

## First-Read Files

| Task area | Start here | Then inspect |
|---|---|---|
| Workbench readiness or shell gating | `MAIN_BOARD_READINESS.md` | `Workbench/Shell/UI/WorkbenchView.swift`; `Workbench/Shell/UI/WorkbenchResultHeaderShell.swift` |
| Layout placement details | `MAIN_BOARD_LAYOUT.md` | `Workbench/Shell/State/WorkflowWorkspaceRegistry.swift`; `Workbench/Shell/State/WorkflowWorkspaceProvider.swift` |
| Capability owner lookup | `MODULE_CAPABILITY_MAP.md` | owning module doc; `MODULE_BOUNDARIES.md`; current source files listed in the capability row |
| Workflow assembly / registration | `WORKFLOW_ASSEMBLY.md` | `SpinLabDomain/Workflow/WorkflowKey.swift`; `Rules/Logic/WorkflowDefinition.swift`; `Rules/Logic/WorkflowRegistry.swift`; `workflows/*/ASSEMBLY.md` |
| Module ownership or forbidden mutations | `MODULE_BOUNDARIES.md` | `MODULE_CAPABILITY_MAP.md`; `Workbench/Shell/State/WorkflowWorkspaceRegistry.swift`; relevant workflow store |
| Search measurements | `modules/MEASUREMENT_SEARCH.md` | `Workbench/Shell/Logic/SearchWorkflowMeasurementsUseCase.swift`; `SpinLabDomain/WorkflowSearchModels.swift`; `SpinLabDomain/Workflow/WorkflowKey.swift`; `SpinLabDomain/Sidecar/SpinLabFileSidecar.swift` |
| Save chart / metrics to Library | `MODULE_CAPABILITY_MAP.md` | `Workbench/Shell/Logic/SaveActiveChartToLibraryUseCase.swift`; `Workbench/Shell/Logic/PersistChartArtifactUseCase.swift`; `Workbench/Shell/Logic/PersistMeasurementDataUseCase.swift`; `Workbench/Plot/Contracts/WorkbenchResultContracts.swift` |
| Pack save / restore | `modules/PACK_RESTORE.md` | `Workbench/Shell/State/AnalysisVault.swift`; `SpinLabDomain/AnalysisPack.swift`; `Workbench/Plot/AnalysisPackProviding.swift` |

## Boundary Rules

| Shared point | Classification | Risk |
|---|---|---|
| Condition projection from Rules lives in Workbench store | `coordination_surface` (`SP-002`) | Verify rule reload path when editing condition definitions or Workbench condition options. |
| Workbench search reads Library sidecars and Import semantics | `coordination_surface` (`SP-009`) | Sample key semantics affect search, ingestion, and drawer matching together. |
| Workbench writes Library `_spinlab` artifacts/indexes | `coordination_surface` (`SP-007`) | Workbench owns generation; Library owns storage namespace and cleanup invariants. |
| `LibraryPathResolver` shared across Library and Workbench | `legitimate_cross_cutting` (`SP-008`) | Use it for root-relative paths. Avoid hand-built absolute/relative path logic. |
| Shared plot / workflow shells | shell candidates (`G-006`, `G-007`, `G-008`, `G-015`) | Do not extract more shell code without checking semantic equality across workflows. |

## Tests

Start with `V310WorkbenchFoundationTests.swift`, `V320WorkflowSearchAcrossDrawersTests.swift`, `V330WorkbenchShellContractTests.swift`, `V532WorkbenchRenderPipelineTests`, `V4111SaveActiveChartToLibraryUseCaseTests`, `V413ThreeOmegaFitUseCaseTests`, `V321AHEIngestionAxisDetectionTests`.

## Why Workbench Uses Its Own Terms

Inbox core verbs: parse/route/review/apply. Library core verbs: browse/select/edit/sync/preview. Workbench core verbs are Main Board lifecycle, workflow-independent plot capability, workflow-specific contract, and cross-region artifact persistence. Applying Inbox or Library layer names to Workbench would hide its distinct responsibilities: Main Board orchestration across all workflows, implementation-level layout placement inside the shell, a render pipeline that works across all workflows, per-workflow ingestion and pack contracts, and a persistence layer that writes into Library-owned storage.

## Cross-Domain Boundaries

This directory describes Workbench-internal behavior only. Cross-domain contracts live in:

- `specs/02_STRUCTURE.md` - the six layers and the per-measurement-type contract (one computation entry per type, the page only calls it)
- `specs/01_PRODUCT_RULES.md` - PO promises (core workflow, workflow registration invariants)
- `specs/03_DATA_MODEL.md` - Sample-centred data model (Source/Dataset/Result/Plot, K1–K13)
- `specs/04_UI_RULES.md` - design tokens (fonts, spacing, buttons) consumed by Workbench UI
- `docs/architecture/inbox/OUTPUT_CONTRACTS.md` - sidecar schema canonical source of truth
- `docs/architecture/library/SIDECAR_AND_CONDITIONS.md` - sidecar display in Library view
- `docs/architecture/library/ARTIFACTS_AND_PREVIEWS.md` - Library view of chart/metric artifacts and preview
