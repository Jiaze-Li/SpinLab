# Workbench - Workflow Assembly

> The workflow-owned semantic contract. Steps for adding a workflow: [ADDING_WORKFLOW.md](ADDING_WORKFLOW.md).

## Principle

An Assembly declares only what differs per workflow. The Main Board stays generic and mounts common modules; common module behavior is not repeated in any Assembly. There is no runtime Assembly object: a record (`workflows/<id>/ASSEMBLY.md`) points to distributed files, and where code contradicts the model the record states the contradiction instead of inventing a framework.

## Contract Fields

| Field | Meaning |
|---|---|
| Identity / search hints | Stable workflow ID (Rule Book `workflow.json` id, typed as a `WorkflowKey` case) and optional secondary input slots |
| Input Adapter | Raw instrument file → typed workflow-domain dataset (below) |
| Data / physics mapping | Formats, parser entry, required fields, column mapping, units, derived quantities, invalid-data behavior |
| Analysis pipeline | Parse → ingest → transform/fit/scale → render payload → metric; warnings and failures per stage |
| Optional contributions | Workflow panels or module contributions mounted by the shell |
| Analysis overlays | Display-only overlays from saved packs (below) |
| Plot semantics | Default axes, units, tabs, stacking, normalization, annotations, metrics, title tokens, legend metadata |
| Validation / warnings | Missing input, skipped series, ambiguous units, data-quality failures |
| Persistence | Pack config/result meaning and save metadata projection |
| Required tests | Behavior classes that protect the contract |

An Assembly does not own: Main Board layout, readiness, common search, selection, the analyze lifecycle, save/pack mechanics, plot module internals, or any default module. Raw file parsing and lab-specific column names, positional indices, unit prefixes and lab conventions never leak into the Main Board, common plot shell or common save module.

## Input Adapter Contract

Analysis (fit, scale, render, save) consumes only the adapter's output, never raw bytes, raw column names or instrument units.

| Field | Meaning |
|---|---|
| Accepted formats | Recognized extensions and variants; an unrecognized format produces a warning, never a silent fallback |
| Parser entry point | Parser type and function that yield a typed parsed file |
| Column / index mapping | Raw names or indices → semantic names, declared once by the adapter, never re-derived downstream |
| Unit conversion | Done at the adapter boundary (e.g. Oe → T); the dataset carries declared units and no later stage re-applies or assumes conversion |
| Sidecar condition injection | Temperature, file kind, shift, device applied before the dataset is final |
| Output type | The typed dataset all downstream stages consume |
| Warning policy | Every failure path yields a typed warning or a parse error; silently switching to another meaning is forbidden |

Invariants: the Main Board never reads raw file bytes; common plot/save/pack modules consume the dataset, not parser or adapter state.

## Secondary Input Slots

An Assembly may declare auxiliary file selectors that feed analysis but are not Main Search results. `WorkbenchSecondaryInputSearchRuntime` owns slot mechanics; the Assembly owns meaning.

| Field | Rule |
|---|---|
| Slot ID, label | Workflow-owned; the runtime treats the ID as opaque and invents no label |
| Query / hint / filter | Workflow-owned |
| Selection mode, requiredness | Declared per slot; optional unless a dependent tab/result needs it |
| Analysis contribution | Input data only; selecting a hit never triggers analysis or defines physics |
| Pack fingerprint | Auxiliary file identity joins pack identity only when the Assembly says so |
| Persisted fields | Query text plus selected-hit identity or a stable sidecar/file bridge; results, messages and running flags are session-only |
| Restore | May rebind from a saved sidecar/file bridge; if identity does not resolve, the slot stays unbound and the workflow warns |
| Warnings | Only through dependent workflow surfaces; never mutate Main Search or fall back to another role |
| Multiplicity | Zero, one or many independent slots per workflow |

The one instance is 3ω: slot `rt`, label `RT / Rxx(T)`, single select, RT file identity in the pack fingerprint. `runSearch` keeps only standard Datasets whose workflow is RT, plus files found by path (`inputRef == nil`); sidecar restore accepts workflow `3w` or `rt`. Files: `WorkbenchSecondaryInputSearchRuntime.swift`, `ThreeOmegaWorkspaceStore+RTSelection.swift`, `ThreeOmegaSpecificControls.swift`, `ThreeOmegaPackContracts.swift`, `ThreeOmegaWorkspaceStore+Pack.swift`.

## Analysis Overlays

Display-only series drawn from existing saved packs. They never mutate the primary result, never create a combined pack, and are session-only unless the Assembly declares persistence. The Assembly declares supported tabs, eligible pack workflow IDs and required results (a pack lacking them is disabled or rejected clearly), snapshot-to-series mapping, labels, warnings for missing/invalid/stale packs, whether overlay series and sample keys enter a saved artifact, and whether overlay metrics are excluded from metric persistence.

`WorkbenchAnalysisOverlayRuntime` owns the overlay ID list and chip labels. 3ω holds the only overlay store wiring (`ThreeOmegaWorkspaceStore.addOverlay(id:)`, `OverlaySnapshot`), but no UI calls it and no render path draws overlays yet.

## Where It Lives in Code

Paths are under `Sources/SpinLabApp/`.

- `Rules/Logic/WorkflowDefinitionStore.swift` + `config/workflow.json` (Rule Book) — display names and condition fields.
- `Workbench/Shell/State/WorkflowWorkspaceRegistry.swift` — kind → workspace view.
- `Workbench/Workflows/<Name>/UI/` — view composition and Specific controls.
- `Workbench/Workflows/<Name>/State/` — workspace store: analysis, rendering, persistence, restore.
- `Workbench/Workflows/<Name>/Logic/` — parsing, ingestion, `<Name>PlotComputation`, renderer, `*PackContracts.swift`, `*IngestionContracts.swift`.
