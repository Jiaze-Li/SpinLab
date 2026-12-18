# Inbox Architecture — Dispatch Entry

> **Status**: current. This folder is organised by region × layer and covers every Inbox layer.
> **Source**: `docs/architecture/INDEX.md` routes by region; this file routes by layer inside the Inbox region.

## Directory Layout

| File | Layer | Scope |
|---|---|---|
| `INDEX.md` | — | Dispatch entry (this file) |
| `ROUTING_PIPELINE.md` | Consume | Parse → Route → Match → Evaluate → Presentation; layer boundaries; algorithm rules |
| `RULES_AUTHORING.md` | Edit | Rules Panel 5-section structure, Save semantics, Auto-Sync engine, Bootstrap |
| `CONFIRM_AND_APPLY.md` | Workflow | Pending queue, draft confirm, Apply/Apply All, Clear Imports, audit timing |
| `OUTPUT_CONTRACTS.md` | Contract | Sidecar fields, tag normalization, registry lookup, Inbox→Library write boundary |
| `AGENT_CLI.md` | Workflow | Headless commands for the local Agent: read-only preview, questions and answers, sample lookup |

## Reading Order

1. **ROUTING_PIPELINE.md** — how a file becomes a pending item with routing metadata
2. **RULES_AUTHORING.md** — how routing rules are configured and persisted
3. **CONFIRM_AND_APPLY.md** — how the user commits or discards pending items
4. **OUTPUT_CONTRACTS.md** — what gets written to disk when apply completes
5. **AGENT_CLI.md** — how the local Agent previews a folder without the GUI

## Cross-Domain Boundaries

This directory describes Inbox-internal behavior only. Cross-domain contracts live in:

- `specs/01_PRODUCT_RULES.md` — PO promises (staged processing, manual confirmation, atomicity, audit, Clear Imports safety)
- `specs/03_DATA_MODEL.md` — Sample-centred data model (entities, identifiers, K1–K13); existing formats must still be checked in code and owning contracts
- `specs/04_UI_RULES.md` — Design tokens (fonts, spacing, buttons) consumed by Inbox UI
