# Architecture Index

> **Status**: current architecture dispatch entry.
> **Source**: distilled from the 5.1.6 region scan ([`REGION_MAP.md`](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/REGION_MAP.md), now in Git history only).
> **Code coverage**: every Workbench Shell and Workflows Swift file must be mapped; `scripts/verify_architecture_code_coverage.sh` enforces this and prints the current counts.
> **Scope**: this metric and checker currently cover `Sources/SpinLabApp/Workbench/{Shell,Workflows}/**/*.swift` against `workbench/SHELL_BLOCKS.md`, **not** repository-wide Swift. Re-run the checker to establish current counts.

## How To Use

### Adding new Swift code

Follow the current steps in [AGENTS.md](../../AGENTS.md) under **Adding Swift code**. Locate the owner area here before editing. For Workbench Feature Swift, keep `workbench/SHELL_BLOCKS.md`'s `## Code Map` updated and run `./scripts/verify_architecture_code_coverage.sh`; its current coverage is limited to that subtree. Install the local hook with `./scripts/install_git_hooks.sh` when applicable.

Do not present this as a full-repository Code Map guarantee.

### Reading the index

For a change request, pick the region first, then read:

1. **First-read files**: start here to understand ownership and current behavior.
2. **Consumers / collaborators**: inspect when the change crosses boundaries.
3. **Shared risks**: check before editing fields, paths, stores, or runtime config.
4. **Tests**: run or extend these when behavior changes.

Do not infer ownership from physical directory alone. Some `App/` files belong to a feature region by consumer.

## Region Summary

| Region | Owns | First-read files |
|---|---|---|
| Inbox | Import, parse, route, match, pending review, apply-to-library | [`architecture/inbox/INDEX.md`](inbox/INDEX.md) |
| Library | Archived measurement browsing/editing, library persistence, registry sync, sidecar viewing | [`architecture/library/INDEX.md`](library/INDEX.md) |
| Workbench | Measurement search, workflow analysis, shell blocks, plot shell, chart/metric persistence | [`architecture/workbench/INDEX.md`](workbench/INDEX.md) |
| Publish | Web library publishing: manual/automatic trigger, the one orchestration entry, web repository setting (`LibrarySettings.webLibraryRepoPath`), bundled runtime assets (`Contents/Resources/Publish/`), task status, script output, script launcher (Library data stays with Library) | `Publish/PublishFeatureStore.swift`; `Publish/WebLibraryAutoPublisher.swift`; `Publish/WebLibraryPublishService.swift`; `Publish/PublishPrimaryView.swift`; `scripts/publish_web_library.sh`; `docs/web_library.md` |
| Rules | Runtime rule config, rule loading/migration, RulesPanel UI | `Rules/UI/RulesManagementStore.swift`; `Rules/UI/RulesPanelView.swift`; `Rules/Logic/RuleLoader.swift`; `Rules/Logic/FilenameRuleSet.swift`; `Rules/Logic/RulesBootstrapper.swift` |
| Cross-cutting | App shell, global DI/navigation/logging, Domain contracts, Registry bridge, shared UI/storage | `App/SpinLabAppState.swift`; `App/AppEnvironment.swift`; `Shared/Domain/Models.swift`; `Library/Registry/SampleRegistry.swift`; `Shared/UI/AppWorkspaceShell.swift` |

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
| Rule runtime loading/cache | `Rules/Logic/RuleLoader.swift` | `Rules/Logic/SpinLabRuleProvider.swift`; `Rules/Logic/RulesConfigPaths.swift` |
| Rule schema / matching semantics | `Rules/Logic/FilenameRuleSet.swift` | `Rules/Logic/RuleCanonicalizer.swift`; `Rules/Logic/ConditionFieldCatalog.swift` |
| Runtime migration | `Rules/Logic/RulesBootstrapper.swift` | `Rules/Logic/WorkflowRegistryRetirementService.swift` |
| RulesPanel state/save | `Rules/UI/RulesManagementStore.swift` | `Rules/UI/SectionPersistenceStrategy.swift`; `Rules/UI/RulesSectionShell.swift` |
| RulesPanel UI sections | `Rules/UI/RulesPanelView.swift` | `Rules/UI/Sections/WorkflowSection.swift`; `Rules/UI/Sections/MeasuringConditionSection.swift`; `Rules/UI/Sections/SampleIdentificationSection.swift` |

**Boundary Rules**

| Shared point | Classification | Risk |
|---|---|---|
| `ConditionDefinition.tokenMap` carried two semantics | `suspect_coupling` (`SP-001`) | Field removed in 5.1.8; kept for history only. `ConditionDefinition.matches` / `ConditionStandardization` now carry the split semantics. Lifecycle status, if tracked, is in a `tech-debt` GitHub issue. |
| RulesPanel save reloads runtime rules consumed by multiple regions | `coordination_surface` (`SP-003`) | Save/reload changes can affect Inbox route, Registry lookup, Workbench condition options. |
| `workflow.json` owned by Rules but consumed by Workbench | `coordination_surface` (`SP-004`) | Keep config ownership in Rules; Workbench is read/display consumer. |

**Tests**

Start with `V515RulesPanelStoreTests.swift`, `V515RulesPanelSaveValidationTests.swift`, `V515RulesPanelCrossSectionTests.swift`, `V515RulesSaveImmediateEffectTests.swift`, `V515RulesEngineRegressionTests.swift`, `V515RulesBootstrapperMigrationTests.swift`.

## Cross-Cutting

**First-Read**

| Task area | Start here | Then inspect |
|---|---|---|
| App shell / global coordination | `App/SpinLabAppState.swift` | Feature stores under `Inbox/State/`, `Library/State/`, `Workbench/Shell/State/`; `App/SpinLabDataActor.swift`; `App/AppEnvironment.swift` |
| Navigation/root UI | `App/RootSplitView.swift` | `App/AppRouter.swift`; `App/SidebarTreeView.swift`; `App/SpinLabSidebarMenuProvider.swift` |
| Shared Domain models | `Shared/Domain/Models.swift` | `Shared/Domain/WorkflowSearchModels.swift`; `Shared/Domain/AnalysisPack.swift`; `Shared/Domain/RecomputePreviewItem.swift` |
| Registry bridge | `Library/Registry/SampleRegistry.swift` | `Library/Registry/RegistryLookupRuleBook.swift`; `Inbox/Logic/RegistrySubstrateRuleBook.swift`; `Library/State/RegistryCoordinator.swift` |
| Shared storage/UI infrastructure | `Shared/Core/AtomicFileWriter.swift`; `Shared/UI/AppWorkspaceShell.swift` | `Shared/UI/MetadataViews.swift`; `Shared/UI/HoverPopoverModifier.swift` |
| Workflow identity/config | `Shared/Domain/Workflow/WorkflowKey.swift` | `Rules/Logic/WorkflowDefinition.swift`; `Rules/Logic/WorkflowDefinitionStore.swift`; `Rules/Logic/WorkflowRegistry.swift` |

**Boundary Rules**

| Shared point | Classification | Risk |
|---|---|---|
| Registry serves Inbox + Library and reads Rules aliases | `coordination_surface` (`SP-005`) | Treat Registry as cross-cutting bridge, not a single-region feature. |
| Import sample helpers used outside Import | `migration_candidate` (`SP-013`, `SP-014`) | Shared semantic placement candidate; revisit when touching sample semantics. Audited 2026-08-19. Lifecycle status, if tracked, is in a `tech-debt` GitHub issue. |
| Workflow identity aliases | `legitimate_cross_cutting` (`SP-015`) | Keep as shared Workflow config contract. |

## Architecture Debt References

Structural debt lifecycle (Open/Deferred/priority/planned migration/Resolved) is tracked exclusively in `tech-debt` GitHub issues. This section records architectural facts, current invariants, and future reconsideration triggers only — not lifecycle state.

- **Dynamic workspace store ownership** — see [`workbench/TECH_DEBT_DYNAMIC_WORKSPACE_STORE_OWNERSHIP.md`](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/workbench/TECH_DEBT_DYNAMIC_WORKSPACE_STORE_OWNERSHIP.md). Current invariant: the fixed six-store model matches the product schema (one workspace store per implemented workflow); `WorkspaceWorkflowIDResolver` is bootstrap-only. Reconsideration trigger: the product supports multiple Rule Book entries per workspace implementation, or workflowID-keyed workspace instances become a real requirement.
- **`ConditionDefinition.tokenMap` split** (`SP-001`) — field removed and semantics split in 5.1.8; `ConditionDefinition.matches` / `ConditionStandardization` now carry the split semantics. See [5.1.8 s1 design](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/handoff/archive/2026-04-30-5.1.8-s1-design.md).
- **Rules save/reload propagation boundary** (`SP-002`/`SP-003`) — `RulesManagementStore.persist` reloads the canonical `RuleLoader` cache once (`ruleLoader.reloadCached()`) before invoking `onRulesSaved()`; `SpinLabAppState.refreshAfterRulesBookChange` reuses that already-fresh cache via `loadCached()` instead of forcing a second reload, then drives routing (`refreshRoutingRuleMetadata(forceReload: false)`), Inbox pending-hint recompute, and Workbench workflow-definition refresh from it. Regression coverage: `Tests/SpinLabAppTests/V515RulesSaveSingleReloadPropagationTests.swift`. `SP-002`/`SP-003` remain in `REGION_MAP.md` as current coordination-boundary evidence.
- **Sample semantic helper placement** (`SP-013`/`SP-014`) — `SampleSemanticDescriptor`'s `fromSampleKey`/`canonicalKey` surface is domain-like and may relocate opportunistically; its rule-backed constructors and `SampleKeyNormalizer` genuinely depend on `FileRoutingRuleBook` and remain legitimately Import-owned. See `SP-013`/`SP-014` in `REGION_MAP.md` (`migration_candidate`). Reconsideration trigger: sample semantics/normalization architecture materially changes, or a new consumer needs rule-validated sample semantics without depending on `FileRoutingRuleBook`.
- **Workbench→Library artifact storage boundary** (`SP-007`/`SP-009`) — Library owns artifact/index on-disk layout (`LibraryArtifactLayout`) and index codec + missing-vs-corrupt read policy (`LibraryChartIndexStore`, `LibraryMeasurementDataStore`); Workbench UseCases (`PersistChartArtifactUseCase`, `SaveRSMChartToLibraryUseCase`, `PersistMeasurementDataUseCase`, the `Load*UseCase` family, `BackfillMeasurementPlotIndexUseCase`) keep chart identity, overwrite/stale-file semantics, and domain orchestration. `LibraryDiskCleanupService` and `ChartAssetAuditService` use the same strict/audit read paths; `ChartAssetAuditService.audit` treats a corrupt or unresolvable index as non-orphan-eligible rather than empty, and `BackfillMeasurementPlotIndexUseCase`'s index write is atomic via `AtomicFileWriter`.
- **Inbox→Library apply write invariants** (`SP-010`/`SP-011`) — `LibraryWriteTransaction` is the sole, exclusive canonical write path for Inbox apply (measurement + sidecar staged together, moved together on commit); no production caller bypasses it. `LibraryWriteTransaction.rollback()` does not silently swallow cleanup failures — it returns a `RollbackFailure` describing any surviving destination/temp artifact, continues attempting the rest of the cleanup instead of stopping at the first failure, and `commit()` wraps an incomplete rollback in `CommitFailure` so the original error and the rollback outcome are both visible. `InboxArchiveApplyService` logs and audits (`import_audit.log`) rollback-incomplete distinctly from a clean failure. Apply fails closed (no overwrite, no delete) when a destination measurement file and its sidecar disagree on existence (`InboxArchiveApplyError.destinationArtifactMismatch`). Regression coverage: `Tests/SpinLabAppTests/LibraryWriteTransactionRollbackTests.swift`, `Tests/SpinLabAppTests/V230ApplyTests.swift`. `LibraryWriteTransaction` only owns the measurement+sidecar pair; index/registry refresh, the Inbox pending queue, and the audit log remain outside it.
- **Growth records (phase A of the Growth data contract)** — `Library/Growth/` owns the Tag Dictionary (`GrowthTagDictionary`), the single effective alias/type rule set (`GrowthRules`: built-in defaults ⊕ user increment, computed at read time), canonical normalisation (`GrowthNormalizer`, reusing `RegistryGrowthEnergyMapper`/`RegistryGrowthPulseMapper`) and the only write path for `batch.json.growths` in a V2 Library (`LibraryStore+Growth`: append/edit with operation-ID idempotency, stale-edit fingerprint and order check). `LibraryStore.writeV2BatchPayload` preserves `growths`, the `growthSchemaVersion` marker and unknown top-level fields for every other Batch write and rejects legacy Batch-level growth numerics once a Batch has adopted the contract. No UI, Registry, phone or Search/Compare/Web consumer is wired yet (phase B); real-Library migration is phase C. Contract: `spinlab/execution/design-growth-data-contract.md` §9.3. Coverage: `Tests/SpinLabAppTests/Growth*Tests.swift`.

## Maintenance Rule

When changing code:

- If a change touches a region first-read file, inspect that region's boundary table.
- If a change touches a shared point `SP-*`, update this index.
- If a new cross-region dependency appears, classify it as `legitimate_cross_cutting`, `coordination_surface`, `suspect_coupling`, or `migration_candidate`.
