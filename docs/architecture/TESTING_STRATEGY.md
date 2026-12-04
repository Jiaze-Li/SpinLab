# Testing Strategy

Status: active

This document defines how to choose, classify, and run tests while editing the
Rules Book and nearby subsystems.

## Test Tiers

- Tier 0: build / compile checks
  - Use for compiler validation, module linkage, and broad regression gating.
  - Examples: `swift build`.
- Tier 1: fast unit tests
  - Use for narrow behavior checks with small fixture setup and no heavy I/O.
  - Prefer these first when validating a targeted change.
- Tier 2: module fixture tests
  - Use for tests that rely on bundled fixtures, temporary directories, or
    harness helpers that construct a realistic but isolated module state.
  - Rules-dependent tests should prefer `withBundledRules`,
    `withTempRulesBook`, `withTempRulesDirectory`, and `withUnconfiguredRules`.
- Tier 3: integration-heavy tests
  - Use for cross-module flows, persistence-heavy scenarios, and tests with
    broader runtime orchestration.

## Failure Classification Before Editing

Classify the failure before changing code:

- Runtime regression
- Stale test expectation
- Invalid fixture
- Missing dependency injection
- Async scheduling / timeout
- Toolchain blocker
- Pre-existing baseline issue

If the failure is not yet classified, do not edit code until it is.

## Test Selection Rule

- Targeted tests first.
- Full `swift test` only at closeout.

## Owner To Test Map

### Rules Book / RulesPanel

- `V515RulesBookStateTests`
- `V515RulesPanelStoreTests`
- `V515RulesPanelSaveValidationTests`
- `V515RulesSaveImmediateEffectTests`
- `V5114SharedSingletonAbsenceTests`
- `V5115RulesBootstrapperCharacterizationTests`
- `V5116RecomputeBannerFalsePositiveTests`

### Workbench Main Search

- `V332WorkflowWorkspaceDispatchTests`
- `V537WorkbenchSearchMirrorTests`
- `V538SelectedHitsBridgeAuditTests`

### Render / Payload

- `V400PlotRendererTests`
- `V563WorkflowStateBoundaryTests`

### Integration-Heavy

- `V537AnalysisLifecycleBoundaryTests`
- `V537SaveModuleBoundaryTests`
- `V213InboxClosedLoopTests`
- `V517RecomputeUITests`

## Rules Test Guidance

- Prefer the shared Rules test harness over local ad-hoc temp directory helpers.
- Use explicit rule-source helpers so the test shows whether it depends on:
  - bundled rules
  - a temporary Rules Book
  - a temporary Rules directory
  - an unconfigured Rules state
- Keep fixture scope as small as possible while still exercising the behavior
  under test.

## Test storage lifecycle

Test processes never use the real `Application Support/SpinLab` folder; default-path stores and
loggers resolve to a per-process `Application Support/com.spinlab.tests.<pid>` folder instead
(`AppInternalPaths.userDataDirectory(in:)`). `TestStorageLifecycle` keeps that area from growing:

- A test process deletes its own folder at exit. Only `logs/` is kept, and only when the process
  logged an error, so a failing run stays diagnosable.
- At start, a test process removes folders of dead processes that are older than 1 hour (24 hours
  for log-only folders, of which only the newest is kept). A folder is removed only if its name is
  exactly `com.spinlab.tests.<digits>`, it is a real directory owned by the current user, its
  top-level entries are all known test artifacts, and its pid is not a running test process.
  Anything else is left in place.

## Test run cost (measured 2026-12-04)

A snapshot to start from when shortening test time. Lifecycle state lives on the
task board (`docs/TASK_BOARD.md`, entry "测试耗时优化"), not here.

Environment: local Mac, 8 cores, 16 GB.

### One full run

- `swift test`: about 150 s of test execution (4295 tests, 482 suites), plus
  compilation. A first full build in a fresh worktree took about as long again.
- The CI "Controls Contract" job took about 11 min 36 s on one PR (#260): build
  333 s, 179 tests 196 s, guard self-test about 60 s, guard scan about 39 s. One
  run, not an average.

### One large task (Task 11 P2a, PR #260)

Estimated from command durations in the session log; some commands overlapped
with other work.

| Where the ~70 min went | Approx. |
|---|---|
| Full test runs (8 on the branch, 2 on unchanged `main`) | 28 min |
| Compilation and targeted tests while editing | 15 min |
| Everything else (reading, writing, review, GUI check, delivery) | 27 min |

Avoidable parts:

- About 13 min came from the intermittent write-lease test failure (proving it
  also happens on `main`, then rerunning the delivery check).
- Full runs were repeated before the change had settled. Running targeted tests
  while editing, then a full run at final text and after review fixes, usually
  means two or three full runs.

### Follow-up measurements

Build, test, gate and CI measurements taken later the same day, with method, raw
data and what remains unverified, are in
[test-run-cost-2026-12-04](test-run-cost-2026-12-04/README.md). Main findings:

- One slow test spends 51 of its 53 s building its workbook fixture.
- Changing only file timestamps forces a 110 s rebuild (no change: 2 s). CI
  restores its build cache and still compiles every app source file.
- The Rules global-state gate was held for about the whole parallel run, while the
  same suites take 48 s serially.

### Candidates for later work

1. Keep the existing rule: targeted tests first, full `swift test` at closeout.
2. Remove intermittent failures that force reruns. Process-wide singletons shared
   by parallel suites caused the write-lease one (fixed in PR #265).
3. Make the slow workbook fixture cheap.
4. Make the CI build cache effective, and do not scan or build more than a change
   needs.
5. Find out why gate holders hold the Rules global-state gate so long before
   changing the gate.
