# Workbench — Sample Work Tracker

Common read-model module behind the Workbench root **Measurements** panel. For every
concrete sample and every known workflow it shows how much data has a saved chart. It is
a read-only projection of Library facts: the tracker runs no analysis, writes no sidecar,
and persists no derived status.

```
PN70 B STO111
  3ω   │ todo     × 3 files
  IV   │ done     × 1 file
  AHE  │ no data
```

## Ownership

| Concern | Owner |
|---------|-------|
| Sample identity, `sampleKey` | `SampleKeyNormalizer` / `SampleSemanticDescriptor` (Import) — consumed, never redefined |
| Search hits | `SearchWorkflowMeasurementsUseCase` (full-library scan with an empty query) |
| Chart linkage | `LoadMeasurementPlotIndexUseCase` (read only) |
| Columns | `WorkbenchFeatureStore.workflowDefinitions` (Rule Book) |
| Paths | `LibraryPathResolver` / `LibraryRootAccess` — no hand-built paths |
| Summaries | `BuildSampleWorkSummariesUseCase` |
| Runtime state | `WorkbenchSampleWorkTrackerRuntime` (`WorkbenchFeatureStore.sampleWorkTracker`) |
| UI | `WorkbenchMeasurementsPanel`, `WorkbenchMeasurementsSampleRow`, `WorkbenchMeasurementsWorkflowCell` |
| Open-and-analyze handoff | `WorkbenchSampleHandoffCoordinator` |

The tracker scans **all** Library sidecars on its own; it never reads a workflow panel's
search results and is not refreshed by them.

## Keys

- Top-level row = `sampleKey` (`"{batchID}|{processingTokens}|{material}|{orientation}"`,
  e.g. `"PN70|B|STO|111"`). **Never group by bare `batchID`**: one batch holds several
  sample identities.
- Status unit = `sampleKey × workflowID`.
- Hits with an empty `sampleKey` form their own "unknown" row, sorted last; they are never
  merged into a known row.

## Status

`SampleWorkStatus.derive(fileCount:chartLinkedFileCount:)`:

| Status | Condition | Badge |
|--------|-----------|-------|
| `noData` | `fileCount == 0` | no data |
| `todo` | files, none chart-linked | todo |
| `partial` | `0 < linked < fileCount` | partial |
| `hasChart` | every file chart-linked | done |

- `fileCount` = distinct source files among hits for this `sampleKey × workflowID`.
- `chartLinkedFileCount` = those basenames that appear as keys of the sample's
  `MeasurementPlotIndex.entries`. Count only basenames in this workflow's own file set —
  never `entries.keys.count`, which mixes workflows of the same sample.
- A missing or unreadable plot index means 0 linked files, not an error.

## Columns and Read Model

Columns come only from `workflowDefinitions`, never hardcoded. A hit whose workflow ID is
not in the definitions is listed in the row's `unknownWorkflowIDs` ("Unknown: …"); it never
creates an ad-hoc column and is never silently dropped.

`SampleWorkSummary { sampleKey, displayTitle, workflowRows, unknownWorkflowIDs,
lastRefreshedAt, lastActivityAt }` and `WorkflowWorkSummary { sampleKey, workflowID,
workflowDisplayName, fileCount, chartLinkedFileCount, status }` live in
SpinLabDomain/SampleWorkTracker, with `MeasurementsSortOrder` (latest activity or sample name).

## Refresh

Refresh runs when the panel appears, on its Refresh button, and after an Inbox apply
(`recordRecentImport`). Workflow search and chart save do not trigger it. Extra facts (3ω
coverage `ThreeOmegaCoverageFacts`, the 2ω/3ω `ThreeOmegaBatchOverview`) load after the
summaries and never block or fail them; a generation counter drops results of an older refresh.

## Forbidden

The tracker never writes a sidecar, a per-file status file, `MeasurementPlotIndex` or any
other Library artifact; never writes sibling-module state; never calls save use cases.

## UI and Handoff

- The panel mounts directly in the Workbench root content (`WorkbenchView`), not inside a
  workflow workspace, and uses `WorkbenchUIStyle` tokens only.
- Clicking a cell with data calls `WorkbenchSampleHandoffCoordinator.openForSample`. It
  resolves the workflow through `WorkbenchV2InputRegistry`, reads that sample's hits from
  the standard Library catalog, then — through the `WorkbenchFeatureStore` facade — restores
  search state, seeds selection, opens the workflow, and calls that workflow's own
  `runAnalysis` once. It saves nothing. While an analysis is running it changes nothing and
  returns a message.

## Tests

`Tests/SpinLabAppTests/SampleWorkTracker/` — `SampleWorkStatusTests`,
`BuildSampleWorkSummariesUseCaseTests`, `SampleWorkSummaryIdentityTests`,
`WorkbenchSampleWorkTrackerRuntimeTests`.
