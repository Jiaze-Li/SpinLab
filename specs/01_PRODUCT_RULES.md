# SpinLab Product Rules

Import, confirmation and archive behaviour and its safety constraints. The flow `Import -> Confirm -> Visualize -> Analyze -> Save -> Archive` describes the existing app; it is **not** the required order for new Sample-centred features (the data model and Source/Dataset boundaries are in [03_DATA_MODEL.md](03_DATA_MODEL.md)). A design document is not evidence that behaviour exists in Swift.

## Core workflow contract
- Parsed metadata is suggestion-only until the user confirms it; user confirmation is the authority before archive/apply.
- Switching on the measurement relay is the user's standing confirmation for measurement folders without any doubt: every value read by the rules, one matching Sample, no warning, no question. A folder with a doubt stops before anything is written and waits for the user. Only after the archive, Library and raw-value plots all pass verification with no skipped, left-out or unreadable file are the verified input files moved to the macOS Trash.
- The user decides scientific questions: the app warns about a mismatch or doubt and still does what the user chose (e.g. an RT curve of another device or another Sample). A doubt never stops an analysis or a plot. Writing a result to the Library is where the user confirms it; the doubts shown are recorded with the value.
- A missing input stops only what needs it: the rest of the analysis and its plots still run, and the missing piece is named (e.g. α/β waits for one device's dimensions while the field sweeps of every device are plotted).
- Hard refusal is only for data safety (unreadable or changed files, identity and ownership, write permissions), never for scientific judgment.

## Inbox -> Library contract

Execution details: `docs/architecture/inbox/CONFIRM_AND_APPLY.md`

- Inbox supports staged processing: parse, edit, review, then manual apply.
- `Apply Selected` is per file. `Apply All` processes library-matched items only and skips review-required items.
- Multi-target apply for one file: each target Sample is written on its own; a stored target is kept (never rolled back or written again), and the item stays in the queue until every target is done, so the next Apply finishes only what is missing.

## Value priority for file attribution

- Sample, substrate, device angle and conditions read from a file's path follow **file name > nearest folder > farther folder** (up to four folder levels): the nearest level that states a value decides it, and a farther level never overrides or merges into it. Batch and substrate are taken together from the nearest level that names a sample, never assembled from two levels. Levels naming different batches is normal (a folder often names a whole measurement session holding several samples): the nearest level wins and the difference is shown as a warning that names the other level's value (e.g. "outer folder says PN119"); it does not make the item review-required, and Apply All processes it. Example: `PN120_110_0deg_3w/PN120_001_0deg_3w/PPMS_<time>/PPMS_<time>.csv` belongs to `PN120_001`, device `0deg`.

## Units

One unit book for the whole app (`Sources/SpinLabDomain/PhysicalQuantity/UnitBook.swift`; shown read-only as Rules → Units). It is part of the app, not of a Library.

- It lists base units, SI prefixes and explicit conventions (1 Oe = 10⁻⁴ T; K = °C + 273.15; `C` means °C). Compound units are never listed; they are parsed when used.
- A multiplier is part of the number, never of the unit. Stored values are true values in their stated unit.
- Units of the same dimension convert; units of different dimensions do not.
- A unit the book cannot read is not refused: SpinLab warns, the user confirms, and the number is written unchanged.
- Prefix case matters (m is not M, k is not K), with one filename convention: a number followed by a bare `k` is kelvin.

## Rules Book & Measurement Conditions

The Rules Book has four required sections (`Import Filters`, `Filename Tokenization`, `Sample`, `Workflow`), the read-only `Units` section and the optional `New Sample` section. There is no separate Condition rule engine.

- Each workflow in `Workflow` declares the inputs it consumes and their ordered source declarations (`fileContent`, `instrumentLabel`, `filenameToken` or `filenameWord`), plus shared `device` (`N deg` or `wafer`). A quantity has one resolved source: declarations for the same input are tried in priority order and stop at the first match (e.g. `3w` `temperature` tries instrument label `T_… K` first and reads filename short tokens such as `100K` via `UnitBook` only when no `T_` label is present).
- Quantities recorded in the file content are read from the file; filenames fill only declared gaps, storing exact unrounded values. AHE and MR accept a temperature label in the file name, then a short temperature token. These are suggestions until confirmed. A manual temperature takes precedence over a measured temperature, which takes precedence over a file name. A temperature sweep has no single fixed temperature.
- SpinLab opens V2 Libraries only. Refuse V1 and mixed Libraries without changing files or creating folders. Never convert archived conditions on open.

## Safety contract
- No silent fallback when the sample route is unresolved or conflicting. A *conflict* means two different batches at the same level (the file name, or one folder); different values at different levels are decided by the value priority above and shown as a warning. Unresolved/conflicting items must enter review-required state.
- `Clear Imports` only affects the pending queue and unarchived managed temp files; it must never touch files already archived into Library drawers.
- **Incomplete measurements and stray logs** (Inbox agent and page). Report each zero-byte analysis input, header-only table or confirmed incomplete measurement with its path and reason. Skip Library import and personal archiving, leaving the original, slim copy and companions in place even on a confirmed cleanup. Use [K7](03_DATA_MODEL.md) per measurement. Preserve complete slices of mixed files and let independent runs proceed. Unknown layouts and missing mappings alone do not establish incompleteness. Only a local stray log without a measurement in its own run folder can be discarded after confirmation and byte verification, never inside the personal archive.
- **Duplicate imports**. Keep independent repeats even when names or experimental settings match. The page checks normalized original paths and SHA-256 against pending items, archived records and the current drop. The agent checks content. A confirmed Sample with matching Source content can reuse that Source. Keep separate sample and channel assignments. Report failed lookups as unknown.
- A PPMS run folder holds one run twice: `<name>.csv` (core columns) and `details/<name>_full.csv` (every column). When both are dropped in together, only the full CSV is imported. A slim CSV without its full CSV is imported as usual.

## Library Metadata Editing

Execution details: `docs/architecture/library/SAMPLE_METADATA_EDITING.md`

- User-defined display names must never be renamed by AI or automated processes.
- An AI agent never edits files of the real Library directly. It writes there only through SpinLab's own commands, each with the confirmation it needs ([what each command writes](../docs/SCIENCE_OPERATIONS.md#boundaries)). Changing a growth condition that is already stored needs the user's word for that change first. Creating Samples (`new-samples`) and converting old growth text (`growths`) keep their own commands and confirmations.
- Sample metadata edits go through `LibrarySampleEditService`; views never write the repository directly. The only other writer is the sample creation entry ([architecture rule 1c](../docs/architecture/INDEX.md)).

## Audit and traceability
- Keep a full audit log under Library Root and a structured mirror under App Support.
- Log both edit-confirm actions and archive-apply actions.

## Build and QA gate
Build, install and acceptance rules live only in [AGENTS.md](../AGENTS.md) under "Change closeout".
