# SpinLab Product Rules

Status: active — existing import/confirm behavior and its safety constraints.

Scope: `Import -> Confirm -> Visualize -> Analyze -> Save -> Archive` describes the existing app flow; it is **not** the required order for new Sample-centred features. The approved target domain model and Source/Dataset boundaries live in `specs/03_DATA_MODEL.md` and the applicable task brief. A design document is not evidence that new behavior has been implemented in Swift.

## Core workflow contract
- SpinLab follows: `Import -> Confirm -> Visualize -> Analyze -> Save -> Archive`.
- Parsed metadata is suggestion-only until user confirmation.
- User confirmation is the authority before archive/apply.
- The user decides scientific questions: the app warns about a mismatch or doubt and still does what the user chose (e.g. an RT curve of another device or another Sample). A doubt never stops an analysis or a plot. Writing a result to the Library is where the user confirms it; the doubts shown are recorded with the value.
- A missing input stops only what needs it: the rest of the analysis and its plots still run, and the missing piece is named (e.g. α/β waits for one device's dimensions while the field sweeps of every device are plotted).
- Hard refusal is only for data safety (unreadable or changed files, identity and ownership, write permissions), never for scientific judgment.

## Inbox -> Library contract

Execution details: `docs/architecture/inbox/CONFIRM_AND_APPLY.md`

- Inbox supports staged processing: parse, edit, review, then manual apply.
- `Apply Selected` is per file.
- `Apply All` processes library-matched items only and skips review-required items.
- Multi-target apply for one file must be atomic with rollback.

## Value priority for file attribution

- Sample, substrate, device angle and conditions read from a file's path follow **file name > nearest folder > farther folder**: the nearest level that states a value decides it, and a farther level never overrides or merges into it. Batch and substrate are taken together from the nearest level that names a sample, never assembled from two levels. This includes the batch (sample ID): a folder often names a whole measurement session holding several samples, so levels differing is normal. The nearest level wins and the difference is shown as a warning that names the other level's value (e.g. "outer folder says PN119"); it does not make the item review-required, and Apply All processes it. Example: `PN120_110_0deg_3w/PN120_001_0deg_3w/PPMS_<time>/PPMS_<time>.csv` belongs to `PN120_001`, device `0deg`. (Target: current parsing reads only the file name, parent and grandparent folders and merges parent and grandparent tags; task 11 P5 brings it to this rule.)

## Units

One unit book for the whole app (implemented: `Sources/SpinLabDomain/PhysicalQuantity/UnitBook.swift`; shown read-only as Rules → Units). It is part of the app, not of a Library.

- It lists base units, SI prefixes and explicit conventions (1 Oe = 10⁻⁴ T; K = °C + 273.15; `C` means °C). Compound units are never listed; they are parsed when used.
- A multiplier is part of the number, never of the unit. Stored values are true values in their stated unit.
- Units of the same dimension convert; units of different dimensions do not.
- A unit the book cannot read is not refused: SpinLab warns, the user confirms, and the number is written unchanged.
- Prefix case matters (m is not M, k is not K), with one filename convention: a number followed by a bare `k` is kelvin.

## Rules Book & Measurement Conditions

The Rules Book consists of four required sections (`Import Filters`, `Filename Tokenization`, `Sample`, `Workflow`), the read-only `Units` section, and the optional `Registry Import` section (`measuring_condition.json` and the separate Condition rule engine are removed).

- Each workflow in `Workflow` declares the inputs it consumes and their ordered source declarations (`fileContent`, `instrumentLabel`, `filenameToken`, or `filenameWord`), plus shared `device` (`N deg` or `wafer`). A quantity still has only one resolved source: declarations for the same input ID are evaluated in priority order and stop at the first match (for example, `3w` `temperature` tries instrument label `T_… K` first and falls back to filename short tokens such as `100K` via `UnitBook` only when no `T_` label is present; when a `T_` label is present, short tokens are not read).
- Quantities recorded in the file content are read from the file; filenames fill only declared gaps using `Workflow` declarations and `UnitBook`, storing exact unrounded values.
- Legacy `measuring_condition.json` is deleted only after one-time Library sidecar condition conversion (`SidecarConditionConversion`) completes without errors; if conversion is skipped (`workflowDeclaredInputs` empty) or incomplete, `measuring_condition.json` is preserved.
- During one-time sidecar conversion, a manual override (`userOverrides.conditions[key]`) whose value equals the legacy `ruleSnapshot` value is cleared when the workflow declares that quantity and produces a new value; overrides for quantities not declared/produced by the workflow, or differing manual overrides, are preserved.

## Safety contract
- No silent fallback when sample route is unresolved or conflicting. A *conflict* means two different batches at the same level (the file name, or one folder); different values at different levels are not a conflict: they are decided by the value priority above and shown as a warning.
- Unresolved/conflicting items must enter review-required state.
- `Clear Imports` only affects pending queue and unarchived managed temp files.
- `Clear Imports` must never touch files already archived into Library drawers.
- Duplicate import detection: `fileName + contentHash`. If matched, reject the import and do not create a new pending item.
- A PPMS run folder holds one run twice: `<name>.csv` (core columns) and `details/<name>_full.csv` (every column). When both are dropped in together, only the full CSV is imported. A slim CSV without its full CSV is imported as usual.

## Library Metadata Editing

Execution details: `docs/architecture/library/SAMPLE_METADATA_EDITING.md`

- User-defined display names must never be renamed by AI or automated processes.
- All sample metadata writes must go through `LibrarySampleEditService`; no direct repository writes from views.

## Audit and traceability
- Keep a full audit log under Library Root.
- Keep a structured mirror audit log under App Support.
- Log both edit-confirm actions and archive-apply actions.

## Build and QA gate
Build, install and acceptance rules live only in [AGENTS.md](../AGENTS.md) under "Change closeout".
