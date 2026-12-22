# Inbox Confirm and Apply

From a pending item to a committed Library write. The product contract (staged processing, user confirmation as the authority, Apply Selected / Apply All, multi-target apply, Clear Imports safety, audit) is in [`specs/01_PRODUCT_RULES.md`](../../../specs/01_PRODUCT_RULES.md); this file says how the code does it.

## Draft

- Parsed workflow, sample, channels and conditions are pre-filled suggestions; the user may change any of them before Apply.
- File-level sample information may fill a missing channel sample key; one channel never fills another.
- Edits stay in the item's draft and do not re-route live: **Save Draft** stores them, **Revert Draft** restores the parsed baseline, **Recompute Route** re-reads every pending item with the current rules.
- Drawer display: a matched sample is shown when exactly one candidate fits; `?` when none or several ([routing](ROUTING_PIPELINE.md#match)).
- Apply asks for confirmation when required workflow tags are missing (`PendingTagReadiness`).

## Discarded files (page)

Dropping or choosing a folder runs `InboxPageDiscardPlanner`, which uses the agent CLI's scan (`InboxAgentMeasurementScanner`, `discardsEmpty` off for a folder inside a personal archive folder) so page and CLI decide the same ([rule](../../../specs/01_PRODUCT_RULES.md), [CLI](AGENT_CLI.md)). Planned files are kept in `InboxFeatureStore.pendingDiscards`, listed by the Inbox page with their reason, and left out of the import. **Move to Trash** (after a confirmation) runs `InboxAgentDiscardRunner`, which moves a file only if it still has the planned bytes. A single dropped empty measurement can also produce a plan. **Keep Files** cancels the plan without changing the pending imports or moving any files.

## Which items Apply takes

`ApplyCoordinator.matchedPending` decides, per layout of the open Library (`LibraryLayoutRouter`):

- **V1**: an item is eligible when its routing verdict is `libraryMatched` with at least one target.
- **V2**: an item is eligible when its draft has explicit `v2Targets`, each non-empty and unique, and every target not yet ingested names an active (not trashed) Sample (`InboxArchiveApplyService.canApplyV2`).

Apply Selected takes the selected item if eligible; Apply All takes every eligible item and leaves the rest (review-required items) in the queue. Items are applied one after another; a failure in one never undoes another.

## V1 apply (`InboxArchiveApplyService.apply`)

For each route target of one file:

1. The destination is `<sample drawer>/measurements/<workflow>/<file name>` (`LibraryDestinationSubpath`, `General` without a workflow) with its sidecar `<file name>.spinlab.json` beside it.
2. Measurement and sidecar both present: the target is skipped as already applied. Only one of them present: apply fails closed (`destinationArtifactMismatch`), nothing is overwritten or deleted.
3. The copy and the sidecar are staged in one `LibraryWriteTransaction` for all targets of the file and committed together; any failure rolls back every target. An incomplete rollback is reported (`RollbackFailure` inside `CommitFailure`), never swallowed.

The sidecar is composed at apply time from the confirmed draft (`SidecarCompositionUseCase.composeSidecarV2`): rule snapshot from the parsed hints, draft values that differ from the rule values as `userOverrides`, the final target sample as `sampleKey`, and the measurement timestamp resolved once per file. Its schema is described in [Library storage](../library/ARCHIVE_STORAGE.md#sidecar-v1).

## V2 apply (`InboxArchiveApplyService.applyV2`)

Each target Sample goes through separate stages, recorded in `V2TargetApplyResult`:

1. **Ingest**: `LibraryAssetService.ingestSource` stores the file as a Source of that Sample with a deterministic operation ID and the captured context (values equal to the rule reading are `rule`, edited ones `manual`, unresolved stay unknown). A target already ingested is never re-sent. New devices found in the context are added to the Sample's device table.
2. **Standardize**: `V2SourceStandardizationCoordinator` makes the Dataset from the stored copy; a refused mapping is reported as "file saved, no dataset made".
3. **Auto plot**: queued when the workflow's applied preset asks for it.

An item stays in the queue until every target has stored its Source and reached a final standardization answer; only the unfinished stages run again.

## Clear Imports

**Clear Imports** empties the pending queue, discard plan and per-item interaction state (`PendingCleanupService`); **Clear Selected** removes one item. Neither deletes any file: pending items point at the user's original files, and nothing in a Library is touched.

## Audit log

`AuditLogger` appends one JSON line per event to `<Library Root>/Logs/import_audit.log` and to `import_audit.log` under the app's `logs/` folder in Application Support. Both edit-confirm and archive-apply actions are logged.

- Edit-confirm (`InboxDraftAuditRecorder`): **Save Draft** writes `save_draft`, **Revert Draft** writes `revert_draft`, and Apply writes `confirm_draft` for each item it takes, before any of that item's apply events. Each event carries the draft's workflow, sample, conditions, V2 targets, the routing draft's file sample and channel overrides, and the Samples it points at (V2 targets, else the route's samples); a `confirm_draft` without an edited draft says `parsed values`. With no Library open, a draft event goes to the App Support log only.
- V1 apply writes one `apply_import` event per file and attempt, with result `applied`, `skipped_existing` or `failed` (failures carry the reason and whether rollback was complete).
- V2 apply writes `apply_import` events per target and stage (`stage` = `ingest` or `standardize`).
- Rules Book saves write `save_rules_section` to the App Support log only, since a Rules Book belongs to the app, not to a Library ([saving](../rules/RULES_AUTHORING.md#saving)).
- A log reaching 1 MB moves to the next numbered archive (`import_audit.log.1` is the oldest, then `.2`, ...) and a new file is started. Archives are never replaced or deleted, so the whole history stays. A failed log write is reported through `AppLogger` and does not fail the apply or the save.

## UI

Inbox fills the app-wide three-column shell: the queue and the operation panel (Import Files, Recompute Route, Clear Imports, Clear Selected) in Primary, the selected item's inspector (route editing, draft, Apply, Apply All) in Detail. Visual rules: [`specs/04_UI_RULES.md`](../../../specs/04_UI_RULES.md).

## Tests

`V230ApplyTests.swift`, `LibraryWriteTransactionRollbackTests.swift`, `V213InboxClosedLoopTests.swift`, `InboxDraftAuditTests.swift`, `V270AuditLoggerTests.swift`.

## Code Map

- `Sources/SpinLabApp/Inbox/State/InboxFeatureStore.swift` — pending queue state, selection, import task
- `Sources/SpinLabApp/Inbox/State/ApplyCoordinator.swift` — picks eligible items and applies them one by one
- `Sources/SpinLabApp/Inbox/State/ApplyProgressState.swift` — apply progress model
- `Sources/SpinLabApp/Inbox/State/InboxArchiveApplyService.swift` — V1 transactional copy + sidecar, V2 staged ingest/standardize, audit events
- `Sources/SpinLabApp/Inbox/State/InboxDeviceTableSyncService.swift` — adds newly seen devices to a Sample's device table on V2 ingest
- `Sources/SpinLabApp/Inbox/State/InboxDraftAuditRecorder.swift` — edit-confirm audit events (save, revert, confirm)
- `Sources/SpinLabApp/Inbox/State/PendingTagReadiness.swift` — missing required tags before Apply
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
- `Sources/SpinLabApp/Library/Storage/LibraryWriteTransaction.swift` — staged measurement + sidecar writes with commit and reported rollback (V1)
- `Sources/SpinLabCore/AuditEvent.swift` — one audit event
- `Sources/SpinLabCore/AuditLogger.swift` — audit log writer with size rotation
- `Sources/SpinLabDomain/Capabilities/AuditLogging.swift` — injectable audit logging capability
- `Sources/SpinLabCore/ServiceOutcome.swift` — success / skip / failure result type
