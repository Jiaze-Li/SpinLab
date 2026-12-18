# Workbench — Measurement Search

> Search layer: how sidecar fields are consumed, condition projection, workflow ID aliases, and what the file list returned by search means.

## Search Semantics

- Workbench search fields must use sidecar condition names, never invent new variable names.
- Search accepts old (`"A"` / `"B"`) and new (`"ahe"` / `"3w"`) workflow IDs as query aliases; persisted data uses new IDs only.
- Search returns file list only — no auto-loading of artifacts, no auto-analysis on search completion.
- Condition projection from Rules lives in `WorkbenchFeatureStore`; the store reads condition definitions and exposes searchable condition fields (`SP-002`).

## Cross-Domain Dependencies

- **Sidecar schema canonical**: `docs/architecture/inbox/OUTPUT_CONTRACTS.md` — Workbench search reads sidecar fields written by Inbox apply; schema changes must maintain the Inbox → Workbench read contract.
- **Library sidecar display**: `docs/architecture/library/SIDECAR_AND_CONDITIONS.md` — Library presents the same sidecar from the Library storage perspective; Workbench reads it from the filesystem during search.
- **Sample key semantics** (`SP-009`, `SP-012`): changes to `SampleKeyNormalizer` or `SampleSemanticDescriptor` affect Inbox drawer matching, Workbench search, and ingestion together.

## Boundary Rules

| Shared point | Classification | Risk |
|---|---|---|
| Condition projection from Rules lives in Workbench store | `coordination_surface` (`SP-002`) | Verify rule reload path when editing condition definitions or Workbench condition options. |
| Workbench search reads Library sidecars and Import semantics | `coordination_surface` (`SP-009`) | Sample key semantics affect search, ingestion, and drawer matching together. |

## Deferred Boundary Debt

### Library Search — Workflow ID Alias Expansion

> Not blocking Inbox → Library archival. Recorded for future Search/Rules integration gate.

Library and Workbench search currently perform workflow ID alias expansion via hardcoded mappings (e.g. `RT`, `MR`, `IV` → canonical workflow IDs). Rules Book-defined workflow IDs can be stored in Library sidecars, but alias expansion is not driven by the Rules Book — it is resolved in the search layer using a fixed alias table.

**What still works:** raw workflow ID search continues to function correctly. Measurements stored under Rules Book-defined IDs (e.g. `RT`) are findable by that exact ID string.

**What is deferred:** alias resolution that would let search understand workflow ID synonyms as declared by the Rules Book rather than as a hardcoded table. This means a user querying by one alias form may not hit results stored under a different alias form unless both happen to be in the hardcoded table.

**Future gate:** a Search/Rules integration gate should replace the hardcoded workflow alias expansion with Rules Book-driven workflow alias metadata. At that point the alias table becomes a runtime projection from the Rules Book, and new workflow IDs defined in the Rules Book automatically participate in search aliasing without a code change.

**Risk surface:** `coordination_surface` between the Search module and Rules Book. Any Rules Book change that adds or renames workflow IDs does not automatically update search alias expansion until this debt is resolved.

## Search Module Contract Notes

> The Search module is a default Main Board module (formerly referred to as Search Shell).

The base ownership rules are in [Search Boundary](#search-boundary) and [Selection Boundary](#selection-boundary) below. This section covers search-specific semantics: sidecar field consumption, three-layer representation, workflow ID aliasing, and mirror bridge rules.

- Canonical search lifecycle orchestration lives behind the `WorkbenchFeatureStore` facade in `WorkbenchMainSearchRuntime`:
  - query text
  - search results
  - running/loading state
  - status message
  - all keyed by workflow
- `WorkbenchFeatureStore` remains the public read/write facade for existing views and mirror bridges.
- `WorkbenchFeatureStore` keeps compatibility mirrors only:
  - workflow-local `cachedSearchResults`
  - workflow-local numeric display caches
  - legacy `searchMessages` bridge for existing tests/callers
- `WorkbenchMainSearchRuntime` is the canonical owner of search state; the store forwards to it and no longer owns the Main Search orchestration loop.
- Search state is preserved per workflow on route switch by default.
- Canonical clear path is `clearSearch`; workflow-local `clearResults` is not canonical search reset.
- Search does not own selection IDs, workflow scientific analysis, plot payload/layout/image output, title/legend/axis overrides, or rerender preservation state.
- Analysis and rerender paths must not mutate canonical search query/results/running/message.

Current temporary bridge and risk:

- canonical `searchResults` is mirrored into workflow-local `cachedSearchResults`
- `cachedSearchResults` is a workflow-local mirror, not canonical search state
- this is a known duplicate-state surface and can drift if updates diverge
- migration direction is a single shell-facing adapter/read surface that replaces mirrored result caches

### Three-Layer Search/Selection Representation

Search and selection state are represented in three distinct layers:

| Layer | Type | Lifetime | Purpose |
|---|---|---|---|
| **Canonical search** | `WorkbenchSearchSnapshot` | Ephemeral; per run | Query text, results, running state, status message — owned by Search Module / `WorkbenchFeatureStore`. |
| **Run-scoped selected hits** | `WorkbenchSelectedHitsSnapshot` | Ephemeral; per analysis entry | Selected hits for a single analysis run — built from canonical search results plus selected IDs; it does not fall back to `cachedSearchResults`. |
| **Persistent mirror** | `cachedSearchResults` | Persistent; per workflow store | Pack save/restore, selection denominator, auto-label/title context, nil-snapshot legacy fallback. |

`WorkbenchSearchSnapshot` is the canonical run-scoped read surface for query text, results, running state, and status message.

`cachedSearchResults` remains for workflow-local responsibilities only:

- selection UI denominator/source (`isAllSelected`, `selectAll`, `deselectAll`)
- pack save/restore compatibility field
- local auto-label/title context
- nil-snapshot `runAnalysis` legacy/restore fallback

No current path incorrectly reads `cachedSearchResults` instead of a snapshot.

Forbidden usage:

- New analysis paths must not read `cachedSearchResults` as primary analysis input.
- New shell UI paths must not treat `cachedSearchResults` as canonical search results.
- Plot controls/rerender/preservation paths must not mutate canonical search or `cachedSearchResults`.

Future test (Save / Pack Module):

- pack-restore isAllSelected reflects restored `cachedSearchResults`, not empty (regression guard against restoreFromPack ordering errors)

## Search Boundary

- Canonical owner: `WorkbenchMainSearchRuntime`, behind the `WorkbenchFeatureStore` facade
- Canonical state:
  - `searchQueryTexts`
  - `searchResults`
  - `searchMessages`
  - `searchRunning`
- Scope model:
  - all canonical search state is workflow-keyed
  - route switch preserves per-workflow search state by default
- Workflow-local projections/caches:
  - `cachedSearchResults`
  - `cachedSampleNumericDisplay`
  - workflow-specific query defaults such as `rtQuery`
- Canonical read surface for shell-triggered analysis:
  - `WorkbenchSearchSnapshot` (`queryText`, `results`, `isRunning`, `message`)
- Read path:
  - Shell search UI reads `WorkbenchFeatureStore` for query text, result lists, status messages, and running state.
  - Workflow rows read workflow-local cached results and numeric display projections.
- Forbidden reverse dependencies:
  - Workflow stores must not become the source of truth for top-level search status.
  - Search UI must not infer canonical search results from render output or canvas state.
  - New analysis paths must not use `cachedSearchResults` as primary analysis input.
  - New shell UI paths must not treat `cachedSearchResults` as canonical search state.
  - Plot controls/title/legend/rerender paths must not read/write search query/results/running/message.
  - Plot controls/title/legend/rerender/preservation paths must not mutate `cachedSearchResults`.
  - Search state must not depend on `TabRenderState`, `TabRenderOutput`, manifest payload, or image/layout output.

### Search Module does not own

- selection IDs (`selectedSearchResultIDs`)
- workflow scientific ingestion/analysis state
- plot payload/layout/image output
- title/legend/axis override state
- rerender preservation state

### Search Module reset rules

- canonical reset: `clearSearch` resets query/results/message/running for one workflow key
- workflow-local `clearResults` is not canonical Search Module clear
- analysis/rerender must not implicitly clear search state

### Search Module and Selection Module relationship

- Search Module owns hit-list and query lifecycle state
- Selection Module owns selected IDs
- Selection Module consumes hit identities from `WorkbenchSearchSnapshot`
- Selection Module must not mutate query/results/running/message except through explicit Search Module API
- Select All denominator must be explicit; current transition denominator is workflow-local `cachedSearchResults`

## Selection Boundary

- Canonical owner: `WorkbenchSelectionRuntime`
- Canonical state:
  - workflow-keyed `selectedIDsByWorkflow` (private; read through `selectedIDs(for:)`)
  - selection mutations: `toggle(_:for:)`, `selectAll(for:denominator:)`, `deselectAll(for:)`, `seed(_:for:)` (pack restore path)
  - `selectedCount(for:)` / `isAllSelected(for:denominator:)`
  - run-scoped `WorkbenchSelectedHitsSnapshot` (built by `WorkbenchMainSearchRuntime`, read from runtime)
- Current state:
  - `WorkbenchSelectionRuntime` is the canonical selection owner; selected IDs no longer live in workflow stores
  - `WorkbenchSelectedHitsSnapshot` is the run-scoped selected-hit read surface
- `cachedSearchResults` remains local mirror / selection denominator / pack compatibility
  - workflow-local `selectionReading` typed bridge (`weak var selectionReading: (any SelectionReading)?` on each workflow store, injected by `WorkbenchFeatureStore`) is a non-canonical read surface; it does not own selection state. `WorkbenchSelectionRuntime` conforms to `SelectionReading`.
  - the typed `selectionReading` bridge is intentional and deferred — removal awaits Save / Pack Module work

### Selection Module does not own

- search query text
- search result generation
- search running/message state
- plot output/layout/image state
- rerender/preservation state
- workflow scientific ingestion/calculation

### Selection Module and Workflow Function relationship

- Workflow Function should consume a run-scoped `selectedHitsSnapshot`
- Workflow Function should not read workflow-local `cachedSearchResults` as primary analysis input
- nil-snapshot analysis entry remains legacy/restore compatibility only

### Clear semantics

- `clearSelection`: clears selected IDs only
- `clearSearch`: belongs to SearchShell (`query/results/message/running`)
- current `clearResults` in workflow stores is legacy mixed behavior and must not be treated as Selection Module canonical clear
- 3ω `clearResults` also resets RT-side state; this is workflow-specific cleanup, not generic Selection Module behavior

### Migration direction

- `WorkbenchSelectedHitsSnapshot` is the run-scoped selected-hit read surface.
- `selectAll` / `isAllSelected` denominator remains `cachedSearchResults` — correct by definition; denominator is intrinsically the search result set.
- `cachedSearchResults` will not be renamed now; deferred to Save / Pack Module (rename requires pack `CodingKey` backward compatibility handling).
- Possible future name: `searchResultMirror`.

### Selection regression checks

- selection toggle does not mutate search query/results/running/message
- selectAll uses declared denominator source-of-truth
- deselectAll clears selected IDs only
- clearResults behavior remains explicit and workflow-scoped
- analysis consumes selected-hit snapshot
- pack restore restores selected IDs without corrupting canonical search state

### Search Module and Workflow Function relationship

- workflow functions consume a selected-hit snapshot
- workflow functions must not own top-level search query/results/running/message
- analysis and rerender paths must not mutate Search Module lifecycle state

### Search regression checks

- title edit does not mutate search query/results/running/message
- legend edit does not mutate search query/results/running/message
- rerender path does not mutate search query/results/running/message
- selection toggle does not mutate query text
- workflow route switch preserves per-workflow search state by default
- mirror consistency after run/restore/clear while bridge still exists

## Code Map

- `Sources/SpinLabApp/Library/Storage/LibraryAccessCapability.swift` — capability protocol abstracting LibraryStore index reads for workbench search and workspace stores <!-- legitimate_cross_cutting -->
- `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchMainSearchRuntime.swift` — coordinates canonical search execution, restore, clear, and mirror sync behind the WorkbenchFeatureStore facade
- `Sources/SpinLabApp/Workbench/Shell/Logic/SearchWorkflowMeasurementsUseCase.swift` — executes measurement search queries against Library using sidecar conditions
- `Sources/SpinLabDomain/WorkflowSearchModels.swift` — domain models for search query parameters and search result types
- `Sources/SpinLabApp/Workbench/Shell/UI/WorkflowHitRow.swift` — renders a single measurement search result row in the hit list
