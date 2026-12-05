# Testing Strategy

Status: active

This document defines how to maintain, choose, classify, and run SpinLab tests.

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
- Do not routinely rebuild or run the full suite on the unchanged starting
  baseline. Reuse trustworthy baseline evidence for the same effective inputs
  and environment; use source inventory or test discovery for counts when
  sufficient. Run baseline checks when diagnosing a suspected pre-existing
  failure, evidence is missing or stale, or a controlled before/after
  comparison actually requires them.
- When the task requires independent review before Draft handoff, prefer
  targeted tests and necessary negative checks on the candidate first, then
  complete the independent review and its necessary fixes before committing
  the final candidate and registering expensive final acceptance checks.
  Decide on discretionary polish before that final run. After final checks,
  avoid optional edits that would invalidate evidence for little benefit;
  required fixes still take priority and must be revalidated. Earlier full
  checks remain appropriate if needed for review, diagnosis or risk control.
  This does not change Deliver's exact-HEAD check requirement, required
  acceptance scope, or the post-Ready bot review sequence.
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

## Test Suite Lifecycle

Maintain the suite as part of the behavior it protects, not as an append-only
record of past tasks. The goal is effective regression protection and reasonable
maintenance cost, not a target test count or line count.

- Before adding or changing tests, look for existing coverage of the affected
  behavior and prefer extending or consolidating the owning tests. Name new
  suites by stable behavior or responsibility rather than version, PR or task
  number. Do not bulk-rename existing suites.
- When changing, replacing or deleting behavior or a contract, inspect the
  relevant tests and scripts in the same PR. Search by affected symbols,
  behavior and paths; update or retire superseded checks and preserve valid
  regression coverage. Check corresponding CI filters, trigger paths, test
  scripts and documentation references when renaming, moving or removing tests
  or the files they reference. A selected suite or required input that no
  longer exists must not silently count as verified.
- Prefer behavior and outcome assertions over assertions on implementation
  text. Source inspection remains appropriate for durable architecture or
  dependency constraints that behavior tests cannot adequately express.
  Document what invariant such a check protects; do not add checks merely to
  prevent a retired identifier from reappearing. Do not rewrite unrelated
  existing checks solely to comply with this guidance.
- Tests must be able to fail when the behavior they protect is wrong.
  Required fixtures, resources, scan inputs and prerequisites must fail
  visibly if absent or unreadable; an empty scan or unexecuted assertion is
  not evidence of success. Do not return early or conditionally bypass an
  assertion in a way that reports an unverified test as passing. A compile,
  throw or crash check is legitimate when that is the explicit property
  under test and the check can actually fail.
- For optional real-data or environment-dependent tests, retain the test and
  report a visible skipped/disabled result with a reason when prerequisites
  are unavailable (for example Swift Testing traits or XCTest skip).
  A skip is not evidence that real-data acceptance succeeded. If a task
  explicitly requires that acceptance, unavailable data is a blocker, not
  permission to waive it. Keep test inputs isolated from real user data
  except for authorized read-only real-data acceptance.
  The data-dependent cases in the AFM real-data suites
  (`AFMRealDataAcceptanceTests`, `AFMRobustPlaneRealDataComparisonTests`,
  `AFMRealFileSmokeTests`, and `AFMEndToEndRealFileTests`) are optional by
  default: when local input data is missing they should show as skipped, not
  as passed or failed. Cases in those suites that need no local data must
  always run. When the task requires real-data acceptance, missing inputs or
  a skipped required scenario block that acceptance. Incorrect results with
  available data must still fail. A test that still records a failure for
  missing input has failed: report it as a failure with its cause, and do not
  relabel it as a skip.
- Do not hide suites behind undefined compilation flags or comment them out
  to obtain a green run. Repair, replace or retire them with evidence; if a
  temporary skip is necessary, make it visible, explain why and record the
  follow-up in the canonical shared TASK_BOARD with a reconsideration
  trigger. Do not create a separate test-debt tracker.

Evidence for retiring or consolidating a test:

| Reason | Required evidence |
| --- | --- |
| Obsolete behavior or contract | Show why it no longer applies, including supported compatibility |
| Duplicate or replaced check | Identify remaining coverage and explain why it is equivalent or stronger |
| Important regression protection | Prefer a targeted negative or mutation check in an isolated temporary copy to demonstrate that remaining coverage detects the regression; explain alternative evidence if not practical |
| Safety or replacement coverage uncertain | Retain the test |

Preserve scientific correctness, data safety, persistence, transactions,
recovery, failure visibility, supported compatibility and test isolation.
Do not weaken assertions to make a run pass, remove a test merely because it
is old or slow, or relax CI selection to conceal a failure. For the affected
scope, record the rationale and replacement evidence in the existing PR
review/acceptance record. If no test maintenance is needed, one short
sentence explaining why is sufficient; do not add a separate report.
Reviewers check this scope rather than scanning the whole suite on every PR.
No per-test registry, expiration dates, quotas or automatic deletion.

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

### Python and standalone checks

- Changes affecting Web Library behavior, mobile writeback (phone note, result
  or operation flows), or static Web Library export (including
  `scripts/export_static_library.py` and `scripts/web_library_export/`) must
  run `pytest scripts/tests` as part of closeout, in addition to the otherwise
  applicable checks. This is a behavior-based scope: shared code, templates,
  scripts and fixtures that affect these flows count. Unrelated desktop image,
  PDF and other exports do not trigger this requirement by themselves.
- For mobile writeback changes, these three browser-based end-to-end tests
  must actually execute and pass:
  - `scripts/tests/test_mobile_browser_e2e.py::test_mobile_phase1_chrome_e2e_and_fault_injection`
  - `scripts/tests/test_mobile_result_e2e.py::test_mobile_phase2_result_chrome_e2e`
  - `scripts/tests/test_mobile_note_e2e.py::test_mobile_phase3_note_chrome_e2e`

  They need a headless browser and the sibling `SpinLab-Web-Library` checkout;
  record that checkout's commit and local changes with the result, since it is
  part of what was tested. Run `swift build --build-tests` first: their
  harnesses run Swift tests under short timeouts that a fresh build can
  exceed. A skip or unavailable prerequisite in these scenarios blocks
  closeout; a green aggregate pytest result alone is insufficient.
- A test that exercises the installed `/Applications/SpinLab.app` is evidence
  about that installed build, not about the HEAD being verified unless the app
  was built from it.
- Use the actual test runner, not direct execution of pytest source files.
  Report failures, skipped cases and unavailable dependencies explicitly;
  do not treat a missing prerequisite as a passed required check. A required
  acceptance scenario that cannot be exercised remains unverified.
- Maintain the invocation and its owning trigger for standalone tests and
  guards when changing them. Relevant script and guard checks remain
  required under the existing closeout rules. This section does not change
  CI filters or add a new CI job.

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
