# C4.2 — remaining Swift test suite cleanup

## Owner decision and parallel delivery
Finish the remaining current Swift tests in one C4.2 delivery, parallel with #298 (C4.1, Ready on c01cfaba at planning time). Baseline is main including #296 (7f548531). Follow [Testing Strategy](TESTING_STRATEGY.md), [sampling audit](TEST_VALUE_SAMPLE_AUDIT.md), and the owner-confirmed [C2 deletion rules](TEST_SUITE_CLEANUP_C2_BRIEF.md). The binding calibration is **#298 second-pass owner-directed implementation**, not its overly conservative first pass. Read the C4.1 brief at #298 HEAD c01cfabad9aa30ca3cf7aca95cf383a712db7e0f (not yet necessarily on main), including its Result/Unhandled candidates. The owner explicitly requires the same threshold throughout, not increasingly conservative decisions. After C4.2 finishes, the owner may separately revisit previous batches using historical candidates; do not start that work here.

### Scope and ownership
Historical complement of the 165 C3 files and the 141 C4.1 assigned files: 126 files / 1,223 declarations. C4.1 reported the current complement as 133 files / 1,241 declarations, to be verified rather than treated as a fixed count. Regenerate using existing enumerate.py and the full C3 and C4.1 path lists (from #298 if not merged); reconcile moves, removals, and new current tests, and prior case-level B/C1/C2 decisions. Include remaining current unreviewed cases in this scope; do not re-audit settled unchanged cases, or assume a whole file was screened merely because C1/C2 touched it. Report actual reviewed cases, omissions with reason, and remaining unscreened work.

The entire C4.1 assigned path list (141 files, not just 55 modified) is owned by #298: do not edit it, its brief or its branch. Use a separate worktree and distinct fixtures; do not overwrite shared TASK_BOARD. Append only C4.2-specific progress, re-read current board immediately before updating it, preserving concurrent changes. Do not make product changes or interfere with #263.

**Active #297 AHE semantic workflow overlap:** at planning time #297 changes these six C4.2 original test files:
- `Tests/SpinLabAppTests/Assets/P2a2CorrectionTests.swift`
- `Tests/SpinLabAppTests/Assets/P2aSemanticsAndSelectionTests.swift`
- `Tests/SpinLabAppTests/Assets/WP1CoordinationTests.swift`
- `Tests/SpinLabAppTests/Assets/WP3CatalogTests.swift`
- `Tests/SpinLabAppTests/Assets/WP4AHEClosedLoopTests.swift`
- `Tests/SpinLabAppTests/Assets/WP4AHEStoreFlowTests.swift`

#297 owns these and its other current/new changed test paths. Verify live changed paths before editing and again before delivery. Start all non-overlapping C4.2 work now; do not touch #297-owned paths while its changes are unsettled. Once #297 merges, sync main via normal Deliver workflow and screen/reconcile the actual latest versions of overlapping and newly introduced relevant tests; do not reapply stale edits or overwrite functional additions. If #297 remains open at handoff, explicitly list remaining blocked paths/counts and do not claim full coverage; keep the same C4.2 task open for that small residual. No forced merge/rebase, no separate PR just for the blocked subset. When #298 merges, sync/reconcile current main and run required exact-HEAD acceptance for the final combined baseline per Testing Strategy; do not merge #298 into the working branch as a dependency or copy its edits. Do not duplicate full runs unnecessarily on an intermediate baseline if final validation will follow.

### Historical assignment (126 files)
- `Tests/SpinLabAppTests/AFM/AFMEndToEndRealFileTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMFigureFormatTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMFinalAcceptanceTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMHeatmapPayloadBuilderTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMInputAdapterTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMLineFlattenTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMPlaneLevelTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMProcessingPipelineTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMRealDataAcceptanceTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMRealFileSmokeTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMRobustPlaneIslandCoverageTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMRobustPlaneRealDataComparisonTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMRobustPlaneTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMV1ClosureTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMWorkflowWiringTests.swift`
- `Tests/SpinLabAppTests/AFM/AFMZeroReferenceTests.swift`
- `Tests/SpinLabAppTests/AFM/IBWReaderTests.swift`
- `Tests/SpinLabAppTests/AFMSpecificLayoutTests.swift`
- `Tests/SpinLabAppTests/AdaptiveSheetGeometryTests.swift`
- `Tests/SpinLabAppTests/AppWorkspaceShellContractTests.swift`
- `Tests/SpinLabAppTests/Assets/AssetDeletionTests.swift`
- `Tests/SpinLabAppTests/Assets/AssetIngestAndReadTests.swift`
- `Tests/SpinLabAppTests/Assets/AssetReviseTests.swift`
- `Tests/SpinLabAppTests/Assets/P2a2CorrectionTests.swift`
- `Tests/SpinLabAppTests/Assets/P2aPersistenceTests.swift`
- `Tests/SpinLabAppTests/Assets/P2aSemanticsAndSelectionTests.swift`
- `Tests/SpinLabAppTests/Assets/Task5BIntegrationTests.swift`
- `Tests/SpinLabAppTests/Assets/Task6FormalPlotTests.swift`
- `Tests/SpinLabAppTests/Assets/Task6StandardDatasetAnalysisTests.swift`
- `Tests/SpinLabAppTests/Assets/Task6WorkbenchPlotFlowTests.swift`
- `Tests/SpinLabAppTests/Assets/Task7AutoPlotServiceTests.swift`
- `Tests/SpinLabAppTests/Assets/Task7AutoPlotStorageTests.swift`
- `Tests/SpinLabAppTests/Assets/WP1CoordinationTests.swift`
- `Tests/SpinLabAppTests/Assets/WP1SourceIngestTests.swift`
- `Tests/SpinLabAppTests/Assets/WP2StandardizationTests.swift`
- `Tests/SpinLabAppTests/Assets/WP3CatalogTests.swift`
- `Tests/SpinLabAppTests/Assets/WP4AHEClosedLoopTests.swift`
- `Tests/SpinLabAppTests/Assets/WP4AHEStoreFlowTests.swift`
- `Tests/SpinLabAppTests/Assets/WP4ResultAssignmentTests.swift`
- `Tests/SpinLabAppTests/CartesianAxisBoundsConsolidationTests.swift`
- `Tests/SpinLabAppTests/EnvelopeBackgroundSlopeTests.swift`
- `Tests/SpinLabAppTests/GapOnlyStackingTests.swift`
- `Tests/SpinLabAppTests/InteractionMemoryStoreTests.swift`
- `Tests/SpinLabAppTests/KeychainPhoneAccessTokenStoreTests.swift`
- `Tests/SpinLabAppTests/NativeRootSymlinkTests.swift`
- `Tests/SpinLabAppTests/P0IsolatedLaunchTests.swift`
- `Tests/SpinLabAppTests/PR148LVMParserValidRowWindowTests.swift`
- `Tests/SpinLabAppTests/PR148PPMSDATLoaderBlankLineTests.swift`
- `Tests/SpinLabAppTests/PR148SecurityScopedSearchTests.swift`
- `Tests/SpinLabAppTests/PR148SelectedHitsTrayIdentityTests.swift`
- `Tests/SpinLabAppTests/PR148ZurichLVMColumnBoundaryTests.swift`
- `Tests/SpinLabAppTests/PhoneBrowserPayloadTests.swift`
- `Tests/SpinLabAppTests/PhoneGrowthSubmissionTests.swift`
- `Tests/SpinLabAppTests/PhoneNoteWritebackTests.swift`
- `Tests/SpinLabAppTests/PhoneOpsUnifiedWritebackTests.swift`
- `Tests/SpinLabAppTests/PhoneResultWritebackTests.swift`
- `Tests/SpinLabAppTests/PhoneSamplePickupTests.swift`
- `Tests/SpinLabAppTests/PublishFeatureStoreTests.swift`
- `Tests/SpinLabAppTests/SampleWorkTracker/BuildSampleWorkSummariesUseCaseTests.swift`
- `Tests/SpinLabAppTests/SampleWorkTracker/MeasurementsSortOrderTests.swift`
- `Tests/SpinLabAppTests/SampleWorkTracker/SampleWorkStatusTests.swift`
- `Tests/SpinLabAppTests/SampleWorkTracker/SampleWorkSummaryIdentityTests.swift`
- `Tests/SpinLabAppTests/SampleWorkTracker/WorkbenchSampleWorkTrackerRuntimeTests.swift`
- `Tests/SpinLabAppTests/SelectedHitsLayoutTests.swift`
- `Tests/SpinLabAppTests/SelectionSemanticsConvergenceGuardTests.swift`
- `Tests/SpinLabAppTests/Stage2A1ManifestPayloadPurityTests.swift`
- `Tests/SpinLabAppTests/Task11P1ParserFidelityTests.swift`
- `Tests/SpinLabAppTests/Task12AssignmentGuardTests.swift`
- `Tests/SpinLabAppTests/TestRecordPhase1RecomputeTests.swift`
- `Tests/SpinLabAppTests/TestRecordPhase1TimestampResolverTests.swift`
- `Tests/SpinLabAppTests/TestRecordPhase2SearchOwnershipTests.swift`
- `Tests/SpinLabAppTests/TestStorageLifecycleTests.swift`
- `Tests/SpinLabAppTests/V223AppEnvironmentIntegrationTests.swift`
- `Tests/SpinLabAppTests/V320WorkflowSearchAcrossDrawersTests.swift`
- `Tests/SpinLabAppTests/V326RunManifestTraceTests.swift`
- `Tests/SpinLabAppTests/V327ArtifactRediscoveryTests.swift`
- `Tests/SpinLabAppTests/V327V32PersistenceClosureTests.swift`
- `Tests/SpinLabAppTests/V332WorkflowWorkspaceDispatchTests.swift`
- `Tests/SpinLabAppTests/V341ManualOverrideCaptureTests.swift`
- `Tests/SpinLabAppTests/V3cZurichLVMLoaderTests.swift`
- `Tests/SpinLabAppTests/V3fPPMSDATLoaderMigrationTests.swift`
- `Tests/SpinLabAppTests/V3gRTPPMSDATLoaderMigrationTests.swift`
- `Tests/SpinLabAppTests/V4111RTRestoreTests.swift`
- `Tests/SpinLabAppTests/V4119InteractionStatePersistenceTests.swift`
- `Tests/SpinLabAppTests/V5114SearchUseCaseCapabilityInjectionTests.swift`
- `Tests/SpinLabAppTests/V5114SharedSingletonAbsenceTests.swift`
- `Tests/SpinLabAppTests/V5114Tier1DomainPurityTests.swift`
- `Tests/SpinLabAppTests/V5115SpinLabAppStateCharacterizationTests.swift`
- `Tests/SpinLabAppTests/V5116RecomputeBannerFalsePositiveTests.swift`
- `Tests/SpinLabAppTests/V5117ArtifactStorageBoundaryTests.swift`
- `Tests/SpinLabAppTests/V5119RTLabelMigrationRegressionTests.swift`
- `Tests/SpinLabAppTests/V515WorkflowRegistryRetirementTests.swift`
- `Tests/SpinLabAppTests/V517RecomputeUITests.swift`
- `Tests/SpinLabAppTests/V535HitRectScreenMappingTests.swift`
- `Tests/SpinLabAppTests/V535PointLabelVisibilityTests.swift`
- `Tests/SpinLabAppTests/V535ScopeGateTests.swift`
- `Tests/SpinLabAppTests/V536CurveDragOrderTests.swift`
- `Tests/SpinLabAppTests/V537SaveModuleBoundaryTests.swift`
- `Tests/SpinLabAppTests/V537WorkflowShellPhase4Tests.swift`
- `Tests/SpinLabAppTests/V538CrossPaneStateOwnershipTests.swift`
- `Tests/SpinLabAppTests/V538SelectedHitsBridgeAuditTests.swift`
- `Tests/SpinLabAppTests/V538WorkflowDispatchIdentityTests.swift`
- `Tests/SpinLabAppTests/V542CopyPNGWYSIWYGTests.swift`
- `Tests/SpinLabAppTests/V544ObsidianRealVaultValidationTests.swift`
- `Tests/SpinLabAppTests/V544ObsidianVaultParserTests.swift`
- `Tests/SpinLabAppTests/V552WebLibraryPublishServiceTests.swift`
- `Tests/SpinLabAppTests/V556MagneticFieldUnitConversionTests.swift`
- `Tests/SpinLabAppTests/V556TemperatureDependenceDisplayConventionTests.swift`
- `Tests/SpinLabAppTests/V557GateBControlPrimitiveConsolidationTests.swift`
- `Tests/SpinLabAppTests/V557MagneticFieldMagnitudeDisplayUnitTests.swift`
- `Tests/SpinLabAppTests/V558PhysicalQuantityRegistryTests.swift`
- `Tests/SpinLabAppTests/V55RTPPMSDatParserTests.swift`
- `Tests/SpinLabAppTests/V562WorkflowOverrideTests.swift`
- `Tests/SpinLabAppTests/V563WorkflowStateBoundaryTests.swift`
- `Tests/SpinLabAppTests/V712PointLabelGeometryParityTests.swift`
- `Tests/SpinLabAppTests/V722SelectedHitsTrayTests.swift`
- `Tests/SpinLabAppTests/V730SecondaryInputSearchBaselineTests.swift`
- `Tests/SpinLabAppTests/V730SecondaryInputSearchRuntimeTests.swift`
- `Tests/SpinLabAppTests/V730SecondaryInputSelectedHitProviderTests.swift`
- `Tests/SpinLabAppTests/V750BMetricDelegationTests.swift`
- `Tests/SpinLabAppTests/V750SaveSemanticProtectionTests.swift`
- `Tests/SpinLabAppTests/V830PointTagsTests.swift`
- `Tests/SpinLabAppTests/WebLibraryAutoPublisherTests.swift`
- `Tests/SpinLabAppTests/WorkflowGalleryQueryTests.swift`
- `Tests/SpinLabAppTests/WorkflowGalleryUITests.swift`
- `Tests/SpinLabAppTests/WorkspaceLayoutStateContractTests.swift`

## Uniform decision threshold (owner decision, mandatory)
Judge the protection actually provided, not the module name or the test's original label. **Use the same criteria as C2 and #298's second pass, not only the safest deletions.** C4.1 screened 1,323 declarations and about 134 candidates; pass 1 removed 25, pass 2 removed another 50 net with meaningful real-path fixes, total 75. This is calibration evidence of prior over-conservatism, not a quota or expected deletion rate for C4.2.

| Actual protection | Required disposition |
| --- | --- |
| Tautology, self-comparison, obsolete contract, dead test-only logic or compile-enforced triviality | Retire if evidence is clear and no real unique protection is lost. |
| Low-value but effective check (wording, icons, accessibility ID spelling alone, noncritical styling/layout, concrete implementation spelling, easily noticed and easily fixed noncritical UI) | Retire where C2 allows it; explain intentionally relinquished protection. Do not demand replacement coverage for genuinely low-value contracts. Preserve IDs if they are actual integration contracts. |
| Repeated behavior or closely related cases | Delete proven equivalent duplicates; merge meaningful related cases with reasonable effort while preserving distinct inputs, negative/boundary branches and diagnostic value. Do not retain solely because no exact duplicate exists; do not mechanically parameterize solely to lower declaration count. |
| Test-local copy, manual simulation, weak/vacuous assertion, skipped assertion | If important and not otherwise covered, try existing real production entry points and strengthen discriminating assertions. If already covered or low value, retire. A fake test is not protection merely because the feature is important. Investigate cheap feasible fixes before deferring. If product changes or unavailable interfaces are needed, record exact gap and scope; do not silently alter product. |
| Real independent data/science/security/compatibility/transaction/recovery/core-operation or durable architectural invariant | Keep or merge with concrete equivalent protection; targeted negative/mutation evidence when important replacement coverage is uncertain and practical. No mandatory mutation per deletion; no requirement of absolute certainty or individual owner approval. |

Use AFM numeric fidelity and units, real parser/loader behavior, assets identity and lifecycle, data loss/rollback, app startup isolation, auth/writeback/publish and mobile contracts as examples of important **actual behavior**. They receive the same risk-aware threshold as equivalent C3/C4.1 tests, not a blanket exemption. Do not remove scientific or safety edge cases solely for size. Preserve explicit optional-data skips and fail-visible checks; no hidden pass. Do not break actual guard discovery/required selectors or remove restored/repaired protections. Do not require expensive UI automation for low-value checks.

## Execution and acceptance
- Use approximately 10–15 inexpensive Haiku read-only workers, grouped by related behavior and balanced by actual size (AFM/real-data/numeric, Assets lifecycle and semantics, app foundations, mobile/writeback/publish, remaining workflows/architecture). Cover every assigned current unreviewed declaration; workers supply concrete candidate evidence, possible surviving tests, value and effort. One integrator verifies candidates and implements. No blind second full audit, per-case approval, new review gates or duplicate tracker.
- **Apply the calibrated standard on the first pass.** For every candidate group, choose retire/merge/rewrite/keep/defer; review the unadopted candidate list internally before handoff. Explicitly distinguish genuine independent protection, insufficient evidence, disproportionate cost and external blockers. A generic claim that a module is protected, a test works, or a change could expose a real defect is not a sufficient reason to retain. Do not defer cheap real-path repairs or meaningful merges merely to finish sooner. Do not require a second owner request to apply C2 criteria. Do not set any deletion count or percentage target.
- Keep all changes test/docs-only plus necessary selector/reference maintenance, no-release. No new product APIs, scientific algorithm changes, schemas, architecture refactors or test infrastructure. Document actual product defects and bounded follow-up rather than fixing them without scope approval. Preserve prior settled C1–C4.1 decisions and do not revisit unrelated #284 gaps.
- Register current Deliver acceptance checks at start. Reuse trustworthy baseline evidence; focused diagnostics directly; batch fixes and stabilize before full swift test on final committed HEAD, check_required_actions.sh and relevant guards. For affected web/mobile paths run Python/browser checks required by existing Closeout Scope (no irrelevant added gate). No GUI acceptance or rebuild merely because tests/docs change; follow existing mandatory rules if triggered. Record failures at occurrence; no stale binaries, no duplicate checks/review, no default remote watch. Draft pending remote CI permitted per existing policy; no merge until verified.
- Report actual scope reconciliation with all files accounted for, screened declarations, dispositions and actual net declarations/LOC and executed test totals, grouped retained/removed evidence, intentional low-value relinquishment, real-path improvements, and remaining candidates with concrete reasons. Separate blocked #297 paths from fully screened coverage. Record actual elapsed time and initial screening tokens if available, no unsupported efficiency claims. Update shared TASK_BOARD C4.2 entry without clobbering parallel edits. Final delivery through current Deliver and one ordinary PR review, no extra approval stage. C4.2 completion means whole remaining scope reconciled, not just non-overlapping files.

## Result (PR #299)

**Scope reconciliation.** Current remaining scope was 133 files; the brief's three files `V538CrossPaneStateOwnershipTests`, `V538SelectedHitsBridgeAuditTests`, `V557GateBControlPrimitiveConsolidationTests` were retired earlier and ten newer files joined. After #298 and #297 merged, main was merged into this branch (no conflicts; #298's `SpinLabAppState`/`rulesGlobalState` serialization fix is kept untouched). The 125 non-#297 files / 1,152 declarations were screened first (per-declaration dispositions: KEEP 857, MERGE 193, REALPATH 42, RETIRE 60), then the nine #297-affected files / 97 declarations (`AHESemanticWorkflowTests`, `P2a2CorrectionTests`, `P2aSemanticsAndSelectionTests`, `RTDefaultMappingTests`, `RTSemanticWorkflowTests`, `WP1CoordinationTests`, `WP3CatalogTests`, `WP4AHEClosedLoopTests`, `WP4AHEStoreFlowTests`) on their latest merged versions: KEEP 91, MERGE 5, REALPATH 1. All 134 files are screened; none is blocked. Screening used 14 read-only workers and one writer.

**Latest #297 files.** These are real data, transaction, recovery, ownership and compatibility tests with distinct negative branches, so they are kept. Applied: the read-only-instance refusal now asserts `AppError.state` instead of any error; the overlong-LVM-row case that duplicated the wide-row refusal was dropped (the DAT overlong row stays); the `partialThenRetry` disjunction `[true, true] || problem != nil` is now exactly `[true, true]`. Four MERGE candidates (`nonUTF8LVMIsRefusal`, `resolverUnknownChannels`, `trashedSampleRefusesSave`, `failedFirstSelectionDoesNotPoison...`) stay separate: each is a distinct input or distinct production seam, merging would only reduce the declaration count.

**Net effect.** All test declarations in `Tests/`: 4,163 on current main (after #297/#298) → 4,009 (−154); about 2,600 test lines removed. Two whole suites retired: `V750BMetricDelegationTests` (only source-text greps of `persistToLibrary`; behaviour covered by the V750 save tests and `V537SaveModuleBoundaryTests` runtime cases) and `AFMRobustPlaneRealDataComparisonTests` (finite and Robust repeat-drift checks duplicated in `AFMRealDataAcceptanceTests`; the Plane repeat-drift assertion was not, so it was moved into `robustPlaneOnRealData`; the PNG/table characterization output is relinquished). Docs references updated.

**Retired as no unique protection.** Self-comparison and setter/getter round trips (V730 runtime/provider), display-label and axis-label wording (V556/V5119/V558/V556 temperature), enum/compile-enforced checks, same-unit no-op and round-trip twins (V558), identical-assertion twins across V730 runtime/baseline, vacuous nil-ingestion rerender tests (V563/V537), test-local re-implementations of production logic (V341 manual override, WorkspaceLayout drag intent, WorkflowGallery cache key and canned-error tests, SampleWorkTracker closures), source-text greps with runtime coverage elsewhere (V750 save, V537 save coordinator).

**Real-path / stronger assertions.** `V830` hidden point index now asserts the rendered image changes; `V536` manifest order test feeds shuffled input; `WP2` typed refusals use `#expect(throws:)` with the exact reason code; `SelectedHitsLayout` asserts exact widths; `V750` absent `tabKey` asserts nil.

**Intentionally relinquished (low value).** Pixel/typography-only checks, menu widths and group-title spelling in AFM layout, display-label strings, JSON key spelling, protocol/access-level spelling greps.

**Not done (remaining candidates, reasons).**
- About 90 MERGE candidates kept because each twin exercises a different workflow store or distinct input branch (e.g. the per-workflow nil-PNG/save-failure/clearPlot cases in `V537SaveModuleBoundaryTests`, `GapOnlyStacking` old-pack per workspace, `PR148` LVM/PPMS boundary inputs, `V5115` empty-state branches). Merging them is mechanical parameterization; revisit when those areas next change.
- REALPATH rewrites needing a production seam: `WorkbenchSampleWorkTracker` live-settings wiring (retired, gap), `V341` override capture through `SaveActiveChartToLibraryUseCase` (retired; override capture now covered only by V750 save tests), `V537` rerender-with-ingestion, `PhoneGrowthSubmission.v1LibraryWaits`, `V750` clean-manifest preservation through `renderThreeOmegaTab`, `V536` renderer offsets after reorder. These stay as known gaps; no product change was made.
- The three earlier-held retire candidates (`channelIdentitySurvivesDisplayLabelChange`, `overrideSourceRoundTrip`, `realVaultReport`) are retained: each still pins a distinct property (rebuild-id stability, on-disk raw value, read-only real-vault parse).

**Review round 1 (bot, HEAD `0012536f`).** F001 (P2) fixed: Plane repeat-drift assertion added to the real-data acceptance test. F003, F004, F005 restored after checking the evidence: `afmUsesWarmPalette` (the only rendered check that the palette key changes pixels), the payload coordinate-count check merged with a PNG render check, and `applyServiceAcceptsRuleProviderSubstitute` (the lifecycle audit already says to keep it because no other test uses the `ruleProvider:` injection). Deferred as intentionally relinquished low-value protection: F002 (source-text check of the Save-to-Library `.disabled` expression in view code; no UI-level test exists, product gating unchanged) and F006 (JSON key omission for unset `LibraryInteractionState` sets; decode compatibility remains covered).

**Review round 2 (bot, HEAD `e2a25e77`).** F001 confirmed fixed. Restored after checking the evidence: `planeLevelAloneFlattens` (the only always-on pipeline-level plane dispatch check), `testWorkflowGalleryStateErrorHandling` (it verifies `loadGallery` turns unreadable-index results into a visible error, so my earlier "canned input" reading was wrong), `rtResultsNotInSearchSnapshot` and `rtQueryNotInSearchSnapshot` (RT-slot isolation from the search snapshot; the Baseline twins seed differently and do not cover it), `updateSeriesLabelStoresByIdentityKey` (series-label override write path). The three AHE single-sample override source checks are back as one merged guard `overridesAreGatedBySingleSample`; a behavioural replacement needs a full multi-sample AHE run because `lastExtractedMetrics` is `private(set)`, recorded as a gap. Deferred as intentionally relinquished low-value protection: F006 (AFM menu content-fit widths, noncritical layout), F008 (`RecomputeDiffStatus.groupIndex` display grouping), F009 (RT display axis label wording).

**Review round 3 (bot, HEAD `49b7f787`).** F002/F003/F004/F007 confirmed fixed or refuted. F009 (P2): the opt-in real-library reconciliation test `testRealLibraryExpectedReconciliationOptIn` was restored, because the brief requires preserving explicit optional-data skips even when its pinned counts are a snapshot. Also restored on concrete evidence: `oldAndNewStateRenderTheSame` (only numeric check of the 0.11 gap spacing), `test_emptyHits_returnsEmptySummaries` (only empty-input boundary), `configCompatibility` (only JSON round trip of the `robustPlane` surface level). Deferred as intentionally relinquished low-value protection: F008 (`shortContent` confirmation-dialog rendering in the adaptive sheet fixture, noncritical layout; the fixture's `isConfirmation` branch is now unused), F010 (source-count check that the shell drag commits only once, after `.onEnded`; no runtime seam, gap recorded), F014 (RT display axis label wording).

**Review round 4 (bot, HEAD `aa3f424e`).** F012 (P2): `ch2ExtractsBridge2Resistance` and `ch3ExtractsBridge3Resistance` restored; they are the only numeric checks that the RT parser selects the bridge 2/3 column by header (the channel-mapping tests stay retired, covered by `mapsKnownChannels`). The remaining P3 findings repeat protections already recorded above as intentionally relinquished (Save gate source check, center-width structural check, adaptive-sheet confirmation render, recompute group index) or low-value table lookups and fixture detail (`V558` unit-family lookups, `backfillUsesAtomicWriter` create branch, the ±5% padding source grep, manual-override persistence through the test-local helper); they are deferred and not restored, to avoid reverting the cleanup one deletion at a time.

**Review round 5 (bot, HEAD `9ac25eb5`; the previous run had stopped with `scope_changed` after a PR-description edit and was re-triggered once on the unchanged HEAD).** F014 (P2): `noOverrideProducesNilOverrideInfo`, `overrideFieldsCorrect` and `latestIndexUsesOverrideValue` restored, because they drive the real persist/load use cases and are the only check that override provenance and the override-valued `latestIndex` survive storage (`overrideSourceIsManual` stays retired as a duplicate of `overrideFieldsCorrect`). Restored on concrete evidence: `openDeepLinkWorkbenchNavigates` (only check of the `workbench` route), `tabStateRoundTripsSeriesOrder` (Codable round trip of `seriesOrder`), `clearSlotDoesNotTouchSelectionRuntime`. The doc references to the retired AFM comparison suite in `test-run-cost-2026-12-04/README.md` and `WORKBENCH_ROADMAP.md` are dated records and are left as written. Other P3 findings repeat protections already recorded as intentionally relinquished (Save gate source check, drag-commit source count, recompute group index, display labels, 3ω visible tab strip, single-hit `lastActivityAt`, backfill create branch) and stay deferred.
