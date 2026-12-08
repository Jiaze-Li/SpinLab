# Library Browse and Selection

## Column Shell

Library renders inside the app-wide `AppWorkspaceShell` (see [SHELL_BLOCKS](../workbench/SHELL_BLOCKS.md)). Never use raw `HSplitView` with hardcoded frames in Library workspace views.

- Left column width is persisted via `@AppStorage`.
- The right column is the inspector/output panel: details, measurement conditions, sidecar data, artifact previews.

## Selection

Browser Preview and the Existing Drawer are distinct UI concepts and each owns an **independent
full selection triple** on `LibraryFeatureStore`:

- `librarySelectedPrefix` / `librarySelectedBatchId` / `librarySelectedSampleId` — drawer selection.
  Detail editing/mutations (sample edit draft, measurement-set CRUD, applied-measurement cascade
  delete) always act on this triple, never on the browser triple.
- `libraryBrowserSelectedPrefix` / `libraryBrowserSelectedBatchId` / `libraryBrowserSelectedSampleId`
  — browser/preview-tree selection. Registry/preview navigation writes only this triple.

`libraryActiveSelectionSource` (`.browser` / `.drawer`) is **not** an ownership marker for a shared
selection — it is Detail-pane presentation/focus state: which of the two independent triples the
Detail pane currently displays. `LibraryFeatureStore.currentSelectionSampleId` resolves the
Detail-facing sample id from whichever triple is focused, so read-only Detail projections
(Workbench Results, Measurement Data, Measurement Plot Index) follow focus while mutations stay
drawer-only.

Selection state is owned by `LibraryFeatureStore` and projected via `LibraryFeatureStore+Projection.swift`. The projection maps the current selection and measurement item to view-facing models.

`LibrarySelectionSync` provides two pure reconciliation functions — `syncBrowserSelection` (validates
against preview-derived groups) and `syncDrawerSelection` (validates against existing/drawer
groups). `LibraryPrimaryView` calls both independently whenever their respective backing data
changes, regardless of which pane is currently focused, so the unfocused pane's selection never
goes stale. Neither function reads or writes the other triple.

`syncDrawerSelection` itself is reused by two call sites, not owned solely by
`LibraryPrimaryView`: the view's own reconciliation call above, and
`LibraryFeatureStore.normalizeLibrarySelection()`. The store path wraps the same pure function
with state writeback (assigning the normalized triple back onto `librarySelectedPrefix` /
`librarySelectedBatchId` / `librarySelectedSampleId`) and the pre-existing conditional
`commitSelection()` call — persistence only fires when normalization resolves to a non-nil prefix
and batch; a cleared selection (e.g. existing groups empty) updates state but does not commit.

Interaction-state persistence (`SpinLabInteractionSnapshot` top-level fields, restored via
`InteractionSnapshotCoordinator`, and the parallel `LibraryInteractionState` under
`snapshot.libraryView`, restored via `LibraryViewModel.persistInteractionState` /
`restoredInteractionState()`) each carry both triples independently.

A legacy on-disk snapshot, written before the split, carried only one shared selection triple plus
`libraryActiveSelectionSource` recording which pane that triple semantically belonged to.
`InteractionSnapshotMigration.migrate` reads that recorded source and routes the legacy triple to
the matching owner, leaving the other triple at its nil/default:

- saved source `.browser` → legacy triple becomes the browser triple; the drawer triple is
  reconciled to nil/default.
- saved source `.drawer` → legacy triple becomes the drawer triple; the browser triple is
  reconciled to nil/default.

In other words, migration preserves the semantic owner the legacy `libraryActiveSelectionSource`
already recorded — it does not leave the browser fields nil unconditionally. See
`Tests/SpinLabAppTests/V570LibrarySelectionSnapshotMigrationTests.swift` for the migration
regression coverage (both source cases, plus a schema-v2 snapshot round-tripping both triples
unchanged).

## Search and Filter

Search is presented in `LibrarySearchViews.swift`, with search state in `LibraryWorkspaceState+Search.swift`. The ViewModel owns transient filter text; the FeatureStore applies it to the projected item list.

## Detail Section Ordering

The detail column (`LibraryDetailView.swift`) renders sections in a fixed order defined by `LibraryWorkspaceSections.swift`. Section order must not vary by selection state or be driven by individual view logic.

Visual rules (spacing, fonts): `specs/04_UI_RULES.md`.

## Invariants

- Library workspace views use `AppWorkspaceShell`, never raw `HSplitView`.
- Left column width persists across sessions.
- Detail section order is fixed and driven by `LibraryWorkspaceSections`; views must not reorder it locally.

## Tests

Start with `V513LibraryFeatureStoreFacadeTests.swift`, `V260MeasurementsDisplayTests.swift`,
`V226LibrarySelectionSyncTests.swift` (pure sync-function coverage),
`V570LibraryBrowserDrawerSelectionSplitTests.swift` (browser/drawer independence regression coverage),
`V570LibrarySelectionSnapshotMigrationTests.swift` (legacy-snapshot-to-owner migration coverage), and
`V570LibraryDetailMutationAndDirtyGuardTests.swift` (Detail mutation-permission scope + Drawer
dirty-edit-session save/discard coverage, including saving a Drawer draft while Browser owns Detail
focus).

## Code Map

- `Sources/SpinLabApp/Library/State/LibraryFeatureStore.swift` — Library feature store: stored state, init, and configureFacade wiring
- `Sources/SpinLabApp/Library/State/LibraryFeatureStoreOutcomes.swift` — outcome enums and result structs for library feature store operations
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+Facade.swift` — public facade API wrapping detailed methods with injected cross-store callbacks
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+DrawerSelection.swift` — selection state changes, deferred selection guard, and selection normalization
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+Projection.swift` — selection-driven projection load + measurement set CRUD + cascade deletion
- `Sources/SpinLabApp/Library/State/LibraryState.swift` — raw Library state model (drawers, measurements, selection IDs)
- `Sources/SpinLabApp/Library/UI/LibraryPrimaryView.swift` — Primary-pane content (Registry/Preview browser, Existing Drawer, search); current split-view replacement for the retired `LibraryView*.swift` family — see `Tests/SpinLabAppTests/PR1LibraryWorkspaceLifecycleTests.swift`
- `Sources/SpinLabApp/Library/UI/LibraryDetailView.swift` — Detail pane; resolves the displayed sample from whichever selection triple is currently focused
- `Sources/SpinLabApp/Library/UI/LibraryWorkspaceState.swift` — cross-pane UI state shared between Primary and Detail (dialogs, disclosure state, preview-derived data, `selectionEntry`/`resolveSelectedSample`)
- `Sources/SpinLabApp/Library/UI/LibraryViewModel.swift` — AppState action forwarder + interaction state binding for the Library panes
- `Sources/SpinLabApp/Library/UI/LibrarySelectionSync.swift` — pure browser/drawer selection reconciliation functions (`syncBrowserSelection` / `syncDrawerSelection`)
- `Sources/SpinLabApp/Library/State/LibraryInteractionModels.swift` — `LibrarySelectionSource`, `LibraryPendingSelectionChange` and `LibraryInteractionState`
- `Sources/SpinLabApp/App/InteractionStateModels.swift` — the `SpinLabInteractionSnapshot` fields that persist both selection triples; `Sources/SpinLabApp/App/InteractionSnapshotCapture.swift` copies the Library store's selection into them
- `Sources/SpinLabApp/Library/UI/LibraryAppContext.swift` — what the Library panes read from and ask of the running app (App implements it)
- `Sources/SpinLabApp/Library/UI/LibraryWorkspaceSections.swift` — defines and orders detail column sections
- `Sources/SpinLabApp/Library/UI/LibraryViewSupport.swift` — shared view helpers and modifiers
- `Sources/SpinLabApp/Library/UI/LibrarySampleDetailHeaderView.swift` — sample detail header (name, drawer, status badges)
- `Sources/SpinLabApp/Shared/UI/MetadataViews.swift` — shared metadata display views (condition chips, tag badges) used in Library panels
