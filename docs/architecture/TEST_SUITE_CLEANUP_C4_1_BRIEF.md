# C4.1 — Library, Registry, Inbox, Import and data-management test cleanup

## Decision and scope
Owner decision after C3.5/C3.6 (#296): extend the previously completed targeted audit to the rest of the current Swift test suite, in **two large delivery batches**, C4.1 and C4.2, using inexpensive parallel screening. Do not split into many small PRs. Follow current [Testing Strategy](TESTING_STRATEGY.md), the [sample audit](TEST_VALUE_SAMPLE_AUDIT.md), the [C2 owner-confirmed deletion rules](TEST_SUITE_CLEANUP_C2_BRIEF.md) and the existing Deliver workflow. No new governance or deletion quota.

Baseline includes merged #296 (7f548531). Original historical inventory: 4,542 declarations at #278, of which 1,990 were assigned to C3. The complement has 267 files / 2,552 historical declarations, not a count of current unreviewed tests. This brief assigns 141 original files / 1329 historical declarations to C4.1; the other 126 original files / 1223 declarations are reserved for C4.2.

**Before editing**, reconcile the inventory with current main using existing enumeration tooling (e.g. [enumerate.py](test-value-audit/enumerate.py)) and test discovery if needed, not by compiling only for counts. Account for removals, moves, renames and additions; use current path and test identity. Include current new/moved tests in the C4.1 subject area that have not already been systematically reviewed, assigning remaining current unreviewed tests to C4.2. Avoid repeat audits: C3 was a file-level batch assignment, C1/C2 and B-series reviewed specific cases in some other files, so do not exclude an entire mixed file merely because it was touched by C2. Skip already-reviewed unchanged cases; reassess materially changed cases only where necessary. Account for the restored Registry cases in B3 and any exact prior decisions. Treat original inventory counts as planning references, not targets. Report a compact scope reconciliation and C4.2 residual by file/count; keep the existing shared TASK_BOARD as the progress source, no second tracker. Respect active #297 (AHE shared measurement semantics) and #263; coordinate actual overlap rather than overwriting product work.

### Original C4.1 assignment (141 files)
- `Tests/SpinLabAppTests/BatchGrowthAuthorityTests.swift`
- `Tests/SpinLabAppTests/GrowthCommitBoundaryTests.swift`
- `Tests/SpinLabAppTests/GrowthDetailRefreshTests.swift`
- `Tests/SpinLabAppTests/GrowthFirstCreationTests.swift`
- `Tests/SpinLabAppTests/GrowthFormDefinitionTests.swift`
- `Tests/SpinLabAppTests/GrowthLayerPresenterTests.swift`
- `Tests/SpinLabAppTests/GrowthNormalizerTests.swift`
- `Tests/SpinLabAppTests/GrowthProjectionTests.swift`
- `Tests/SpinLabAppTests/GrowthRulesAuthorityTests.swift`
- `Tests/SpinLabAppTests/GrowthSearchFactsTests.swift`
- `Tests/SpinLabAppTests/InboxImportFiltersLiveSaveTests.swift`
- `Tests/SpinLabAppTests/LibraryHoverPreviewAndDividerCursorTests.swift`
- `Tests/SpinLabAppTests/LibraryMetadataColumnLayoutPolicyTests.swift`
- `Tests/SpinLabAppTests/LibraryMutationSafetyTests.swift`
- `Tests/SpinLabAppTests/LibraryResultServiceTests.swift`
- `Tests/SpinLabAppTests/LibraryTrashAndTieredDeletionTests.swift`
- `Tests/SpinLabAppTests/LibraryWriteLeaseTests.swift`
- `Tests/SpinLabAppTests/LibraryWriteTransactionRollbackTests.swift`
- `Tests/SpinLabAppTests/NativeSampleBatchResilienceTests.swift`
- `Tests/SpinLabAppTests/NativeSampleCreationTests.swift`
- `Tests/SpinLabAppTests/NativeSampleSubstrateChoicesTests.swift`
- `Tests/SpinLabAppTests/NativeSampleUITests.swift`
- `Tests/SpinLabAppTests/NewBatchIdTests.swift`
- `Tests/SpinLabAppTests/NewSampleFieldsTests.swift`
- `Tests/SpinLabAppTests/P0ReadOnlyStartupTests.swift`
- `Tests/SpinLabAppTests/PR169RegistryGrowthCorrectnessRepairPass2Tests.swift`
- `Tests/SpinLabAppTests/PR169RegistryGrowthCorrectnessRepairPass5Tests.swift`
- `Tests/SpinLabAppTests/PR169RegistryGrowthCorrectnessRepairPass6Tests.swift`
- `Tests/SpinLabAppTests/PR169RegistryGrowthCorrectnessRepairPass7Tests.swift`
- `Tests/SpinLabAppTests/PR169RegistryGrowthCorrectnessRepairTests.swift`
- `Tests/SpinLabAppTests/PR191SaveAndSwitchOutcomeTests.swift`
- `Tests/SpinLabAppTests/PR1LibraryNavigationTransactionTests.swift`
- `Tests/SpinLabAppTests/PR1LibraryWorkspaceLifecycleTests.swift`
- `Tests/SpinLabAppTests/PR2LibraryManagementSearchTests.swift`
- `Tests/SpinLabAppTests/PR3SampleWorkspaceSelectorTests.swift`
- `Tests/SpinLabAppTests/Phase2bLibrarySidecarGatewayTests.swift`
- `Tests/SpinLabAppTests/RegistryPrefillTests.swift`
- `Tests/SpinLabAppTests/RuleBookSSOTRepairTests.swift`
- `Tests/SpinLabAppTests/RuleLoaderCacheGenerationTests.swift`
- `Tests/SpinLabAppTests/SaveLibrarySampleEditsRecheckTests.swift`
- `Tests/SpinLabAppTests/SearchExcludeFolderPathTokensTests.swift`
- `Tests/SpinLabAppTests/StorageV2LayoutRoutingTests.swift`
- `Tests/SpinLabAppTests/TestRecordPhase1SidecarFieldsTests.swift`
- `Tests/SpinLabAppTests/UnifiedSampleCreationTests.swift`
- `Tests/SpinLabAppTests/V210ImportAndParseTests.swift`
- `Tests/SpinLabAppTests/V211RoutePlannerTests.swift`
- `Tests/SpinLabAppTests/V212RoutingDraftTests.swift`
- `Tests/SpinLabAppTests/V213InboxClosedLoopTests.swift`
- `Tests/SpinLabAppTests/V220LibraryDiffEngineTests.swift`
- `Tests/SpinLabAppTests/V221DrawerMatchEngineTests.swift`
- `Tests/SpinLabAppTests/V221RoutePresentationTests.swift`
- `Tests/SpinLabAppTests/V221RoutingExplanationTests.swift`
- `Tests/SpinLabAppTests/V226LibrarySelectionSyncTests.swift`
- `Tests/SpinLabAppTests/V230ApplyTests.swift`
- `Tests/SpinLabAppTests/V250SidecarTests.swift`
- `Tests/SpinLabAppTests/V260MeasurementsDisplayTests.swift`
- `Tests/SpinLabAppTests/V270AuditLoggerTests.swift`
- `Tests/SpinLabAppTests/V271DuplicateGuardTests.swift`
- `Tests/SpinLabAppTests/V272PendingCleanupSafetyTests.swift`
- `Tests/SpinLabAppTests/V322AtomicWritePathSmokeTests.swift`
- `Tests/SpinLabAppTests/V340MeasurementDataWritePathTests.swift`
- `Tests/SpinLabAppTests/V343MeasurementDataReadModelTests.swift`
- `Tests/SpinLabAppTests/V350ConcurrentWriteConsistencyTests.swift`
- `Tests/SpinLabAppTests/V415MeasurementSetTests.swift`
- `Tests/SpinLabAppTests/V416DeleteAppliedMeasurementTests.swift`
- `Tests/SpinLabAppTests/V425NumericSearchTests.swift`
- `Tests/SpinLabAppTests/V5111PersistenceFailSoftTests.swift`
- `Tests/SpinLabAppTests/V5112InboxArchiveRollbackFailSoftTests.swift`
- `Tests/SpinLabAppTests/V5112InboxViewModelProjectionTests.swift`
- `Tests/SpinLabAppTests/V5112MeasuringConditionRuleProjectionTests.swift`
- `Tests/SpinLabAppTests/V5112RulesManagementStoreBatchPrefixesTests.swift`
- `Tests/SpinLabAppTests/V5112RulesPersistenceFailSoftTests.swift`
- `Tests/SpinLabAppTests/V5114ArchitectureImportDirectionTests.swift`
- `Tests/SpinLabAppTests/V5114LibraryFeatureStoreSideEffectInjectionTests.swift`
- `Tests/SpinLabAppTests/V5114ManagedStorageSplitIsolationTests.swift`
- `Tests/SpinLabAppTests/V5114RulesLiveReloadOrderTests.swift`
- `Tests/SpinLabAppTests/V5114SidecarContractRoundTripTests.swift`
- `Tests/SpinLabAppTests/V5114SidecarFailSoftLoggingTests.swift`
- `Tests/SpinLabAppTests/V5114SidecarServiceSplitTests.swift`
- `Tests/SpinLabAppTests/V5115LibraryFeatureStoreCharacterizationTests.swift`
- `Tests/SpinLabAppTests/V5115LibraryStoreCharacterizationTests.swift`
- `Tests/SpinLabAppTests/V5115RulesBootstrapperCharacterizationTests.swift`
- `Tests/SpinLabAppTests/V513LibraryFeatureStoreFacadeTests.swift`
- `Tests/SpinLabAppTests/V514InboxFeatureStoreTests.swift`
- `Tests/SpinLabAppTests/V514RegistryFeatureStoreTests.swift`
- `Tests/SpinLabAppTests/V515ConditionKindSwitchTests.swift`
- `Tests/SpinLabAppTests/V515FileRoutingSemanticRulesV4Tests.swift`
- `Tests/SpinLabAppTests/V515OriginTreatmentSemanticTests.swift`
- `Tests/SpinLabAppTests/V515RulesBookStateTests.swift`
- `Tests/SpinLabAppTests/V515RulesBootstrapperMigrationTests.swift`
- `Tests/SpinLabAppTests/V515RulesEngineRegressionTests.swift`
- `Tests/SpinLabAppTests/V515RulesPanelCrossSectionTests.swift`
- `Tests/SpinLabAppTests/V515RulesPanelSaveValidationTests.swift`
- `Tests/SpinLabAppTests/V515RulesPanelStoreTests.swift`
- `Tests/SpinLabAppTests/V515RulesSaveImmediateEffectTests.swift`
- `Tests/SpinLabAppTests/V515RulesSaveSingleReloadPropagationTests.swift`
- `Tests/SpinLabAppTests/V515SampleIdentificationBatchPrefixesTests.swift`
- `Tests/SpinLabAppTests/V515SharedSubstrateTests.swift`
- `Tests/SpinLabAppTests/V515SubstrateTagGeneratorTests.swift`
- `Tests/SpinLabAppTests/V515SubstrateV4MigrationTests.swift`
- `Tests/SpinLabAppTests/V518ConditionUnifiedRulesMigrationTests.swift`
- `Tests/SpinLabAppTests/V518ConditionUnifiedRulesRoundTripTests.swift`
- `Tests/SpinLabAppTests/V518MatchNormalizationOpAwareTests.swift`
- `Tests/SpinLabAppTests/V519ConditionStandardizationMigrationTests.swift`
- `Tests/SpinLabAppTests/V519ConditionStandardizationRecomputeTests.swift`
- `Tests/SpinLabAppTests/V519ConditionStandardizationRuntimeTests.swift`
- `Tests/SpinLabAppTests/V519ConditionTransformExpressionEvaluatorTests.swift`
- `Tests/SpinLabAppTests/V519MeasuringConditionStandardizationUITests.swift`
- `Tests/SpinLabAppTests/V535SampleKeyLookupTests.swift`
- `Tests/SpinLabAppTests/V536SampleMetadataSubstrateTests.swift`
- `Tests/SpinLabAppTests/V538InboxDetailInspectorTests.swift`
- `Tests/SpinLabAppTests/V541LibraryRegistryBootstrapperTests.swift`
- `Tests/SpinLabAppTests/V541LibraryRegistryFallbackRemovalTests.swift`
- `Tests/SpinLabAppTests/V541LibraryRegistryRulesPanelTests.swift`
- `Tests/SpinLabAppTests/V542TypedSidecarReadResultTests.swift`
- `Tests/SpinLabAppTests/V543LibraryFieldOwnershipBoundaryTests.swift`
- `Tests/SpinLabAppTests/V543SampleSemanticDescriptorValidationTests.swift`
- `Tests/SpinLabAppTests/V544RegistryGrowthSemanticNormalizationTests.swift`
- `Tests/SpinLabAppTests/V544SampleDossierJoinTests.swift`
- `Tests/SpinLabAppTests/V545RegistryGrowthContentAwareRoutingTests.swift`
- `Tests/SpinLabAppTests/V545RegistryGrowthImportPlannerTests.swift`
- `Tests/SpinLabAppTests/V545RegistryGrowthMutationServiceTests.swift`
- `Tests/SpinLabAppTests/V545RegistryGrowthRealPreviewTests.swift`
- `Tests/SpinLabAppTests/V545RegistrySheetProfileTests.swift`
- `Tests/SpinLabAppTests/V552LibraryRootAccessTests.swift`
- `Tests/SpinLabAppTests/V552LibrarySettingsBookmarkTests.swift`
- `Tests/SpinLabAppTests/V552RegistryGrowthImportTypographyComplianceTests.swift`
- `Tests/SpinLabAppTests/V558SidecarPhysicalQuantityTests.swift`
- `Tests/SpinLabAppTests/V570LibraryBrowserDrawerSelectionSplitTests.swift`
- `Tests/SpinLabAppTests/V570LibraryDetailMutationAndDirtyGuardTests.swift`
- `Tests/SpinLabAppTests/V570LibrarySelectionSnapshotMigrationTests.swift`
- `Tests/SpinLabAppTests/V571RegistryGrowthImportCompactExistingTests.swift`
- `Tests/SpinLabAppTests/V572RegistryGrowthExistingDiffTests.swift`
- `Tests/SpinLabAppTests/V572RegistryGrowthExistingEditStateTests.swift`
- `Tests/SpinLabAppTests/V572RegistryGrowthExistingMutationTests.swift`
- `Tests/SpinLabAppTests/V573RegistryGrowthCompatibleCompletionTests.swift`
- `Tests/SpinLabAppTests/V574RegistryGrowthEnrichReviewPresentationTests.swift`
- `Tests/SpinLabAppTests/V5RegistryGrowthImportOrchestrationTests.swift`
- `Tests/SpinLabAppTests/V5RegistryGrowthImportPresentationTests.swift`
- `Tests/SpinLabAppTests/V72InboxWorkflowPreservationTests.swift`
- `Tests/SpinLabAppTests/V761FileSampleKeySemanticTests.swift`

## Execution
- Use roughly 10–15 low-cost Haiku read-only workers, grouped by behavior and balanced by size (Library browse/write/delete, Registry growth and normalization, Inbox/import/routing, rules and sidecars, sample and measurement data). Screen every remaining assigned declaration, not just a random sample. Workers return concrete candidates, reasons, surviving coverage and uncertainty; track group coverage. One integrator verifies candidates and applies edits. No second blind reading, per-item owner approval, or mandatory mutation for every deletion. Normal batch review only.
- Do not silently tighten the C2 standard to only the highest-confidence duplicates. Consider demonstrably redundant, obsolete, compile-enforced, tautological and accepted low-value cases; evaluate useful merges and inexpensive strengthening of meaningful weak/false-pass tests. Do not retain clear low-cost beneficial candidates simply to finish sooner; conversely avoid expensive mechanical rewrites or parameterization merely to reduce declarations. At end, reconcile all screened candidates, grouping unsolved cases by evidence, benefit, cost or scope.
- Protect data integrity and safety: import/routing decisions, sample identity and normalization, rule loading and migration, sidecar semantics and units, file/index consistency, transactions, concurrent writes and leases, rollback/recovery, deletion authorization, user edits and dirty guards, supported legacy compatibility and meaningful failure reporting. Distinct negative/boundary cases and actual production paths are not redundant just because setup is similar. C2 permits removal of genuinely incidental visible UI and implementation details, not core operation wiring, durable architecture or scientific/data contracts. In uncertain material cases retain protection or record the issue. Use discriminating targeted negative evidence when necessary to establish important replacement coverage.
- Keep B5 Rule Drift Guard's fail-closed behavior and effective selectors, restored B3 tests, previously repaired B2 failure visibility and real #288 regression tests. No unapproved product changes, schema changes, new test-only APIs, new governance or test infrastructure. If real product defect or ambiguity is found, capture reproducible evidence and propose a bounded follow-up; do not silently modify product behavior. Do not reopen #284 or unrelated C3 follow-ups just to grow this task.
- Preserve isolated fixtures and explicit opt-in skips. No use of real user data without authorization. Check references/selectors/guard paths when retiring suites or files; minimal required maintenance only. Keep C4.2 (AFM/Assets/app foundations/mobile/publish/other remaining tests) outside implementation scope for this PR.

## Verification and closeout
Register required Deliver acceptance checks up front using current four-stage verification policy. Reuse trustworthy baseline evidence; diagnose directly, batch edits, stabilize before exact-HEAD acceptance. For this multi-module cleanup run full swift test on final committed HEAD (normally once), check_required_actions.sh and relevant existing guard/script checks. Preserve applicable Closeout Scope, including Python/browser checks where affected; do not waive required checks or add unrelated mandatory checks. Record failures/intermittent failures and explicit skips per current policy, fix/revalidate as required. No GUI acceptance merely because tests are edited. Draft handoff may report pending remote CI where permitted, never claim it is mergeable prematurely.

Report actual current declarations screened (with prior-audit exclusions), all assigned files accounted for, actual retire/merge/rewrite/keep/defer decisions, net declarations and Swift LOC (not just changed-file counts), executed cases where comparable, compact concrete surviving coverage, intentional relinquishments, material findings and unhandled candidates with reasons. Report actual elapsed time / first-pass token usage if available; no unmeasured speedup claim. Update existing shared TASK_BOARD and state remaining C4.2 scope so the next PR does not repeat the work. Keep local unrelated board edits intact; if inaccessible, specify precise handoff update. No artificial deletion target. Test/docs-only plus necessary selector/reference maintenance, no-release. Draft until implementation and acceptance evidence complete.

## Result (implemented; Draft PR #298)

**Scope reconciliation.** Current main (7f548531) has 436 test files / 4,230 declarations. All 141 assigned files still exist and hold **1,323** declarations (planning reference 1,329). All 1,323 were screened by 10 read-only Haiku workers (registry ×3, inbox/import/routing, library ×3, rules ×2, sidecar+measurement), about 134 candidate entries; one integrator verified and applied. No assigned file was excluded for earlier C1/C2/B-series touches. #297 and #263 touch no test files.

**Two passes, one standard.** Pass 1 applied the high-evidence candidates. After the owner comment on #298 (same bar for every batch, no extra caution for data-area modules), pass 2 re-checked every unadopted candidate against the same C2 scale without re-screening, and applied those with real equivalent coverage or a cheap real-path fix.

**After:** assigned files 1,323 → **1,248** declarations (−75); test source net −1,302 lines (55 files). Targeted suites pass after each batch; full `swift test` on final HEAD is in the PR evidence.

**Retired or merged (declarations removed):** tautologies and self-comparisons (`presentationDoesNotChangeAction`, `genericIdenticalIsEqual`, `hashableEquality`, `aliasBookAbsentPlainKey`, `removeFromSetCallbackFired`); tests of test-local copies of production logic (4 V515ConditionKindSwitch, 5 V519 UI Logic, 2 `anyExpansion*Equivalence`, `validationWorkingDirectoryIsCleanedUp`, `migrationFailureLeaves…`); same-path duplicates of a surviving test (V343/V340/V415/V425/V350/V322 pairs, V513/V5115 FeatureStore ×5, V761 ×3, V5112 `filteredImports_allFilter`, V514 inbox `replacePendingImports`, PR169 breakdown ×3 merged into `breakdownAllThree` which now also covers fill-reserved, V571 ×2, V572 `zeroReadySelectionsStillApplies`, V5RGImport toggle/sourceFieldHeaders/five wording tests → one, V515 RulesPanel ×3, V515 substrate v3 ×3 → one, V519 ×4, V545 10b, V544 Pulse B, V515 tag AMR/PHE/RXX/RXY → one parameterised, PR1/PR2/PR3 navigation duplicates ×4, NativeSample createMultipleSamplesAndSwitch); low-value UI under C2 (264pt inspector-width layout test, `routeStatusDisplayTitle` wording, accessibility-identifier spellings, `V514 initialState`). Protection given up: exact display strings, identifier spellings and 264pt layout fit (easy to notice, easy to fix); nothing in data, rules, migration or transactions.
**Rewritten to real production paths (no longer test-local copies):** V518 migration tests (7) now call `RulesBootstrapper.migrateMeasuringConditionV5ToV6IfNeeded`, shim removed, all pass unchanged (the copy was identical); `V5114RulesLiveReloadOrderTests.saveCompletionOrder` now drives `RulesManagementStore.saveCurrent()` with an injected loader and checks reload → bump → `onRulesSaved` order; V519 UI unit options call `MeasuringConditionRuleProjection.standardUnitOptions`.
**Strengthened (false/weak passes):** off-grid precision input; save-order `#require`; `substrateConfigNilWhenAbsent` asserts no fallback materials; NativeSample tests pass real `substrateDescription`; typed `RegistryGrowthMutationError` (7), `AppError` (2), `SyncError.registryFieldsRejected` (6); typography scan fails on unreadable source; V761 `== 2`; V250 no-op removed; equals-only material rule now asserts no descriptor resolves (old `!=` also passed on nil); `normalizeLibrarySelection` checks prefix/batch/sample consistency; `deleteExistingDrawer` replaces the old error; recompute-banner fingerprint stored; legacy layout test `#require`s a real legacy move; `saveEmptyRemovesFile` checks the file; managed-storage isolation test now puts a file in one directory; SubstrateTag covers spaces and dashes; SSOT `devBundleLoading` requires `Bundle` and live removal; `resultsPreserved` asserts the native-conflict refusal instead of swallowing it; `bumpRuleSetVersion` test renamed to what it checks.
**Kept on purpose:** all transaction, rollback, lease, deletion-authorization, dirty-guard, sidecar-unit, rule-migration and import/routing negative cases; `currentSelectionSampleId` split-triple tests; V545 26/27/28 per-field Registry round-trips (different column mappers); dirty-guard navigation tests `deferredWorkbenchJump` and `workbenchAreaTarget`; `succeedsWithNoCharts` (distinct no-`_spinlab` precondition); NativeSample/LibraryMutationSafety registry-rejection tests other than the superset-covered rekey case.

**Unhandled candidates by reason (no new product change proposed):**
- Independent protection / not equivalent: V545 26–28, V572 diff cases, V515 `ruleLoaderNotConfiguredMetadata`, V5115 displayName vs conditionId, LibraryMutationSafety/NativeSample missing-row, corrupt-index and native-protection overlaps (each asserts different snapshot or branch; merge would need a rewrite of snapshot setup).
- Evidence insufficient: V552 stale-bookmark test (accepts both outcomes, platform-dependent), V5114 sidecar fail-soft `{}` fixture, V212→V213 merge (different rule configuration), V221 drawer-match whitespace case, V210 spaced-unit parse pair.
- Benefit/cost: V515 `ruleLoader`-style small merges, V425 field order literal vs Library constant (needs a shared source), V538 source-text scans of Inbox detail (need view tests).
- Out of scope: any product change; no real product defect was found.

**C4.2 residual (do not repeat C4.1):** originally 126 files / 1,223 declarations (AFM, Assets, app foundations, mobile, publish, other). Currently 133 files / 1,241 declarations lie outside both the C3 list (`test-value-audit/c3-files.tsv`) and the 141 files above, including post-#278 additions; regenerate the exact list with `enumerate.py` minus those two sets.

Time/token: each worker 38–95 s and 79–185k tokens (about 1.3M total, first pass); no speed-up claim.
