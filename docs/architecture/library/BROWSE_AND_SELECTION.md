# Library Browse and Selection

## Column Shell

Library renders inside the app-wide Navigation | Primary | Detail `AppWorkspaceShell` (see [SHELL_BLOCKS](../workbench/SHELL_BLOCKS.md)). Never use raw `HSplitView` with hardcoded frames in Library workspace views.

- Divider widths are persisted for the whole app by `WorkspaceLayoutState` (UserDefaults), its only writer.
- Primary holds the Registry/Preview browser, the Existing Drawer and search; Detail shows the selected sample, its measurements, conditions and chart previews.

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

A legacy snapshot written before the split carried one shared triple plus `libraryActiveSelectionSource`. `InteractionSnapshotMigration.migrate` gives that triple to the pane the saved source names (`.browser` or `.drawer`) and leaves the other triple at nil/default (`V570LibrarySelectionSnapshotMigrationTests.swift`).

## Search and Filter

Search UI is `LibrarySearchViews.swift` and `SearchWorkspaceSectionView`. Filters live in `LibraryWorkspaceState` (`+Search`); `executeSearch` matches samples with `LibraryViewComputationService.matchesSearch`, including Growth layer conditions in a V2 Library.

## Detail Section Order

`LibraryDetailView` renders the sample detail sections in one fixed order (header, pending changes, growth, notes, attachments, results, device geometry, V2 assets, measurement data, measurements done, metadata). Section order must not vary by selection state or be driven by individual view logic. `LibraryWorkspaceSections.swift` holds the Settings, Registry and Search section views.

Visual rules (spacing, fonts): `specs/04_UI_RULES.md`.

## Invariants

- Library workspace views use `AppWorkspaceShell`, never raw `HSplitView`.
- Divider widths persist across sessions through `WorkspaceLayoutState` only.
- Detail section order is fixed in `LibraryDetailView`; views must not reorder it locally.

## Tests

Start with `V513LibraryFeatureStoreFacadeTests.swift`, `V260MeasurementsDisplayTests.swift`,
`V226LibrarySelectionSyncTests.swift` (pure sync-function coverage),
`V570LibraryBrowserDrawerSelectionSplitTests.swift` (browser/drawer independence regression coverage),
`V570LibrarySelectionSnapshotMigrationTests.swift` (legacy-snapshot-to-owner migration coverage),
`V570LibraryDetailMutationAndDirtyGuardTests.swift` (Detail mutation-permission scope),
`PR1LibraryNavigationTransactionTests.swift` (a dirty Drawer draft defers a navigation) and
`PR191SaveAndSwitchOutcomeTests.swift` (saving a Drawer draft and switching, also while Browser owns
Detail focus).

## Code Map

- `Sources/SpinLabApp/Library/State/LibraryFeatureStore.swift` — Library feature store: stored state, init, and configureFacade wiring
- `Sources/SpinLabApp/Library/State/LibraryFeatureStoreOutcomes.swift` — outcome enums and result structs for library feature store operations
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+Facade.swift` — public facade API wrapping detailed methods with injected cross-store callbacks
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+DrawerSelection.swift` — selection state changes, the waiting navigation of a dirty draft, and selection normalization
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
- `Sources/SpinLabApp/Library/UI/LibraryWorkspaceSections.swift` — Settings, Registry and Search section views
- `Sources/SpinLabApp/Library/UI/LibraryViewComputationService.swift` — detail field grouping, display helpers and search matching
- `Sources/SpinLabApp/Library/State/LibraryPreviewComputationService.swift` — pure computation of Registry preview groups and the actionable preview index
- `Sources/SpinLabApp/Library/UI/LibrarySheets.swift` — Library confirmation dialog and log sheets
- `Sources/SpinLabApp/Library/UI/MeasurementDataSectionView.swift` — latest saved metric values of the selected sample
- `Sources/SpinLabApp/Library/UI/LibraryMeasurementDataPresenter.swift` — groups stored measurement data into device/method/range rows for display
- `Sources/SpinLabApp/Library/UI/LibraryMeasurementsDoneSection.swift` — archived measurements list of the selected sample
- `Sources/SpinLabApp/Library/UI/LibraryViewSupport.swift` — shared view helpers and modifiers
- `Sources/SpinLabApp/Library/UI/LibrarySampleDetailHeaderView.swift` — sample detail header (name, drawer, status badges)
- `Sources/SpinLabApp/Shared/UI/MetadataViews.swift` — shared metadata display views (condition chips, tag badges) used in Library panels
