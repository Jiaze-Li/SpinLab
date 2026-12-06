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
