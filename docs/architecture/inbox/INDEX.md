# Inbox Architecture — Dispatch Entry

> **Status**: current. This folder is organised by region × layer and covers every Inbox layer.
> **Source**: `docs/architecture/INDEX.md` routes by region; this file routes by layer inside the Inbox region.

## Directory Layout

| File | Layer | Scope |
|---|---|---|
| `INDEX.md` | — | Dispatch entry (this file) |
| `ROUTING_PIPELINE.md` | Consume | Intake and duplicates, Parse → Route → Match → Evaluate; layer boundaries |
| `CONFIRM_AND_APPLY.md` | Workflow | Draft, Apply eligibility, V1 and V2 apply, Clear Imports, audit log |
| `AGENT_CLI.md` | Workflow | Headless commands for the local Agent: read-only preview, questions and answers, sample lookup |

## Reading Order

1. **ROUTING_PIPELINE.md** — how a file becomes a pending item with routing metadata
2. **CONFIRM_AND_APPLY.md** — how the user commits or discards pending items, and what apply writes
3. **AGENT_CLI.md** — how the local Agent previews a folder without the GUI

The Rules Book that drives parsing and routing is edited in the Rules region: [RULES_AUTHORING.md](../rules/RULES_AUTHORING.md). The sidecar file contract and Registry lookup are in the Library region: [ARCHIVE_STORAGE.md](../library/ARCHIVE_STORAGE.md#sidecar-v1), [SAMPLE_METADATA_EDITING.md](../library/SAMPLE_METADATA_EDITING.md#registry).

## Cross-Domain Boundaries

This directory describes Inbox-internal behavior only. Cross-domain contracts live in:

- `specs/01_PRODUCT_RULES.md` — PO promises (staged processing, manual confirmation, duplicate import detection, atomicity, audit, Clear Imports safety)
- `specs/03_DATA_MODEL.md` — Sample-centred data model (entities, identifiers, K1–K13); existing formats must still be checked in code and owning contracts
- `specs/04_UI_RULES.md` — Design tokens (fonts, spacing, buttons) consumed by Inbox UI
