# Library Browse and Selection

## Column Shell

Library renders inside the app-wide Navigation | Primary | Detail `AppWorkspaceShell` (see [SHELL_BLOCKS](../workbench/SHELL_BLOCKS.md)). Never use raw `HSplitView` with hardcoded frames in Library workspace views.

- Divider widths are persisted for the whole app by `WorkspaceLayoutState` (UserDefaults), its only writer.
- Primary holds the Library Overview, the Existing Drawer and search; Detail shows the selected sample, its measurements, conditions and chart previews.

## Selection

The Library has one selection: `librarySelectedPrefix` / `librarySelectedBatchId` / `librarySelectedSampleId` on `LibraryFeatureStore`. Detail shows this sample and every Detail change acts on it; with no sample selected a change does nothing (`canMutateLibraryDetailSelection`). `selectDrawer(prefix:batchId:sampleId:)` sets the three together.

Leaving a sample with unsaved edits, to another sample or another Library page, always asks first (Save, Discard or stay). The waiting navigation is held by `LibraryFeatureStore+DrawerSelection`.

The projection (`LibraryFeatureStore+Projection.swift`) maps the current selection and measurement item to view-facing models.

`LibrarySelectionSync.syncDrawerSelection` is the one pure function that validates the selection against the stored groups. `LibraryPrimaryView` calls it when the groups change, and `LibraryFeatureStore.normalizeLibrarySelection()` calls it and stores the result; it persists the selection only when it resolves to a prefix and a batch, so a cleared selection (no groups) updates state without a save.

`SpinLabInteractionSnapshot` keeps the selection between launches (`InteractionSnapshotCoordinator`), and `LibraryInteractionState` under `snapshot.libraryView` keeps the page's own state. Keys that older snapshots still hold for the removed browser selection are ignored.

## Search and Filter

Search UI is `LibrarySearchViews.swift` and `SearchWorkspaceSectionView`. Filters live in `LibraryWorkspaceState` (`+Search`); `executeSearch` matches samples with `LibraryViewComputationService.matchesSearch`, including Growth layer conditions in a V2 Library.

## Detail Section Order

`LibraryDetailView` renders the sample detail sections in one fixed order (header, growth, notes, attachments, results, device geometry, V2 assets, measurement data, measurements done, metadata). Section order must not vary by selection state or be driven by individual view logic. `LibraryWorkspaceSections.swift` holds the Settings and Search section views.

The Library page and the Trash page show what the last Library action reported (`LibraryActionMessage`): its error, otherwise its message.

Visual rules (spacing, fonts): `specs/04_UI_RULES.md`.

## Invariants

- Library workspace views use `AppWorkspaceShell`, never raw `HSplitView`.
- Divider widths persist across sessions through `WorkspaceLayoutState` only.
- Detail section order is fixed in `LibraryDetailView`; views must not reorder it locally.

## Tests

Start with `V513LibraryFeatureStoreFacadeTests.swift`, `V260MeasurementsDisplayTests.swift`,
`V226LibrarySelectionSyncTests.swift` (pure sync-function coverage),
`V570LibraryDetailMutationAndDirtyGuardTests.swift` (Detail changes need a selected sample),
`PR1LibraryNavigationTransactionTests.swift` (a dirty draft defers a navigation) and
`PR191SaveAndSwitchOutcomeTests.swift` (saving a draft and switching).

## Code Map

- `Sources/SpinLabApp/Library/State/LibraryFeatureStore.swift` — Library feature store: stored state, init, and configureFacade wiring
- `Sources/SpinLabApp/Library/State/LibraryFeatureStoreOutcomes.swift` — outcome enums and result structs for library feature store operations
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+Facade.swift` — public facade API wrapping detailed methods with injected cross-store callbacks
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+DrawerSelection.swift` — selection state changes, the waiting navigation of a dirty draft, and selection normalization
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+Projection.swift` — selection-driven projection load + measurement set CRUD + cascade deletion
- `Sources/SpinLabApp/Library/State/LibraryState.swift` — raw Library state model (drawers, measurements, selection IDs)
- `Sources/SpinLabApp/Library/UI/LibraryPrimaryView.swift` — Primary-pane content (Library Overview, Existing Drawer, search); current split-view replacement for the retired `LibraryView*.swift` family — see `Tests/SpinLabAppTests/PR1LibraryWorkspaceLifecycleTests.swift`
- `Sources/SpinLabApp/Library/UI/LibraryDetailView.swift` — Detail pane of the selected sample
- `Sources/SpinLabApp/Library/UI/LibraryWorkspaceState.swift` — cross-pane UI state shared between Primary and Detail (dialogs, disclosure state, search)
- `Sources/SpinLabApp/Library/UI/LibraryViewModel.swift` — AppState action forwarder + interaction state binding for the Library panes
- `Sources/SpinLabApp/Library/State/LibrarySelectionSync.swift` — pure selection reconciliation (`syncDrawerSelection`)
- `Sources/SpinLabApp/Library/State/LibraryInteractionModels.swift` — `LibraryInteractionState`
- `Sources/SpinLabApp/App/InteractionStateModels.swift` — the `SpinLabInteractionSnapshot` fields that persist the selection; `Sources/SpinLabApp/App/InteractionSnapshotCapture.swift` copies the Library store's selection into them
- `Sources/SpinLabApp/Library/UI/LibraryAppContext.swift` — what the Library panes read from and ask of the running app (App implements it)
- `Sources/SpinLabApp/Library/UI/LibraryWorkspaceSections.swift` — Settings and Search section views
- `Sources/SpinLabApp/Library/UI/LibraryViewComputationService.swift` — detail field grouping, display helpers and search matching
- `Sources/SpinLabApp/Library/State/LibraryPreviewComputationService.swift` — groups stored samples by prefix and batch for the pages
- `Sources/SpinLabApp/Library/UI/LibrarySheets.swift` — Library confirmation dialog and the sample history sheet
- `Sources/SpinLabApp/Library/UI/MeasurementDataSectionView.swift` — latest saved metric values of the selected sample
- `Sources/SpinLabApp/Library/UI/LibraryMeasurementDataPresenter.swift` — groups stored measurement data into device/method/range rows for display
- `Sources/SpinLabApp/Library/UI/LibraryMeasurementsDoneSection.swift` — archived measurements list of the selected sample
- `Sources/SpinLabApp/Library/UI/LibraryViewSupport.swift` — shared view helpers and modifiers
- `Sources/SpinLabApp/Library/UI/LibrarySampleDetailHeaderView.swift` — sample detail header (name, drawer, status badges)
- `Sources/SpinLabApp/Shared/UI/MetadataViews.swift` — shared metadata display views (condition chips, tag badges) used in Library panels
