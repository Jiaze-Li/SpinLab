# Workbench — Pack / Restore and Formal Plot Save

**Save Analysis** stores workspace state in the vault. **New Plot** and **Replace Plot** write Library Plots. Assigning a Sample Result requires separate confirmation.

## Pack Envelope

- `AnalysisPack` (`SpinLabDomain/AnalysisPack.swift`) holds a workflow's `PackConfig` (UI and analysis settings) and `PackResult` (analysis output) plus provenance. `AnalysisVault` (`Shell/State/AnalysisVault.swift`) keeps the packs of a measurement.
- `AnalysisPackProviding` (`Shell/State/AnalysisPackProviding.swift`) uses each store’s `workflowID` and `cachedSampleKeys` (AHE uses `lastRenderedSampleKeys`). For fingerprint lookup and saving, `packInputFiles` defaults to `cachedInputFiles`. AFM excludes standard Dataset identities from file paths.
- A new workflow defines `PackConfig` / `PackResult` (`Codable`, plus `Hashable`, `Sendable` where possible), implements `AnalysisPackProviding`, and conforms `PackConfig` to `SearchQueryTextInjectable`.
- New pack fields decode with `decodeIfPresent` and a safe default; old packs must load. Decode-time migrations are allowed only on an explicitly backward-compatible path (the 3ω `migrateStateIfNeeded` moves Int-string series keys to `sampleID` keys; AHE decode rejects packs from the retired axis-override module with a message to re-run AHE).
- `cachedSearchResults` is the pack `CodingKey` in every config; renaming it needs a decode path for both names in every config.

| Workflow | `PackResult` holds | Restore rebuilds output by |
|---|---|---|
| AHE | `ingestionResult` (optional) | `rerenderForStyleChange()`; nil result → one `runAnalysis` (legacy exception, which refreshes related charts itself) |
| IV, XY Rotation | `ingestionResult` | `_rerenderAllTabs()` |
| RT | `rtResults` | `_rerenderAllTabs()` |
| 3ω | `ingestionResult`, optional `scalingResult` | `_rerenderAllTabsFromRestoredState()`, `_snapshotAndCacheManifestPayloads()` |
| RSM | nothing (`RSMPackResult` is empty) | re-reads the source file and runs `RSMPlotComputation` |
| AFM | `canonicalDataset` | reprocesses the stored dataset with `AFMPackState.processingConfiguration` |

RSM config: `RSMPackConfig { packState: RSMPackState, displayState: HeatmapTabRenderState, … }`; `RSMPackState` holds `schemaVersion`, `sourceFileIdentity`, `detectorColumnName`, `activeView` and never rendered PNG, layout, display overrides or XY `TabRenderState` fields. AFM: `AFMPackConfig` + `AFMPackState`.

## Restore Contract

Restore is the one documented exception to the sibling-mutation rule: it may write several modules' state at once, but only the fields below, and it ends by re-rendering from restored state.

| Restored state | Workflows |
|---|---|
| `cachedSearchResults`; selection via `seedSelection`; canonical search via the `restoreSearchState` callback (message "Restored from analysis pack") | all |
| `cachedInputFiles`, `cachedSampleKeys` (AHE: `lastRenderedSampleKeys`), `lastLibraryRootPath` from the vault when unset (`adoptLibraryRootIfUnset`, `Shell/State/WorkbenchLibraryLink.swift`) | all |
| `tabs` display state (`restoreStates`, `activeTab`, `showPlotGrid`, `seriesRenderMode`, `chartStyleOverrides`, `legendAnchor`), `titleTemplate`, `minGapFraction` | AHE, IV, RT, XY, 3ω |
| `heatmapDisplayState`; RSM `activeView`; AFM `processingConfiguration`, `scaleBar` | RSM, AFM |
| Workflow physics settings: IV `ch1Component`, `ch2Component`, `xCurrentBasis`, fit and angular-fit settings, applied before re-render; XY `phiOffsetOverrides`, `centerBaseline`, `linearDetrend`; 3ω `geometry`, `fitRanges`, methods, scaling target, `temperatureDependenceDisplayState`, display units | per workflow |
| 3ω `rt` slot: `rtQuery` (then `persistRTQuery()`), `selectedRTHit`, sidecar/file bridge | 3ω |
| `_titleTokens` rebuilt from restored hits | IV, RT, XY, 3ω |

Restore must not:

- write or pack `saveMessage`, `currentRunTrace`, `warningLog` (session-only) or any save state, and never trigger a save or a Library write;
- call `runAnalysis()` or `commitRunTrace()` on the Cartesian XY workflows, except the AHE legacy path below — RSM and AFM restore re-run processing and commit a trace;
- serialize or restore rendered PNG, PDF, manifest or layout — they are re-derived;
- treat `cachedSearchResults` as canonical search state or as a selected-hit fallback;
- mutate Main Search through the secondary-slot bridge.

`loadPack()` sets `activePackID = id` and `analysisMessage = "Loaded: …"` after `restoreFromPack()` returns, so a legacy `runAnalysis` that clears `activePackID` cannot lose it; a store reporting `packRestoreErrorMessage` (`PackRestoreFailureReporting`) leaves `activePackID` nil. When their async re-read fails, AFM and RSM `restoreFromPack` set `packRestoreErrorMessage`, clear `activePackID` and put the error in `analysisMessage` themselves, correcting the optimistic "Loaded" message.

**AHE legacy exception.** A pack with `AHEPackResult.ingestionResult == nil` predates stored results. Restore first restores search and selection, then builds a selected-hits snapshot and calls `runAnalysis` once, which commits a trace and writes `analysisMessage`. It is not a template; new AHE packs always store the result.

**Side effects.** `restoreSearchState` persists the restored query text to UserDefaults (an old pack with `searchQueryText = ""` empties the search box); 3ω `persistRTQuery()` overwrites the session's RT query.

**`cachedSearchResults`** is a workflow-local persistent mirror: pack field, select-all denominator, and title-token context. Selected-hit snapshots come from canonical results plus selected IDs only.

## Formal Plot Save

`WorkflowWorkspaceResultArea` always shows `FormalPlotSaveBar` for a store conforming to `FormalPlotSaving`. The bar explains why saving is unavailable, including before analysis. `FormalPlotCommitting.commitFormalPlot` uses `LibraryAssetService.publishPlot` or `updatePlot`.

| Conformance | Workflows | Formal save shown when |
|---|---|---|
| `SingleFigureFormalPlotSaving` | AFM, RSM | always |
| `XYCurvesFormalPlotHost` | AHE, RT, 3ω | always |
| none | IV, XY Rotation | never |

`FormalPlotReopening` (RT, 3ω) lets `App/SpinLabAppState+FormalPlots.swift` reopen a saved Plot into its workspace.

AHE offers Hc and R_AHE and 3ω offers α and β through `SampleResultAssignmentSheet`. Plot and pack saves do not write these values.

## Guard Tests

`V4117AnalysisPackVaultTests`, `V5114PackRestoreNoTraceCommitTests`, `V537PackRestoreModuleBoundaryTests`, `V535TabRenderStatePackTests`, `WP4AHEStoreFlowTests`, `Task6WorkbenchPlotFlowTests`, `V41217MeasurementPlotIndexTests`.
