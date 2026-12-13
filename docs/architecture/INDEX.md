# Architecture Index

> **Status**: current architecture dispatch entry: what each region is responsible for, and its boundary risks.
> **Ownership**: the directory is the owner. Which folders, layers and workflows exist is recorded only in `scripts/architecture_rules.json` and enforced by `scripts/check_architecture.py`; this index does not list source files.

## Architecture Rules

These seven rules apply to every area, including ones added later. How rules are added, removed and checked is in [AGENTS.md](../../AGENTS.md) under **Architecture rules**.

1. **One thing is done in one place.** Shared behaviour is written once and everything goes through it: no copies, no detours.
2. **One fact has one authoritative record.** Other places read it; they do not keep their own copy.
3. **Dependencies point one way, in layers; new features start as their own block.** UI → business logic → storage, handing over only through the agreed entry points: no skipped layers, no reverse dependencies. A new feature lives in its own module (a folder now, its own compiled module once that is possible) and uses existing parts only through their entry points; it is not added into an existing large file or store.
4. **The UI is uniform and usable.** Only the prescribed components, spacing and text roles; clickable controls do not overlap and are not smaller than the minimum size.
5. **Uncertainty is reported, not guessed.** When something cannot be read, conflicts or is uncertain, fail or ask for human confirmation; never guess silently.
6. **No leftovers.** Unused code, files, docs, old implementations and rules are deleted in the same task, or get an issue with an end condition.
7. **Every code file has an owner; docs state only current rules, and their references are real.**

Each row below has exactly one status, verified by `scripts/check_docs.py`:
**Enforced** names the checks that run in CI (a script under `scripts/`, or a Swift test class run by a workflow);
**Planned** links an open issue on the roadmap and states when it is done;
**Checkup** has no automated check and is looked at only by the periodic architecture checkup.

| ID | Status | How it is kept |
|---|---|---|
| 1a | Enforced | `scripts/check_controls_contract.sh` (workflows do not re-implement Common/Plot controls), `scripts/check_plot_style.sh` (plot text goes through the shared text policy) |
| 1b | Enforced | `scripts/check_duplicate_implementations.py` (a member written the same way in several workflow stores goes into a shared protocol default instead; the baseline only shrinks) |
| 1c | Enforced | `scripts/check_sample_edit_entry.py` (sample metadata is written only through LibrarySampleEditService; the creation entry and the Registry path are the named exceptions; the baseline only shrinks) |
| 2 | Checkup | The checkup looks for facts stored in more than one place |
| 3a | Enforced | `scripts/check_architecture.py` (dependencies between areas point downwards; the reverse-dependency baseline only shrinks) |
| 3b | Enforced | `scripts/check_architecture.py` (inside an area, UI → State → Logic → Storage with no reversed layer and no skipped layer for types that do work (classes, actors, protocols, and structs or enums named …Service, …Store, …Loader and the like); every folder declares its layer; the in-area baseline only shrinks) |
| 3c | Enforced | `scripts/check_file_size.py` (Swift files and types — main file plus Type+Xxx extension files — over 800 lines may only shrink; the baseline only shrinks) |
| 3d | Planned #341 | Done when a new area or workflow must be its own SwiftPM module, checked by the Architecture check (starts once #324 closes) |
| 4a | Enforced | `scripts/check_ui_rules.sh` (spacing tokens, text roles, sheet sizing; the baseline only shrinks) |
| 4b | Enforced | `ControlsSurfaceLayoutTests` (no overlap and minimum size in the Workbench controls panel; Controls Contract Guard runs it after merging into main and daily, not on pull requests) |
| 4c | Planned #342 | Done when the overlap and minimum-size checks cover the other main screens and run in CI |
| 5 | Checkup | The checkup looks for silent fallbacks, swallowed errors and guessed values |
| 6a | Enforced | `scripts/check_unused_code.py` (types, functions and properties that no product code uses, including code only tests call, found by Periphery; Controls Contract Guard runs it; the baseline only shrinks) |
| 6b | Enforced | `scripts/check_docs.py` (no task material in the repository; the grandfathered-docs list only shrinks; every only-shrinks baseline is registered with an open issue that clears it) |
| 7a | Enforced | `scripts/check_architecture.py` (every Swift file sits in an owning area's folder) |
| 7b | Enforced | `scripts/check_docs.py` (docs in allowed places, real links and code paths, and this table's statuses) |

## How To Use

### Adding new Swift code

Follow [AGENTS.md](../../AGENTS.md) under **Adding Swift code**: put the file in the owning region's folder and let `python3 scripts/check_architecture.py` confirm placement and dependency direction.

### Reading the index

For a change request, pick the region below by responsibility, then read its dispatch entry, its boundary risks and the source in its folder. Inspect consumers when the change crosses boundaries, and run or extend the region's tests when behavior changes.

## Region Summary

| Region | Owns | Dispatch entry |
|---|---|---|
| Inbox | Import, parse, route, match, pending review, apply-to-library | [`architecture/inbox/INDEX.md`](inbox/INDEX.md) |
| Library | Archived measurement browsing/editing, library persistence, registry sync, sidecar viewing | [`architecture/library/INDEX.md`](library/INDEX.md) |
| Workbench | Measurement search, workflow analysis, shell blocks, plot shell, chart/metric persistence | [`architecture/workbench/INDEX.md`](workbench/INDEX.md) |
| Publish | Web library publishing: manual/automatic trigger, the one orchestration entry, web repository setting (`LibrarySettings.webLibraryRepoPath`), bundled runtime assets, task status, script output, script launcher (Library data stays with Library) | this file; `docs/web_library.md` |
| Rules | Runtime rule config, rule loading/migration, RulesPanel UI | [`architecture/rules/INDEX.md`](rules/INDEX.md) |
| Cross-cutting | App shell, global DI/navigation/logging, Domain contracts, Registry bridge, shared UI/storage | this file; see below |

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

Dispatch entry: [`architecture/rules/INDEX.md`](rules/INDEX.md)

**Boundary Rules**

| Shared point | Classification | Risk |
|---|---|---|
| `ConditionDefinition.tokenMap` carried two semantics | `suspect_coupling` (`SP-001`) | Field removed in 5.1.8; kept for history only. `ConditionDefinition.matches` / `ConditionStandardization` now carry the split semantics. Lifecycle status, if tracked, is in a `tech-debt` GitHub issue. |
| RulesPanel save reloads runtime rules consumed by multiple regions | `coordination_surface` (`SP-003`) | Save/reload changes can affect Inbox route, Registry lookup, Workbench condition options. |
| `workflow.json` owned by Rules but consumed by Workbench | `coordination_surface` (`SP-004`) | Keep config ownership in Rules; Workbench is read/display consumer. |

**Tests**

Start with `V515RulesPanelStoreTests.swift`, `V515RulesPanelSaveValidationTests.swift`, `V515RulesSaveImmediateEffectTests.swift`, `V515RulesEngineRegressionTests.swift`, `V515RulesBootstrapperMigrationTests.swift`.

## Cross-Cutting

**Boundary Rules**

| Shared point | Classification | Risk |
|---|---|---|
| Registry serves Inbox + Library and reads Rules aliases | `coordination_surface` (`SP-005`) | Treat Registry as cross-cutting bridge, not a single-region feature. |
| Sample-key and filename grammar used by Rules, Library and Inbox | `legitimate_cross_cutting` (`SP-013`, `SP-014`) | Lives in `Rules/Logic` (the Rules Book owns the grammar); Inbox keeps only routing-rule-backed helpers such as `SampleKeyNormalizer`. |
| Workflow identity aliases | `legitimate_cross_cutting` (`SP-015`) | Keep as shared Workflow config contract. |

## Architecture Debt References

Structural debt lifecycle (Open/Deferred/priority/planned migration/Resolved) is tracked exclusively in `tech-debt` GitHub issues. This section records architectural facts, current invariants, and future reconsideration triggers only — not lifecycle state.

- **Dynamic workspace store ownership** — see [`workbench/TECH_DEBT_DYNAMIC_WORKSPACE_STORE_OWNERSHIP.md`](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/workbench/TECH_DEBT_DYNAMIC_WORKSPACE_STORE_OWNERSHIP.md). Current invariant: the fixed six-store model matches the product schema (one workspace store per implemented workflow); `WorkspaceWorkflowIDResolver` is bootstrap-only. Reconsideration trigger: the product supports multiple Rule Book entries per workspace implementation, or workflowID-keyed workspace instances become a real requirement.
- **`ConditionDefinition.tokenMap` split** (`SP-001`) — field removed and semantics split in 5.1.8; `ConditionDefinition.matches` / `ConditionStandardization` now carry the split semantics. See [5.1.8 s1 design](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/handoff/archive/2026-04-30-5.1.8-s1-design.md).
- **Rules save/reload propagation boundary** (`SP-002`/`SP-003`) — `RulesManagementStore.persist` reloads the canonical `RuleLoader` cache once (`ruleLoader.reloadCached()`) before invoking `onRulesSaved()`; `SpinLabAppState.refreshAfterRulesBookChange` reuses that already-fresh cache via `loadCached()` instead of forcing a second reload, then drives routing (`refreshRoutingRuleMetadata(forceReload: false)`), Inbox pending-hint recompute, and Workbench workflow-definition refresh from it. Regression coverage: `Tests/SpinLabAppTests/V515RulesSaveSingleReloadPropagationTests.swift`. `SP-002`/`SP-003` remain current coordination boundaries.
- **Sample semantic helper placement** (`SP-013`/`SP-014`) — `SampleSemanticDescriptor`, `SampleTokenization` and `FilenameRuleParser` are the grammar the Rules Book defines and live in `Rules/Logic`, so Rules, Library and Inbox all use them downwards. `SampleKeyNormalizer` depends on `FileRoutingRuleBook` and stays with Inbox. `MeasurementTimestampResolver` reads a fact of the measurement file and lives in `SpinLabDomain/Measurement`.
- **Workbench→Library artifact storage boundary** (`SP-007`/`SP-009`) — Library owns artifact/index on-disk layout (`LibraryArtifactLayout`) and index codec + missing-vs-corrupt read policy (`LibraryChartIndexStore`, `LibraryMeasurementDataStore`); Workbench UseCases (`PersistChartArtifactUseCase`, `SaveRSMChartToLibraryUseCase`, `PersistMeasurementDataUseCase`, the `Load*UseCase` family, `BackfillMeasurementPlotIndexUseCase`) keep chart identity, overwrite/stale-file semantics, and domain orchestration. `LibraryDiskCleanupService` and `ChartAssetAuditService` use the same strict/audit read paths; `ChartAssetAuditService.audit` treats a corrupt or unresolvable index as non-orphan-eligible rather than empty, and `BackfillMeasurementPlotIndexUseCase`'s index write is atomic via `AtomicFileWriter`.
- **Inbox→Library apply write invariants** (`SP-010`/`SP-011`) — `LibraryWriteTransaction` is the sole, exclusive canonical write path for Inbox apply (measurement + sidecar staged together, moved together on commit); no production caller bypasses it. `LibraryWriteTransaction.rollback()` does not silently swallow cleanup failures — it returns a `RollbackFailure` describing any surviving destination/temp artifact, continues attempting the rest of the cleanup instead of stopping at the first failure, and `commit()` wraps an incomplete rollback in `CommitFailure` so the original error and the rollback outcome are both visible. `InboxArchiveApplyService` logs and audits (`import_audit.log`) rollback-incomplete distinctly from a clean failure. Apply fails closed (no overwrite, no delete) when a destination measurement file and its sidecar disagree on existence (`InboxArchiveApplyError.destinationArtifactMismatch`). Regression coverage: `Tests/SpinLabAppTests/LibraryWriteTransactionRollbackTests.swift`, `Tests/SpinLabAppTests/V230ApplyTests.swift`. `LibraryWriteTransaction` only owns the measurement+sidecar pair; index/registry refresh, the Inbox pending queue, and the audit log remain outside it.
- **Growth records (phase A of the Growth data contract)** — `Rules/Logic/` owns the Tag Dictionary (`GrowthTagDictionary`, including the canonical Growth date form), the stored value type (`GrowthValue`) and the single effective alias/type rule set (`GrowthRules`: built-in defaults ⊕ user increment, computed at read time), which the Rules Book stores and edits; `Library/Growth/` owns canonical normalisation (`GrowthNormalizer`, reusing `RegistryGrowthEnergyMapper`/`RegistryGrowthPulseMapper`) and the only write path for `batch.json.growths` in a V2 Library (`LibraryStore+Growth`: append/edit with operation-ID idempotency, stale-edit fingerprint and order check). `LibraryStore.writeV2BatchPayload` preserves `growths`, the `growthSchemaVersion` marker and unknown top-level fields for every other Batch write and rejects legacy Batch-level growth numerics once a Batch has adopted the contract. No UI, Registry, phone or Search/Compare/Web consumer is wired yet (phase B); real-Library migration is phase C. Contract: [design-growth-data-contract.md](https://github.com/Jiaze-Li/SpinLab/blob/b9a6d8f40a267768e9e1a87fcdfc7efb201ccc66/docs/architecture/spinlab/execution/design-growth-data-contract.md) §9.3. Coverage: `Tests/SpinLabAppTests/Growth*Tests.swift`.

## Maintenance Rule

When changing code:

- If a change touches a region's responsibility or a shared point `SP-*`, inspect that region's boundary table and update this index.
- A new dependency between regions must point downwards; `scripts/check_architecture.py` rejects any reverse dependency that is not already in its shrinking baseline.
