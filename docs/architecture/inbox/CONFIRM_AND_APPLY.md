# Inbox Confirm and Apply

From a pending item to a committed Library write. The product contract (staged processing, user confirmation as the authority, Apply Selected / Apply All, multi-target apply, Clear Imports safety, audit) is in [`specs/01_PRODUCT_RULES.md`](../../../specs/01_PRODUCT_RULES.md); this file says how the code does it.

## Draft

- Parsed workflow, sample, channels and conditions are pre-filled suggestions; the user may change any of them before Apply.
- File-level sample information may fill a missing channel sample key; one channel never fills another.
- Edits stay in the item's draft and do not re-route live: **Save Draft** stores them, **Revert Draft** restores the parsed baseline, **Recompute Route** re-reads every pending item with the current rules.
- Drawer display: a matched sample is shown when exactly one candidate fits; `?` when none or several ([routing](ROUTING_PIPELINE.md#match)).
- Apply Selected asks for confirmation when required workflow tags are missing (`pendingMissingRequiredTagLabels`).

## Discarded files (page)

Dropping or choosing a folder runs `InboxPageDiscardPlanner`, which uses the agent CLI's scan (`InboxAgentMeasurementScanner`, `discardsStrayLogs` off for a folder inside a personal archive folder) so page and CLI decide the same ([rule](../../../specs/01_PRODUCT_RULES.md), [CLI](AGENT_CLI.md)). Planned files are kept in `InboxFeatureStore.pendingDiscards`, listed by the Inbox page with their reason, and left out of the import. **Move to Trash** (after a confirmation) runs `InboxAgentDiscardRunner`, which moves a file only if it still has the planned bytes. Only stray logs enter this plan. The Inbox page lists incomplete inputs separately with the reason from MeasurementCompleteness.importIssue and leaves their files in place. **Keep Files** cancels the plan without changing the pending imports or moving any files.

## Which items Apply takes

`ApplyCoordinator` checks the Library layout and migration markers before recording any confirmation. `InboxArchiveApplyService.apply` repeats that check before each file.

`ApplyCoordinator.matchedPending` requires explicit `v2Targets` in the draft. Each Sample UID must be non-empty and unique. Every target awaiting ingestion must name an active Sample (`InboxArchiveApplyService.canApplyV2`).

Apply Selected takes the selected item if eligible. Apply All takes every eligible item and leaves the rest in the queue. A failure in one item never undoes another.

## Apply (`InboxArchiveApplyService.apply`)

Folder drops retain the scanner's relative companion paths on the pending item. Manual Apply verifies every
selected file together. A single file drop, an older pending item without that list, or a file added after the
drop cannot bring new neighbours into the archive.

Manual Apply passes the confirmed target, workflow and device to the same archive placement, append-only writer and
readback used by [the relay](AGENT_CLI.md#measurement-relay-relay). A missing route, question or failed readback
keeps the item pending. The original path supplies provenance and the confirmed draft stays authoritative. Only the
verified archive copy supplies the Source bytes. A file already inside its archive is verified in place.

Each target Sample goes through separate stages, recorded in `V2TargetApplyResult`:

1. **Ingest**: `LibraryAssetService.ingestSource` stores the file as a Source of that Sample with a deterministic operation ID and the captured context (values equal to the rule reading are `rule`, edited ones `manual`, unresolved stay unknown). A target already ingested is never re-sent. New devices found in the context are added to the Sample's device table.
2. **Standardize**: `V2SourceStandardizationCoordinator` makes the Dataset from the stored copy; a refused mapping is reported as "file saved, no dataset made".
3. **Auto plot**: queued when the workflow's applied preset asks for it.

An item stays in the queue until every target has stored its Source and reached a final standardization answer; only the unfinished stages run again.

## Clear Imports

**Clear Imports** empties the pending queue, discard plan and per-item interaction state (`PendingCleanupService`); **Clear Selected** removes one item. Neither deletes any file: pending items point at the user's original files, and nothing in a Library is touched.

## Audit log

`AuditLogger` appends one JSON line per event to `<Library Root>/Logs/import_audit.log` and to `import_audit.log` under the app's `logs/` folder in Application Support. Both edit-confirm and archive-apply actions are logged.

- Edit-confirm (`InboxDraftAuditRecorder`): **Save Draft** writes `save_draft`, **Revert Draft** writes `revert_draft`, and Apply writes `confirm_draft` for each item it takes, before any of that item's apply events. Each event carries the draft's workflow, sample, conditions, V2 targets, the routing draft's file sample and channel overrides, and the Samples it points at (V2 targets, else the route's samples). Draft events go only to the App Support log when the Library is missing, uninitialized, unsupported or blocked by migration markers.
- Apply writes `apply_import` events per target and stage (`stage` = `ingest` or `standardize`).
- Rules Book saves write `save_rules_section` to the App Support log only, since a Rules Book belongs to the app, not to a Library ([saving](../rules/RULES_AUTHORING.md#saving)).
- A log reaching 1 MB moves to the next numbered archive (`import_audit.log.1` is the oldest, then `.2`, ...) and a new file is started. Archives are never replaced or deleted, so the whole history stays. A failed log write is reported through `AppLogger` and does not fail the apply or the save.

## UI

Inbox fills the app-wide three-column shell: the queue and the operation panel (Import Files, Recompute Route, Clear Imports, Clear Selected) in Primary, the selected item's inspector (route editing, draft, Apply, Apply All) in Detail. Visual rules: [`specs/04_UI_RULES.md`](../../../specs/04_UI_RULES.md).

## Tests

`Task5BIntegrationTests.swift`, `WP1CoordinationTests.swift`, `V213InboxClosedLoopTests.swift`, `InboxDraftAuditTests.swift`, `V270AuditLoggerTests.swift`.

## Code Map

- `Sources/SpinLabApp/Inbox/State/InboxFeatureStore.swift` — pending queue state, selection, import task
- `Sources/SpinLabApp/Inbox/State/ApplyCoordinator.swift` — picks eligible items and applies them one by one
- `Sources/SpinLabApp/Inbox/State/ApplyProgressState.swift` — apply progress model
- `Sources/SpinLabApp/Inbox/State/InboxArchiveApplyService.swift` — Source ingestion, standardization, audit events
- `Sources/SpinLabApp/Inbox/State/InboxDeviceTableSyncService.swift` — adds newly seen devices to a Sample's device table on V2 ingest
- `Sources/SpinLabApp/Inbox/State/InboxDraftAuditRecorder.swift` — edit-confirm audit events (save, revert, confirm)
- `Sources/SpinLabApp/Inbox/State/InboxWorkflowService.swift` — import and recompute orchestration over the queue
- `Sources/SpinLabApp/Inbox/State/InboxFacade.swift` — App-level Inbox capability facade
- `Sources/SpinLabApp/Inbox/State/PendingCleanupService.swift` — Clear Imports
- `Sources/SpinLabApp/Inbox/Logic/InboxConfirmationDraftBuilder.swift` — builds the confirmation draft from a pending item
- `Sources/SpinLabApp/Inbox/UI/InboxView.swift` — Inbox root view
- `Sources/SpinLabApp/Inbox/UI/InboxViewModel.swift` — transient UI state and operation projection
- `Sources/SpinLabApp/Inbox/UI/InboxOperationPanel.swift` — Import / Recompute Route / Clear buttons
- `Sources/SpinLabApp/Inbox/UI/InboxInspectorPanel.swift` — Detail-column inspector
- `Sources/SpinLabApp/Inbox/UI/InboxSelectionWorkbenchPanel.swift` — route and draft editing, V2 targets, Apply / Apply All
- `Sources/SpinLabApp/Inbox/UI/InboxProgressOverlays.swift` — progress overlay during import and apply
- `Sources/SpinLabCore/AuditEvent.swift` — one audit event
- `Sources/SpinLabCore/AuditLogger.swift` — audit log writer with size rotation
- `Sources/SpinLabDomain/Capabilities/AuditLogging.swift` — injectable audit logging capability
