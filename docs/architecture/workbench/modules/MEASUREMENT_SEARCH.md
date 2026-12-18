# Workbench — Measurement Search and Selection

> Main Search and Selection: what search returns, who owns search and selection state, and how analysis reads them.

## Search Semantics

- Search returns hits only: no artifact loading and no analysis on completion.
- `SearchWorkflowMeasurementsUseCase` returns two kinds of hit. Legacy hits come from Library sidecars and use sidecar condition names, never invented variable names. Standard (V2) hits come from the Dataset catalog: workflow, conditions, channels and time come from the stored Source context (never a path or file name), identity is the Dataset ID, and only workflows registered in `WorkbenchV2InputRegistry` (`afm`, `ahe`, `3w`, `RT`, `rsm`) receive them.
- Text matching uses workflow aliases, Sample key, batch, file name, conditions and channels; numeric terms match the Sample's numeric tags within tolerance. Workflow aliases are the normalized workflow ID, display name and canonical ID from the Rule Book definitions, so a Rule Book workflow ID is searchable with no code change; there is no alias table.
- Condition projection from Rules lives in `WorkbenchFeatureStore`.
- Cross-domain contracts: sidecar file contract [ARCHIVE_STORAGE.md](../../library/ARCHIVE_STORAGE.md#sidecar-v1) (Inbox apply → Workbench read); sample-key semantics (`SampleKeyNormalizer`, `SampleSemanticDescriptor`) change Inbox drawer matching, search and ingestion together.

## Three Representations

| Layer | Type | Lifetime | Purpose |
|---|---|---|---|
| Canonical search | `WorkbenchMainSearchRuntime` state, read as `WorkbenchSearchSnapshot` (`queryText`, `results`, `isRunning`, `message`) | per workflow, session | the only search truth |
| Run-scoped selection | `WorkbenchSelectedHitsSnapshot` | one analysis run | canonical results + selected IDs; never falls back to `cachedSearchResults` |
| Persistent mirror | workflow-local `cachedSearchResults` (+ `cachedSampleNumericDisplay`) | per store, packed | pack field, select-all denominator, title-token context |

`WorkbenchMainSearchRuntime` owns the workflow-keyed query texts, results, messages and running flags; `WorkbenchFeatureStore` is the facade views call. The runtime projects results into each store's mirror and clears it (`projectSearchResults` / `clearSearchMirrors`, one branch per workflow). The canonical reset for one workflow is `clearWorkflowMeasurementSearch(workflowID:)`; a store's `clearResults` is workflow cleanup, not a search reset (3ω's also clears RT-slot state). Search state survives route switches per workflow.

## Selection

`WorkbenchSelectionRuntime` owns workflow-keyed selected IDs: `toggle`, `selectAll(for:denominator:)`, `deselectAll`, `seed` (pack restore, through `WorkbenchFeatureStore.seedSelection`), `selectedCount`, `isAllSelected`. The facade passes the denominator, which is the store's `cachedSearchResults`. Each store holds a non-canonical `weak var selectionReading: (any SelectionReading)?` for pack serialization and for restore-time snapshot rebuilds (AHE legacy restore, 3ω manifest cache); never for live analysis input. The 3ω `rt` slot's `selectedRTHit` is a separate selection model and never enters `WorkbenchSelectedHitsSnapshot` or `WorkbenchSearchSnapshot`.

## Rules

- Analysis entry (`runAnalysis(selectedHitsSnapshot:)`) consumes `WorkbenchSelectedHitsSnapshot`; no analysis path reads `cachedSearchResults` as input, and no shell path treats it as canonical.
- Search owns no selected IDs, ingestion, plot output, overrides or preservation state. Selection owns no query, results, running or message state and no ingestion.
- Analysis, rerender, plot controls (title, legend, labels), preservation and save never read or write query, results, running, message or `cachedSearchResults`; search never depends on `TabRenderState`, render output or manifests. Selection changes never mutate search; workflow stores are never the source of top-level search status.
- Pre-v4.1.3 workflow IDs `A`/`B` are not recognized anywhere (no compatibility code); persisted data must use `ahe`/`3w`.
- Pack restore writes canonical search only through `restoreSearchState` and selection only through `seed` ([PACK_RESTORE.md](PACK_RESTORE.md)).

## Code

`Shell/State/WorkbenchMainSearchRuntime.swift`, `WorkbenchSearchSnapshot.swift`, `WorkbenchSelectionRuntime.swift`, `WorkbenchSelectedHitsSnapshot.swift`; `Shell/Logic/SearchWorkflowMeasurementsUseCase.swift`, `WorkbenchV2InputRegistry.swift`; `SpinLabDomain/WorkflowSearchModels.swift`; `Shell/UI/WorkflowHitRow.swift`; `Library/Storage/LibraryAccessCapability.swift` (index reads for search).

Guard tests: `V320WorkflowSearchAcrossDrawersTests`, `V5114SearchUseCaseCapabilityInjectionTests`, `V537WorkbenchSearchMirrorTests`, `V537AHESearchSnapshotConsumptionTests`, `V537XYSearchSnapshotConsumptionTests`, `V537ThreeOmegaSearchSnapshotConsumptionTests`, `V537WorkbenchSelectionShellTests`, `V537WorkbenchSelectedHitsSnapshotTests`, `SelectionSemanticsConvergenceGuardTests`.
