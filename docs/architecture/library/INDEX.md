# Library Architecture — Dispatch Entry

> **Status**: current. This folder is organised by region × layer and covers every Library layer.
> **Source**: `docs/architecture/INDEX.md` routes by region; this file routes by layer inside the Library region.

## Directory Layout

| File | Layer | Scope |
|---|---|---|
| `INDEX.md` | — | Dispatch entry (this file) |
| `BROWSE_AND_SELECTION.md` | Browse | Root view, column shell, selection, search/filter, detail section ordering |
| `ARCHIVE_STORAGE.md` | Storage | Authority per layout, writers, sidecar file contract, V2 assets, V1→V2 migration |
| `SAMPLE_METADATA_EDITING.md` | Edit | Sample edit chain, Registry write-back/diff/lookup, display names, Results |
| `ARTIFACTS_AND_PREVIEWS.md` | Artifacts | `_spinlab` chart/metric layout, readers and writers, recompute banner, chart audit |

## Area Rules

Area rules add to the seven architecture rules in [`../INDEX.md`](../INDEX.md); statuses are verified the same way.

- **L1. Library read and write failures are reported.** A failed read or write of Library data is thrown, logged through `AppLogger`/`LibraryLogger`, or handed on so the UI can show it; it is never turned into `false`, `nil` or an empty value, or only printed to stderr. (Rule 5 in Library; checkups #345 and #366 found the same problem twice.)

| ID | Status | How it is kept |
|---|---|---|
| L1 | Enforced | `scripts/check_library_failures_reported.py` (silent catch blocks and try? on file or JSON operations in the Library area; the baseline only shrinks, cleared by #375) |

## Reading Order

1. **BROWSE_AND_SELECTION.md** — how Library presents and navigates archived measurements
2. **ARCHIVE_STORAGE.md** — what is authoritative on disk, who writes it, and the sidecar contract
3. **SAMPLE_METADATA_EDITING.md** — how sample metadata is edited and synced with the Registry
4. **ARTIFACTS_AND_PREVIEWS.md** — how chart/metric artifacts are stored, resolved, and previewed

## Why Layer Names Differ from Inbox

Inbox core verbs: parse/route/review/apply. Library core verbs: browse/select/edit/sync/preview. Applying Inbox layer names to Library would hide its distinct responsibilities: filesystem index maintenance, sample projection, sidecar maintenance, and artifact discovery.

## Cross-Domain Boundaries

This directory describes Library-internal behavior only. Cross-domain contracts live in:

- `specs/01_PRODUCT_RULES.md` — PO promises (audit log, Clear Imports safety, display name protection)
- `specs/03_DATA_MODEL.md` — Sample-centred data model (entities, identifiers, K1–K13); existing formats must still be checked in code and owning contracts
- `specs/04_UI_RULES.md` — Design tokens (fonts, spacing, buttons) consumed by Library UI
- [`../inbox/CONFIRM_AND_APPLY.md`](../inbox/CONFIRM_AND_APPLY.md) — Inbox apply, which writes measurement files and sidecars into the Library
