# Library Architecture — Dispatch Entry

> **Status**: current. This folder is organised by region × layer and covers every Library layer.
> **Source**: `docs/architecture/INDEX.md` routes by region; this file routes by layer inside the Library region.

## Directory Layout

| File | Layer | Scope |
|---|---|---|
| `INDEX.md` | — | Dispatch entry (this file) |
| `BROWSE_AND_SELECTION.md` | Browse | Root view, column shell, selection, search/filter, detail section ordering |
| `ARCHIVE_STORAGE.md` | Storage | Drawer/index/settings, filesystem→app state sync, archive canonical, audit log |
| `SAMPLE_METADATA_EDITING.md` | Edit | Sample edit transaction, registry diff/sync, display name protection |
| `SIDECAR_AND_CONDITIONS.md` | Contract | Sidecar reading/display in Library, conditions/tags, Inbox/Workbench shared boundary |
| `ARTIFACTS_AND_PREVIEWS.md` | Artifacts | `_spinlab` chart/metric artifacts, preview, path resolver, Workbench write boundary |

## Area Rules

Area rules add to the seven architecture rules in [`../INDEX.md`](../INDEX.md); statuses are verified the same way.

- **L1. Library read and write failures are reported.** A failed read or write of Library data is thrown, logged through `AppLogger`/`LibraryLogger`, or handed on so the UI can show it; it is never turned into `false`, `nil` or an empty value, or only printed to stderr. (Rule 5 in Library; checkups #345 and #366 found the same problem twice.)

| ID | Status | How it is kept |
|---|---|---|
| L1 | Enforced | `scripts/check_library_failures_reported.py` (silent catch blocks and try? on file or JSON operations in the Library area; the baseline only shrinks, cleared by #375) |

## Reading Order

1. **BROWSE_AND_SELECTION.md** — how Library presents and navigates archived measurements
2. **ARCHIVE_STORAGE.md** — how the drawer/index is loaded, synced, and written
3. **SAMPLE_METADATA_EDITING.md** — how sample metadata is edited and registry-synced
4. **SIDECAR_AND_CONDITIONS.md** — what sidecar data Library reads and how conditions/tags are displayed
5. **ARTIFACTS_AND_PREVIEWS.md** — how chart/metric artifacts are stored, resolved, and previewed

## Why Layer Names Differ from Inbox

Inbox core verbs: parse/route/review/apply. Library core verbs: browse/select/edit/sync/preview. Applying Inbox layer names to Library would hide its distinct responsibilities: filesystem index maintenance, sample projection, sidecar display, and artifact discovery.

## Cross-Domain Boundaries

This directory describes Library-internal behavior only. Cross-domain contracts live in:

- `specs/01_PRODUCT_RULES.md` — PO promises (audit log, Clear Imports safety, display name protection)
- `specs/03_DATA_MODEL.md` — Sample-centred data model (entities, identifiers, K1–K13); existing formats must still be checked in code and owning contracts
- `specs/04_UI_RULES.md` — Design tokens (fonts, spacing, buttons) consumed by Library UI
- `docs/architecture/inbox/OUTPUT_CONTRACTS.md` — Sidecar schema canonical source of truth (Library is read-only consumer; see SIDECAR_AND_CONDITIONS.md)
