# Architecture Index

> **Status**: 5.1.6 current architecture dispatch entry.
> **Source**: distilled from [`REGION_MAP.md`](REGION_MAP.md). Use REGION_MAP for scan evidence, line counts, TODOs, shell candidates, and shared-point proof table.
> **Code coverage**: 55/55 source files mapped. Last verified: 2026-07-01 by `scripts/verify_architecture_code_coverage.sh`.
> **Scope**: this metric and checker currently cover `Sources/SpinLabApp/Features/Workbench/**/*.swift` against `workbench/SHELL_BLOCKS.md`, **not** repository-wide Swift. Re-run the checker to establish current counts.

## How To Use

### Adding new Swift code

Follow the current steps in [AGENTS.md](../../AGENTS.md) under **Adding Swift code**. Locate the owner area here before editing. For Workbench Feature Swift, keep `workbench/SHELL_BLOCKS.md`'s `## Code Map` updated and run `./scripts/verify_architecture_code_coverage.sh`; its current coverage is limited to that subtree. Install the local hook with `./scripts/install_git_hooks.sh` when applicable.

The checker `--write-index` mode updates the Workbench coverage line above. Do not present this as a full-repository Code Map guarantee.

### Reading the index

For a change request, pick the region first, then read:

1. **First-read files**: start here to understand ownership and current behavior.
2. **Consumers / collaborators**: inspect when the change crosses boundaries.
3. **Shared risks**: check before editing fields, paths, stores, or runtime config.
4. **Tests**: run or extend these when behavior changes.

Do not infer ownership from physical directory alone. Some `App/`, `Import/`, and `UseCases/` files belong to a feature region by consumer.

## Region Summary

| Region | Owns | First-read files |
|---|---|---|
| Inbox | Import, parse, route, match, pending review, apply-to-library | [`architecture/inbox/INDEX.md`](inbox/INDEX.md) |
| Library | Archived measurement browsing/editing, library persistence, registry sync, sidecar viewing | [`architecture/library/INDEX.md`](library/INDEX.md) |
| Workbench | Measurement search, workflow analysis, shell blocks, plot shell, chart/metric persistence | [`architecture/workbench/INDEX.md`](workbench/INDEX.md) |
| Publish | Web library publishing: manual/automatic trigger, the one orchestration entry, web repository setting (`LibrarySettings.webLibraryRepoPath`), bundled runtime assets (`Contents/Resources/Publish/`), task status, script output, script launcher (Library data stays with Library) | `Features/Publish/PublishFeatureStore.swift`; `Features/Publish/WebLibraryAutoPublisher.swift`; `Features/Publish/WebLibraryPublishService.swift`; `Features/Publish/PublishPrimaryView.swift`; `scripts/publish_web_library.sh`; `docs/web_library.md` |
| Rules | Runtime rule config, rule loading/migration, RulesPanel UI | `Features/RulesPanel/RulesManagementStore.swift`; `Features/RulesPanel/RulesPanelView.swift`; `Import/Rules/RuleLoader.swift`; `Import/Rules/FilenameRuleSet.swift`; `Import/Rules/RulesBootstrapper.swift` |
| Cross-cutting | App shell, global DI/navigation/logging, Domain contracts, Registry bridge, shared UI/storage | `App/SpinLabAppState.swift`; `App/AppEnvironment.swift`; `Domain/Models.swift`; `Registry/SampleRegistry.swift`; `UI/AppColumnShell.swift` |

## Inbox

Dispatch entry: [`architecture/inbox/INDEX.md`](inbox/INDEX.md)

Key risks: `SP-010` (Inbox apply writes Library files/sidecars), `SP-012` (drawer matching uses Library sample shape), `SP-006` (sidecar as shared file contract).

## Library

Dispatch entry: [`architecture/library/INDEX.md`](library/INDEX.md)

Key risks: `SP-006` (sidecar shared by Library/Inbox/Workbench), `SP-007` (Workbench writes Library `_spinlab`), `SP-008` (`LibraryPathResolver` shared).

## Workbench

Dispatch entry: [`architecture/workbench/INDEX.md`](workbench/INDEX.md)

Key risks: `SP-002` (condition projection from Rules), `SP-009` (search reads Library sidecars), `SP-007` (Workbench writes Library `_spinlab`); shell candidates `G-006`, `G-007`, `G-008`, `G-015`.

## Rules

**First-Read**

| Task area | Start here | Then inspect |
|---|---|---|
| Rule runtime loading/cache | `Import/Rules/RuleLoader.swift` | `Import/Rules/SpinLabRuleProvider.swift`; `Import/Rules/RulesConfigPaths.swift`; `Storage/RulesSyncEngine.swift` |
| Rule schema / matching semantics | `Import/Rules/FilenameRuleSet.swift` | `Import/Rules/RuleCanonicalizer.swift`; `Import/Rules/FileRoutingSemanticRules.swift`; `Import/Rules/ConditionFieldCatalog.swift` |
| Runtime migration | `Import/Rules/RulesBootstrapper.swift` | `Import/Rules/WorkflowRegistryRetirementService.swift` |
| RulesPanel state/save | `Features/RulesPanel/RulesManagementStore.swift` | `Features/RulesPanel/SectionPersistenceStrategy.swift`; `Features/RulesPanel/RulesSectionShell.swift` |
| RulesPanel UI sections | `Features/RulesPanel/RulesPanelView.swift` | `Features/RulesPanel/Sections/WorkflowSection.swift`; `Features/RulesPanel/Sections/MeasuringConditionSection.swift`; `Features/RulesPanel/Sections/SampleIdentificationSection.swift` |

**Boundary Rules**

| Shared point | Classification | Risk |
|---|---|---|
| `ConditionDefinition.tokenMap` carried two semantics | `suspect_coupling` (`SP-001`) | Field removed in 5.1.8; kept for history only. `ConditionDefinition.matches` / `ConditionStandardization` now carry the split semantics. See `docs/TASK_BOARD.md` for lifecycle status. |
| RulesPanel save reloads runtime rules consumed by multiple regions | `coordination_surface` (`SP-003`) | Save/reload changes can affect Inbox route, Registry lookup, Workbench condition options. |
| `workflow.json` owned by Rules but consumed by Workbench | `coordination_surface` (`SP-004`) | Keep config ownership in Rules; Workbench is read/display consumer. |

**Tests**

Start with `V515RulesPanelStoreTests.swift`, `V515RulesPanelSaveValidationTests.swift`, `V515RulesPanelCrossSectionTests.swift`, `V515RulesSaveImmediateEffectTests.swift`, `V515RulesEngineRegressionTests.swift`, `V515RulesBootstrapperMigrationTests.swift`.

## Cross-Cutting

**First-Read**

| Task area | Start here | Then inspect |
|---|---|---|
| App shell / global coordination | `App/SpinLabAppState.swift` | Feature stores under `App/State/`; `App/SpinLabDataActor.swift`; `App/AppEnvironment.swift` |
| Navigation/root UI | `App/RootSplitView.swift` | `App/State/AppRouter.swift`; `App/SidebarTreeView.swift`; `App/SpinLabSidebarMenuProvider.swift` |
| Shared Domain models | `Domain/Models.swift` | `Domain/WorkflowSearchModels.swift`; `Domain/AnalysisPack.swift`; `Domain/RecomputePreviewItem.swift` |
| Registry bridge | `Registry/SampleRegistry.swift` | `Registry/RegistryLookupRuleBook.swift`; `Import/RegistrySubstrateRuleBook.swift`; `App/RegistryCoordinator.swift` |
| Shared storage/UI infrastructure | `Storage/AtomicFileWriter.swift`; `UI/AppColumnShell.swift` | `Storage/RepositoryPointer.swift`; `UI/MetadataViews.swift`; `UI/HoverPopoverModifier.swift` |
| Workflow identity/config | `Workflow/WorkflowID.swift` | `Workflow/WorkflowDefinition.swift`; `Workflow/WorkflowDefinitionStore.swift`; `Workflow/WorkflowRegistry.swift` |

**Boundary Rules**

| Shared point | Classification | Risk |
|---|---|---|
| Registry serves Inbox + Library and reads Rules aliases | `coordination_surface` (`SP-005`) | Treat Registry as cross-cutting bridge, not a single-region feature. |
| Import sample helpers used outside Import | `migration_candidate` (`SP-013`, `SP-014`) | Shared semantic placement candidate; revisit when touching sample semantics. Audited 2026-08-19. See `docs/TASK_BOARD.md` for lifecycle status. |
| Workflow identity aliases | `legitimate_cross_cutting` (`SP-015`) | Keep as shared Workflow config contract. |

## Architecture Debt References

Structural debt lifecycle (Open/Deferred/priority/planned migration/Resolved) is tracked exclusively in `docs/TASK_BOARD.md`. This section records architectural facts, current invariants, and future reconsideration triggers only — not lifecycle state.

- **Dynamic workspace store ownership** — see [`workbench/TECH_DEBT_DYNAMIC_WORKSPACE_STORE_OWNERSHIP.md`](workbench/TECH_DEBT_DYNAMIC_WORKSPACE_STORE_OWNERSHIP.md). Current invariant: the fixed six-store model matches the product schema (one workspace store per implemented workflow); `WorkspaceWorkflowIDResolver` is bootstrap-only. Reconsideration trigger: the product supports multiple Rule Book entries per workspace implementation, or workflowID-keyed workspace instances become a real requirement.
- **`ConditionDefinition.tokenMap` split** (`SP-001`) — field removed and semantics split in 5.1.8; `ConditionDefinition.matches` / `ConditionStandardization` now carry the split semantics. See [5.1.8 s1 design](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/handoff/archive/2026-04-30-5.1.8-s1-design.md).
- **Rules save/reload propagation boundary** (`SP-002`/`SP-003`) — `RulesManagementStore.persist` reloads the canonical `RuleLoader` cache once (`ruleLoader.reloadCached()`) before invoking `onRulesSaved()`; `SpinLabAppState.refreshAfterRulesBookChange` reuses that already-fresh cache via `loadCached()` instead of forcing a second reload, then drives routing (`refreshRoutingRuleMetadata(forceReload: false)`), Inbox pending-hint recompute, and Workbench workflow-definition refresh from it. Regression coverage: `Tests/SpinLabAppTests/V515RulesSaveSingleReloadPropagationTests.swift`. `SP-002`/`SP-003` remain in `REGION_MAP.md` as current coordination-boundary evidence.
- **Sample semantic helper placement** (`SP-013`/`SP-014`) — `SampleSemanticDescriptor`'s `fromSampleKey`/`canonicalKey` surface is domain-like and may relocate opportunistically; its rule-backed constructors and `SampleKeyNormalizer` genuinely depend on `FileRoutingRuleBook` and remain legitimately Import-owned. See `SP-013`/`SP-014` in `REGION_MAP.md` (`migration_candidate`). Reconsideration trigger: sample semantics/normalization architecture materially changes, or a new consumer needs rule-validated sample semantics without depending on `FileRoutingRuleBook`.
- **Workbench→Library artifact storage boundary** (`SP-007`/`SP-009`) — Library owns artifact/index on-disk layout (`LibraryArtifactLayout`) and index codec + missing-vs-corrupt read policy (`LibraryChartIndexStore`, `LibraryMeasurementDataStore`); Workbench UseCases (`PersistChartArtifactUseCase`, `SaveRSMChartToLibraryUseCase`, `PersistMeasurementDataUseCase`, the `Load*UseCase` family, `BackfillMeasurementPlotIndexUseCase`) keep chart identity, overwrite/stale-file semantics, and domain orchestration. `LibraryDiskCleanupService` and `ChartAssetAuditService` use the same strict/audit read paths; `ChartAssetAuditService.audit` treats a corrupt or unresolvable index as non-orphan-eligible rather than empty, and `BackfillMeasurementPlotIndexUseCase`'s index write is atomic via `AtomicFileWriter`.
- **Inbox→Library apply write invariants** (`SP-010`/`SP-011`) — `LibraryWriteTransaction` is the sole, exclusive canonical write path for Inbox apply (measurement + sidecar staged together, moved together on commit); no production caller bypasses it. `LibraryWriteTransaction.rollback()` does not silently swallow cleanup failures — it returns a `RollbackFailure` describing any surviving destination/temp artifact, continues attempting the rest of the cleanup instead of stopping at the first failure, and `commit()` wraps an incomplete rollback in `CommitFailure` so the original error and the rollback outcome are both visible. `InboxArchiveApplyService` logs and audits (`import_audit.log`) rollback-incomplete distinctly from a clean failure. Apply fails closed (no overwrite, no delete) when a destination measurement file and its sidecar disagree on existence (`InboxArchiveApplyError.destinationArtifactMismatch`). Regression coverage: `Tests/SpinLabAppTests/LibraryWriteTransactionRollbackTests.swift`, `Tests/SpinLabAppTests/V230ApplyTests.swift`. `LibraryWriteTransaction` only owns the measurement+sidecar pair; index/registry refresh, the Inbox pending queue, and the audit log remain outside it.
- **Growth records (phase A of the Growth data contract)** — `Library/Growth/` owns the Tag Dictionary (`GrowthTagDictionary`), the single effective alias/type rule set (`GrowthRules`: built-in defaults ⊕ user increment, computed at read time), canonical normalisation (`GrowthNormalizer`, reusing `RegistryGrowthEnergyMapper`/`RegistryGrowthPulseMapper`) and the only write path for `batch.json.growths` in a V2 Library (`LibraryStore+Growth`: append/edit with operation-ID idempotency, stale-edit fingerprint and order check). `LibraryStore.writeV2BatchPayload` preserves `growths`, the `growthSchemaVersion` marker and unknown top-level fields for every other Batch write and rejects legacy Batch-level growth numerics once a Batch has adopted the contract. No UI, Registry, phone or Search/Compare/Web consumer is wired yet (phase B); real-Library migration is phase C. Contract: `spinlab/execution/design-growth-data-contract.md` §9.3. Coverage: `Tests/SpinLabAppTests/Growth*Tests.swift`.

## Maintenance Rule

When changing code:

- If a change touches a region first-read file, inspect that region's boundary table.
- If a change touches a shared point `SP-*`, update this index and the evidence in `REGION_MAP.md`.
- If a new cross-region dependency appears, classify it as `legitimate_cross_cutting`, `coordination_surface`, `suspect_coupling`, or `migration_candidate`.
- If a new shell/pattern repetition appears, add it to `REGION_MAP.md` Appendix G rather than extracting immediately.

## AG3 Dispatch Validation

> Validation date: 2026-04-29. Each task must resolve to first-read files, consumers/collaborators, and shared risks without reopening the full REGION_MAP.

| Task prompt | INDEX route | Result |
|---|---|---|
| "Inbox apply copied files but sidecar overrides are wrong" | Inbox → Apply/archive to Library: `App/ApplyCoordinator.swift`, `App/InboxArchiveApplyService.swift`, `Library/LibraryWriteTransaction.swift`, `Library/SpinLabFileSidecar.swift`; risks `SP-010`, `SP-011` | pass |
| "Library chart preview misses recently saved Workbench charts" | Library → Chart preview and stored artifacts; Workbench → Save chart/metrics to Library; risks `SP-007`, `SP-008` | pass |
| "Changing condition kind loses token-map entries" | Rules → Rule schema / RulesPanel state; risk `SP-001`; see [5.1.8 design seed](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/handoff/archive/2026-04-30-5.1.8-design-seed.md) | pass |
| "RulesPanel save does not affect Inbox routing until restart" | Rules → Rule runtime loading/cache + RulesPanel state/save; risks `SP-003`, `SP-002` | pass |
| "Workbench search cannot find sample by substrate alias" | Workbench → Search measurements; Cross-cutting → Import sample helpers; risks `SP-009`, `SP-013`, `SP-014` | pass |
| "Registry sheet aliases changed and Inbox routing regressed" | Cross-cutting → Registry bridge; Rules → Runtime rule config; risk `SP-005` | pass |
| "Add a new workflow workspace" | Workbench → Workflow shell/UI composition; then target workflow store pattern; shell candidates `G-006`, `G-008`, `G-015`; Workflow identity/config | pass |
| "Refactor large Library repository file" | Library → Library repository/filesystem index; structural debt queue + shell candidate `G-005`; boundary risks `SP-006`, `SP-007`, `SP-010` | pass |
| "Change sample key normalization" | Cross-cutting → Import sample helpers; Inbox drawer matching; Workbench search; risks `SP-012`, `SP-013`, `SP-014` | pass |
| "Audit UI components with no direct tests" | Region test sections plus REGION_MAP Appendix D; `UI/*`, `Features/*` UI components | pass with note: detailed blind-spot list remains in REGION_MAP, not duplicated here |

Miss cases: none in this 10-task sample. The only intentional fallback is detailed UI test blind spots, which remain in REGION_MAP Appendix D to avoid duplicating evidence tables in the current dispatch index.
