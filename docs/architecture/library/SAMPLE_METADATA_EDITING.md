# Library Sample Metadata Editing

## Edit chain

```
LibraryDetailView
  → LibraryFeatureStore+Facade.saveLibrarySampleEdits()
  → LibraryFeatureStore+SampleEdit.saveLibrarySampleEdits(useCase:)
  → SaveLibrarySampleEditsUseCase.execute
      → LibrarySampleEditService.apply          (field ownership check)
      → LibraryStore.updateSample(changeSource: "manual_edit")
      → LibraryRegistrySyncService.syncEditedSample   (V1, non-native samples only)
```

- Sample metadata is written only through `LibrarySampleEditService`; views never write to the store or domain models. The creation entry (`NativeSampleCreationService`) and the Registry read path are the named exceptions. Enforced by rule 1c (`scripts/check_sample_edit_entry.py`, see [../INDEX.md](../INDEX.md)).
- `SaveLibrarySampleEditsUseCase` refuses the save when the sample's `updatedAt` differs from the draft's base, checked before and after applying the draft.
- `LibrarySampleEditService.apply` rejects fields the Sample does not own (`LibraryFieldOwnershipRuleBook`).
- `makeDraft` marks each Metadata value with the same rule; the editor gives a field only to a value marked editable and shows the others as text, saying where they are changed. In a V2 Library the numeric growth conditions get no field either, because the Batch owns them.
- `LibraryMutationService` is not in this chain; it handles drawers, trash and the Registry refresh review.
- `LibraryStore.updateSample` adds the change to the Sample's and the Batch's history after the Sample is stored. A history that cannot be written does not undo the save: it is logged and shown as a warning. A history that cannot be read is left as it is and shown as unreadable, never as empty.

## The stored Sample record

`sample.json` is owned by `SampleRecordStore` (`LibraryStore.sampleRecords`). No other code knows where the file is, decodes it or writes it; Migration, which reads one Library and builds another, is the exception. Rule 1c checks this.

- `change(in:)` is the only way to change a stored Sample. The caller describes the change; it is applied to the record as it is on disk at that moment, so a field the caller does not touch cannot be lost. Checks that decide whether to write go inside the closure. A closure that changes nothing writes nothing.
- `create` never replaces an existing file, readable or not. A record that cannot be read is reported and left alone.
- A metadata edit or Registry refresh owns only the fields in `LibrarySample.takeMetadata(from:)`. A new field is therefore kept by every metadata edit without being listed anywhere.
- One lock covers every change, creation and removal. It is taken after `LibraryAssetService.commitLock` when both are needed; the closure takes no other lock.
- `listed(in:)` is a cached read for lists and scans. A decision to write is never based on it.

## The stored Batch record

`batch.json` is owned by `BatchRecordStore` (`LibraryStore.batchRecords`) in the same way, under the same lock and the same check.

- `save` and `change` write the `LibraryBatch` fields; `changeFields` is for stored fields that type does not know, which are the Growths (`LibraryStore+Growth`). Each keeps what it does not write. A record that cannot be read is reported and left alone, in V1 and V2.
- A failed creation takes its own change back with `undo`, which works only while nobody else has saved the Batch since. Otherwise their record stays and only the failed creation's own Growth is removed. A Batch folder is removed only when it is empty.

## Display names

User-defined display names must never be renamed by AI or automated processes (`specs/01_PRODUCT_RULES.md`). The edit draft has no display-name field, so the edit chain cannot rename one.

## Registry

**Write-back (V1 only).** After a manual edit of a non-native sample in a V1 Library, `LibraryRegistrySyncService.syncEditedSample` writes the change into the Registry XLSX through `LibraryXLSXSyncService`: it checks field ownership again, edits a temporary working copy, backs up the original, refuses if the file's fingerprint changed meanwhile, and replaces the file atomically. It also writes the metadata and numeric log sheets. A V2 Library never writes the Registry XLSX (#580).

**Read direction, "Sync Registry" (V1 only).** `LibraryRegistryParser` parses the XLSX, `LibraryDiffEngine` computes the difference from Library drawers, and the user reviews it before `LibrarySyncService.applyBatch` / `applyAll` writes drawers. In a V2 Library the page hides the whole Registry section (`RegistryWorkspaceSectionView.isOffered`), and both apply calls refuse to run.

**Rows the sync leaves out.** `LibraryDiffEngine.diff` leaves these rows out on purpose, so that a sync never damages stored samples. The review counts and the Library log do not mention them (#880):

- the row stands for a Registry sample that is in the Trash;
- the row's key belongs to a sample created in the app;
- the row matches several stored samples of its batch by substrate;
- the row matches one sample created in the app by substrate: it is that sample, so it is not new.

The engine records a reason for the first three in `LibraryDiff.warnings`, which nothing reads. The page and the log show only the parser's warnings, such as a key that the XLSX defines twice. Offering this sync again, in any Library, requires showing these reasons first (#880).

**Lookup.** `RegistryLookupRuleBook` decides which sheets are searched:

- Sheets prefixed `__` or listed in `excludedSheetNames` are skipped.
- A sheet is indexed only if it has a sample-ID column matched by `sampleHeaderAliases` in `library_import_rules.json`.
- A query goes directly from normalised sample ID to the indexed rows.
- The prefix-to-sheet mapping is display metadata only; lookup does not depend on it.

## Results

`LibraryResultService` is the single write authority for the Result Definition Catalog (`_spinlab/result_definitions.json`) and Sample `results` in `sample.json`. Registry apply and metadata edits do not own `results`, so they never change them.

## Tests

Start with `V220LibraryDiffEngineTests.swift`; for the stored record, `SampleRecordFaultTests.swift` (concurrent writers, damaged files, deletion during a write) and `BatchRecordFaultTests.swift` (another writer during a failed creation, damaged files).

## Code Map

- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+SampleEdit.swift` — runs the sample edit use case and refreshes state
- `Sources/SpinLabApp/Library/Storage/LibraryStore+ChangeLogs.swift` — reads and writes the Sample and Batch histories
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+Logs.swift` — Registry manual and metadata logs for the UI
- `Sources/SpinLabApp/Library/Logic/SaveLibrarySampleEditsUseCase.swift` — stale check, apply, store write and V1 Registry write-back for one edit
- `Sources/SpinLabApp/Library/Logic/LibrarySampleEditService.swift` — the sample-edit entry; rejects fields the Sample does not own
- `Sources/SpinLabApp/Library/Storage/SampleRecordStore.swift` — the only owner of `sample.json`: location, read, change, create, remove
- `Sources/SpinLabApp/Library/Storage/BatchRecordStore.swift` — the only owner of `batch.json`: location, read, change, undo of a failed creation
- `Sources/SpinLabApp/Library/Logic/LibraryFieldOwnership.swift` — which fields belong to Sample, Batch or Registry
- `Sources/SpinLabApp/Library/Logic/LibraryRegistryParser.swift` — parses the XLSX Registry into diff input
- `Sources/SpinLabApp/Library/Logic/LibraryDiffEngine.swift` — computes the difference between Registry and Library drawers
- `Sources/SpinLabApp/Library/Logic/LibraryXLSXSyncService.swift` — safe XLSX write-back: working copy, backup, fingerprint check, atomic replace
- `Sources/SpinLabApp/Library/Logic/LibraryRegistrySyncService.swift` — Registry write-back for an edited sample; metadata and numeric log sheets
- `Sources/SpinLabApp/Library/State/LibraryMutationService.swift` — drawer creation and deletion, trash, and Registry refresh review
- `Sources/SpinLabApp/Library/Registry/SampleRegistry.swift` — Registry lookup entry point
- `Sources/SpinLabApp/Library/Registry/RegistryLookupRuleBook.swift` — lookup policy: sheet indexing and query path
- `Sources/SpinLabApp/Library/Registry/RegistrySheetFilter.swift` — sheet inclusion and exclusion
- `Sources/SpinLabApp/Library/Registry/XLSXSheetValueReader.swift` — reads typed cell values from Registry sheets
- `Sources/SpinLabApp/Inbox/Logic/RegistrySubstrateRuleBook.swift` — substrate-level Registry rules consumed by Inbox routing
- `Sources/SpinLabApp/Library/State/RegistryCoordinator.swift` — coordinates Registry sync with Library drawers on load and refresh
- `Sources/SpinLabApp/Library/State/RegistryFacade.swift` — Registry lookup and sync operations for the App shell
- `Sources/SpinLabApp/Library/State/RegistryLifecycleService.swift` — Registry load, refresh, and version lifecycle
- `Sources/SpinLabApp/Library/Logic/LibraryResultService.swift` — single write authority for Result Definitions and Sample `results`
- `Sources/SpinLabApp/Library/Logic/LibraryResultService+Sources.swift` — checks every source Dataset of a Workbench-written value before the write, and names the source files
- `Sources/SpinLabApp/Library/UI/SampleResultsSection.swift` — Sample detail Results rows (empty slots, confirm/overwrite/clear; clicking a computed value lists its source files)
- `Sources/SpinLabApp/Library/UI/ResultDefinitionManagerView.swift` — Library Result Manager (create/edit/delete Definitions), shown in the Library Overview (`LibraryManagementDetailView`)
