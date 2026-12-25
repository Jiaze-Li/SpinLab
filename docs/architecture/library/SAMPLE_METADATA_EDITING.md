# Library Sample Metadata Editing

## Edit chain

```
LibraryDetailView
  → LibraryFeatureStore+Facade.saveLibrarySampleEdits()
  → LibraryFeatureStore+SampleEdit.saveLibrarySampleEdits(useCase:)
  → SaveLibrarySampleEditsUseCase.execute
      → LibrarySampleEditService.apply          (field ownership check)
      → LibraryStore.updateSample(changeSource: "manual_edit")
```

- Sample metadata is written only through `LibrarySampleEditService`; views never write to the store or domain models. The creation entry (`NativeSampleCreationService`) is the named exception. Enforced by rule 1c (`scripts/check_sample_edit_entry.py`, see [../INDEX.md](../INDEX.md)).
- `SaveLibrarySampleEditsUseCase` refuses the save when the sample's `updatedAt` differs from the draft's base, checked before and after applying the draft.
- `LibrarySampleEditService.apply` rejects fields the Sample does not own (`LibraryFieldOwnershipRuleBook`).
- `makeDraft` marks each Metadata value with the same rule; the editor gives a field only to a value marked editable and shows the others as text, saying where they are changed. In a V2 Library the numeric growth conditions get no field either, because the Batch owns them.
- `LibraryMutationService` is not in this chain; it handles drawers and the trash.
- `LibraryStore.updateSample` adds the change to the Sample's and the Batch's history after the Sample is stored. A history that cannot be written does not undo the save: it is logged and shown as a warning. A history that cannot be read is left as it is and shown as unreadable, never as empty.

## The stored Sample record

`sample.json` is owned by `SampleRecordStore` (`LibraryStore.sampleRecords`). No other code knows where the file is, decodes it or writes it; Migration, which reads one Library and builds another, is the exception. Rule 1c checks this.

- `change(in:)` is the only way to change a stored Sample. The caller describes the change; it is applied to the record as it is on disk at that moment, so a field the caller does not touch cannot be lost. Checks that decide whether to write go inside the closure. A closure that changes nothing writes nothing.
- `create` never replaces an existing file, readable or not. A record that cannot be read is reported and left alone.
- A metadata edit owns only the fields in `LibrarySample.takeMetadata(from:)`. A new field is therefore kept by every metadata edit without being listed anywhere.
- One lock covers every change, creation and removal. It is taken after `LibraryAssetService.commitLock` when both are needed; the closure takes no other lock.
- `listed(in:)` is a cached read for lists and scans. A decision to write is never based on it.

## The stored Batch record

`batch.json` is owned by `BatchRecordStore` (`LibraryStore.batchRecords`) in the same way, under the same lock and the same check.

- `save` and `change` write the `LibraryBatch` fields; `changeFields` is for stored fields that type does not know, which are the Growths (`LibraryStore+Growth`). Each keeps what it does not write. A record that cannot be read is reported and left alone, in V1 and V2.
- A failed creation takes its own change back with `undo`, which works only while nobody else has saved the Batch since. Otherwise their record stays and only the failed creation's own Growth is removed. A Batch folder is removed only when it is empty.

## Display names

User-defined display names must never be renamed by AI or automated processes (`specs/01_PRODUCT_RULES.md`). The edit draft has no display-name field, so the edit chain cannot rename one.

## The old sample spreadsheet

SpinLab does not read or write the laboratory spreadsheet (the "Registry" XLSX): the Library and New Sample replaced it (#580). A sample that came from it keeps its ID, values, `origin: "registry"` and `legacySampleKey`; `SampleLegacyKeyMapping` still finds a stored sample by that old key. The index fields `registryInternalPath`, `registrySourcePath` and `metadataColumnOrder` stay in the file format and are only carried along.

## Results

`LibraryResultService` is the single write authority for the Result Definition Catalog (`_spinlab/result_definitions.json`) and Sample `results` in `sample.json`. Metadata edits do not own `results`, so they never change them.

## Tests

Start with `V543LibraryFieldOwnershipBoundaryTests.swift` and `SaveLibrarySampleEditsRecheckTests.swift`; for the stored record, `SampleRecordFaultTests.swift` (concurrent writers, damaged files, deletion during a write) and `BatchRecordFaultTests.swift` (another writer during a failed creation, damaged files).

## Code Map

- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+SampleEdit.swift` — runs the sample edit use case and refreshes state
- `Sources/SpinLabApp/Library/Storage/LibraryStore+ChangeLogs.swift` — reads and writes the Sample and Batch histories
- `Sources/SpinLabApp/Library/Logic/SaveLibrarySampleEditsUseCase.swift` — stale check, apply and store write for one edit
- `Sources/SpinLabApp/Library/Logic/LibrarySampleEditService.swift` — the sample-edit entry; rejects fields the Sample does not own
- `Sources/SpinLabApp/Library/Storage/SampleRecordStore.swift` — the only owner of `sample.json`: location, read, change, create, remove
- `Sources/SpinLabApp/Library/Storage/BatchRecordStore.swift` — the only owner of `batch.json`: location, read, change, undo of a failed creation
- `Sources/SpinLabApp/Library/Logic/LibraryFieldOwnership.swift` — which fields belong to the Sample or the Batch
- `Sources/SpinLabApp/Library/State/LibraryMutationService.swift` — sample deletion and trash
- `Sources/SpinLabApp/Library/Logic/LibraryResultService.swift` — single write authority for Result Definitions and Sample `results`
- `Sources/SpinLabApp/Library/Logic/LibraryResultService+Sources.swift` — checks every source Dataset of a Workbench-written value before the write, and names the source files
- `Sources/SpinLabApp/Library/UI/SampleResultsSection.swift` — Sample detail Results rows (empty slots, confirm/overwrite/clear; clicking a computed value lists its source files)
- `Sources/SpinLabApp/Library/UI/ResultDefinitionManagerView.swift` — Library Result Manager (create/edit/delete Definitions), shown in the Library Overview (`LibraryOverviewView`)
