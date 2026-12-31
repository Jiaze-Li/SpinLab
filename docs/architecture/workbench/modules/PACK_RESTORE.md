# Workbench — Pack / Restore and Save to Library

> Two persistence paths. **Pack / Restore** saves and restores the whole workspace through `AnalysisVault`; it never writes the Library. **Save to Library** writes Plots, charts and metrics into the Library; it never writes the vault. Both live in the workflow stores today, on shared protocols.

## Pack Envelope

- `AnalysisPack` (`SpinLabDomain/AnalysisPack.swift`) holds a workflow's `PackConfig` (UI and analysis settings) and `PackResult` (analysis output) plus provenance. `AnalysisVault` (`Shell/State/AnalysisVault.swift`) keeps the packs of a measurement.
- `AnalysisPackProviding` (`Shell/State/AnalysisPackProviding.swift`) uses each store’s `workflowID` and `cachedSampleKeys` (AHE uses `lastRenderedSampleKeys`). For fingerprint lookup and saving, `packInputFiles` defaults to `cachedInputFiles`. AFM excludes standard Dataset identities from file paths.
- A new workflow defines `PackConfig` / `PackResult` (`Codable`, plus `Hashable`, `Sendable` where possible), implements `AnalysisPackProviding`, and conforms `PackConfig` to `SearchQueryTextInjectable`.
- New pack fields decode with `decodeIfPresent` and a safe default; old packs must load. Decode-time migrations are allowed only on an explicitly backward-compatible path (the 3ω `migrateStateIfNeeded` moves Int-string series keys to `sampleID` keys; AHE decode rejects packs from the retired axis-override module with a message to re-run AHE).
- `cachedSearchResults` is the pack `CodingKey` in every config; renaming it needs a decode path for both names in every config.

| Workflow | `PackResult` holds | Restore rebuilds output by |
|---|---|---|
| AHE | `ingestionResult` (optional) | `rerenderForStyleChange()`, `refreshRelatedCharts()`; nil result → one `runAnalysis` (legacy exception, which refreshes related charts itself) |
| IV, XY Rotation | `ingestionResult` | `_rerenderAllTabs()`, `refreshRelatedCharts()` |
| RT | `rtResults` | `_rerenderAllTabs()`, `refreshRelatedCharts()` |
| 3ω | `ingestionResult`, optional `scalingResult` | `_rerenderAllTabsFromRestoredState()`, `_snapshotAndCacheManifestPayloads()`, `refreshRelatedCharts()` |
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

- write or pack `persistenceOutcome`, `saveMessage`, `currentRunTrace`, `warningLog` (session-only) or any save state, and never trigger a save or a Library write;
- call `runAnalysis()` or `commitRunTrace()` on the Cartesian XY workflows, except the AHE legacy path below — RSM and AFM restore re-run processing and commit a trace;
- serialize or restore rendered PNG, PDF, manifest or layout — they are re-derived;
- treat `cachedSearchResults` as canonical search state or as a selected-hit fallback;
- mutate Main Search through the secondary-slot bridge.

`loadPack()` sets `activePackID = id` and `analysisMessage = "Loaded: …"` after `restoreFromPack()` returns, so a legacy `runAnalysis` that clears `activePackID` cannot lose it; a store reporting `packRestoreErrorMessage` (`PackRestoreFailureReporting`) leaves `activePackID` nil. When their async re-read fails, AFM and RSM `restoreFromPack` set `packRestoreErrorMessage`, clear `activePackID` and put the error in `analysisMessage` themselves, correcting the optimistic "Loaded" message.

**AHE legacy exception.** A pack with `AHEPackResult.ingestionResult == nil` predates stored results. Restore first restores search and selection, then builds a selected-hits snapshot and calls `runAnalysis` once, which commits a trace and writes `analysisMessage`. It is not a template; new AHE packs always store the result.

**Side effects.** `restoreSearchState` persists the restored query text to UserDefaults (an old pack with `searchQueryText = ""` empties the search box); 3ω `persistRTQuery()` overwrites the session's RT query.

**`cachedSearchResults`** is a workflow-local persistent mirror: pack field, select-all denominator, and title-token context. Selected-hit snapshots come from canonical results plus selected IDs only.

## Save to Library

Workbench owns artifact generation; Library owns the storage namespace and cleanup. Every path goes through `LibraryPathResolver`. Save is user-triggered only, never on analysis completion. File names and indexes: [ARTIFACTS_AND_PREVIEWS.md](../../library/ARTIFACTS_AND_PREVIEWS.md).

**Formal Plot save.** `WorkflowWorkspaceResultArea` shows `FormalPlotSaveBar` when the store conforms to `FormalPlotSaving` (`Shell/State/FormalPlotSaving.swift`; `FormalPlotSaveMode` and `FormalPlotReplaceTarget` in `Shell/Logic/FormalPlotSaveMode.swift`) and `usesFormalPlotSave(isV2Library:)` is true; `WorkbenchResultHeaderShell(usesFormalPlotSave:)` then hides the legacy "Save to Library". `FormalPlotCommitting.commitFormalPlot` publishes a new Plot or replaces an opened one through `LibraryAssetService.publishPlot` / `updatePlot`.

| Conformance | Workflows | Formal save shown when |
|---|---|---|
| `SingleFigureFormalPlotSaving` | AFM, RSM | always |
| `XYCurvesFormalPlotHost` | AHE, RT, 3ω | V2 Library and an `analysisCapture` exists |
| none | IV, XY Rotation | never (legacy save only) |

`FormalPlotReopening` (RT, 3ω) lets `App/SpinLabAppState+FormalPlots.swift` reopen a saved Plot into its workspace.

**Legacy save.** `persistToLibrary()` runs through `WorkbenchSaveCoordinating` (`Shell/State/WorkbenchSaveCoordinating.swift`): `executeSave` → `SaveActiveChartToLibraryUseCase` (`PersistChartArtifactUseCase` + `PersistMeasurementDataUseCase`) for AHE, IV, RT, XY, 3ω; `executeRSMSave` → `SaveRSMChartToLibraryUseCase` with an `RSMSaveProjection` built inline in `RSMWorkspaceStore`; `executeAFMSave` → `SaveAFMChartToLibraryUseCase`. The coordinator records `persistenceOutcome` on the workflow’s own `WorkbenchLibraryLink`, sets `currentRunTrace = outcome.trace` without calling `commitRunTrace()`, calls `didCompleteSave`, then sets `saveMessage`. Success and partial success also refresh related charts before the completion callback.

- All seven stores conform to `ActiveChartProviding` (PNG, manifest, sample keys, `buildActiveChartMetrics()` → `PendingMetricEntry`). The save use cases persist this projection and never infer metric names, units, view identity or workflow semantics.
- Save must not mutate search, selection, `TabRenderState`, `ingestionResult`, vault state, or trigger analysis or re-render.
- Restore leaves enough state (`lastLibraryRootPath`, sample keys) that save works after restore without a new search; it never restores metric records or save outcome. Metric override candidates are save-time state, never pack state.
- Workbench never reads Library preview artifacts; it re-ingests raw files. Stale artifacts are shown by Library (`RecomputeStaleBannerView`, `RecomputePreviewPanel`); recompute is a Workbench run.

## Guard Tests

`V4117AnalysisPackVaultTests`, `V5114PackRestoreNoTraceCommitTests`, `V537PackRestoreModuleBoundaryTests`, `V535TabRenderStatePackTests`, `V537SaveModuleBoundaryTests`, `V4111SaveActiveChartToLibraryUseCaseTests`, `V41217MeasurementPlotIndexTests`.
