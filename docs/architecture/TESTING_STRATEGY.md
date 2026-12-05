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

- Compile check while editing: to find app compile errors, use `swift build`.
  It does not compile or run tests, so it replaces neither targeted tests nor
  the closeout below. It saves time over several edit-compile rounds after
  declarations change, because building tests then reprocesses the whole test
  module; if you are about to run tests anyway, run them directly
  ([measurements](test-run-cost-2026-12-04/CI_PERFORMANCE_FOLLOWUP.md)).
- Targeted tests first: during editing and review fixes, run the smallest
  sufficient tests for the affected behavior and dependencies. Broaden coverage
  when the impact is uncertain or the change is high-risk.
- At closeout, run full `swift test` on the final HEAD when the table under
  Closeout Scope requires it; normally once, with additional runs when justified
  by a regression, a meaningful change to the verified inputs, or insufficient
  evidence. Do not skip required acceptance checks.
- Reuse trustworthy test evidence for the same HEAD and effective test
  environment/baseline instead of rerunning solely because the agent role changes.
  Revalidate if the evidence becomes stale. Independent review and task-specific
  acceptance remain required.
- Classify failures before retrying; fix flaky tests rather than hiding failures
  or weakening assertions.

## Closeout Scope

Choose the local closeout from what the change actually affects, before
registering acceptance commands (diagnostic runs are not registered). A mixed
change takes the strictest row. Stricter task or project acceptance still applies.

| Change | Local closeout |
| --- | --- |
| Documentation or CI configuration only | The matching document, CI or script checks; full `swift test` not required |
| Standalone build, packaging or install scripts with no effect on Swift behavior | Related script tests and applicable real build / install acceptance; full `swift test` not required |
| Test code or test support only | Affected tests; full `swift test` for shared fixtures, test isolation, the global harness, or unclear impact |
| Swift app behavior, scientific algorithms, data persistence, cross-module logic, dependencies or package definition, or unclear impact | Applicable targeted tests and full `swift test` |

- Classify by effect, not file extension: a change to Swift inputs, resources,
  rules, dependencies, toolchain, environment or test behavior (including through
  a generating script) is judged by what it affects.
- A version bump does not raise the scope: ignore the version-string change in
  `AppVersion.swift` when choosing the row. The version check and applicable
  build / install acceptance still apply.
- Some Swift tests and app code read non-Swift files (design documents,
  resources, scripts). Before skipping the full run, search `Tests/` and
  `Sources/` for the changed file names and paths, and run the tests that depend
  on any real use found. The search is only an investigation aid: it cannot find
  every indirect dependency (assembled paths, directory scans, scripts calling
  scripts). If the impact is still unclear, widen verification, up to the full run.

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

## Test efficiency

Optimize end-to-end delivery time, not the count of tests or the sum of command
durations. The engineering target is for time actually blocked by compilation,
tests and CI to be below 20% of task elapsed time, with a longer-term goal below
10%. These are improvement targets, not permission to omit verification or
universal per-task merge gates.

- Evaluate representative real tasks using wall time from task start to
  acceptance-ready. Count the union of intervals blocked by compilation,
  tests, CI or test-failure investigation/retries, excluding intervals in which
  useful task work proceeds concurrently. Report cumulative command time
  separately; do not double-count overlapping waits.
- Prefer existing incremental builds, targeted tests and valid evidence reuse.
  Independent review and CI may proceed concurrently against a stable HEAD;
  required checks must still pass for the final effective revision.
- When a task needs GUI acceptance and its push is authorized, push the Draft
  head once its required local checks pass, so remote CI runs while GUI acceptance runs against that same
  HEAD. If a GUI fix changes HEAD, invalidate the affected evidence and rerun
  what it requires. This does not allow Ready or merge before acceptance.
- Retain regression coverage, task acceptance criteria and applicable GUI checks,
  especially data correctness, persistence, transactions, recovery and failure
  visibility. Preserve isolation from real user data.
- Measure the critical path before restructuring shared state, changing module
  boundaries or adding infrastructure. Do not remove expensive tests merely
  to improve timing.
- Deliver owns the common workflow and review mechanics; do not create a second
  delivery policy or task tracker here.

The dated baseline and reproduction method are in
[test-run-cost-2026-12-04](test-run-cost-2026-12-04/README.md).
Technical-debt lifecycle state lives only on the shared TASK_BOARD
(entry "测试耗时优化").
