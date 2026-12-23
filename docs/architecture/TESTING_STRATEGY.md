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

## Where checks run

During development use `./scripts/run_full_tests.sh --filter <suite>` or
`python3 -m pytest <test-file>`. Both full-suite commands stop with guidance if given no arguments.

After targeted checks and fixes, fetch the latest main and commit the candidate.
Run `./scripts/run_full_tests.sh --final` on the Mac and, when required,
`python3 scripts/run_python_tests.py --final`. Both use the same machine lock.
They check the working tree and HEAD before waiting, after waiting and on success.
The check uses local `origin/main`. A newer main can merge cleanly without a sync.
Conflicts stop verification before the build. The guard never changes branches.

To diagnose a problem that needs the whole suite, replace `--final` with
`--diagnostic --reason "what needs the full run"`. This can run with local edits.
It provides no final evidence and leaves both failed acceptance records intact.
GitHub's Version Guard compares the temporary merge with its own first parent,
so another release on main cannot change the check for that snapshot.

GitHub also runs the Research Contract golden and the script checks. Web changes
add the full local Python suite, including cases that require private dependencies.

| Where | What runs |
|---|---|
| Local full run (`./scripts/run_full_tests.sh --final`) | Every `swift test` suite, including real-file tests, source-inspection tests, the Controls Contract tests, `MeasurementTableFormatFreezeTests` and the rule suites. It skips only `ControlsContractGuardTests`, which re-runs a script GitHub runs. It runs the tests in several test processes at once (`scripts/run_tests_in_parallel.py`; every test once, and it fails if fewer tests ran than `swift test list` lists) and prints the build time and the test time. The slowest group starts first. After a failed run it does not repeat everything ([Rerun after a failure](#rerun-after-a-failure)). |
| macOS jobs of `Controls Contract` (see [Which Mac](#which-mac)) | The Swift watchdog tests (live macOS `sample`) and D1 notes migration (synthetic SQLite and a built SpinLabApp) run after the golden on build-enabled runs. Controls Contract AST guard and its self-test, and the unused-code guard (Periphery) and its self-test. These macOS jobs are skipped when `scripts/ci_needs_build.sh` finds only documentation or the automatic version number changed; the required check then passes without a Mac. On pull requests one Swift test, in a job of its own that runs beside the others (the required check `Controls Contract` waits for both): `ResearchContractGoldenTests`, which compares the Research Contract v1 output of a fixed synthetic example with `Tests/SpinLabAppTests/TestData/ResearchContract/research-contract-v1.json` (it also stays in the local full run). The test itself takes seconds; its cost is compiling the test target (about 5 minutes after a change to app code, seconds otherwise, since the build starts from the previous one). Docs Guard checks that the Web Library's research-topic fixture uses no field that golden lacks (`scripts/tests/test_research_contract_fixture.py`). After a merge into main and daily it also runs `ControlsSurfaceLayoutTests`, which enforces architecture rule 4b. |
| GitHub, Linux | The check that table-format records are never rewritten (first job of `Controls Contract`), and the Architecture, Docs, UI Rules, Plot Style, Version, Rules Book (`Run Rule Drift Guard`) and checkup guards, each with its self-test. Docs Guard uses pytest for Web Library export, publishing, headless Chrome persistence, parallel test scheduling, the machine guard and the 3ω disposition list. |

To test several pull requests at once, merge their branches into one temporary branch and do one
full run on it: one build and one test run instead of one per pull request.

### Rerun after a failure

`./scripts/run_full_tests.sh --final` remembers a failed run in its worktree:

- **Code changed since:** every test runs, the groups that failed first. If one of those groups fails
  again, no further group starts, because the fix did not work.
- **Same code** (same commit, file contents, Swift version, test settings and test list, at
  most two hours later, nothing edited between the build and the end of the failed run): only the
  groups that have not passed run. The random `SPINLAB_TEST_FILES` scratch path changes
  on every launch and is excluded. Inputs such as `SPINLAB_AFM_SAMPLE_ROOT` still count. The result says how many tests passed in the earlier run, and
  together the two runs cover every test once, so a pass is valid for acceptance. A test that
  failed and then passes on the same code is printed as `INTERMITTENT`: record it as
  [Failure Classification](#failure-classification-before-editing) requires, because a rerun of a
  few groups loads the Mac less than a full run and can hide a failure that needs load.
- When the same place fails a second time, find the cause before running again. A longer time limit
  is a fix only once the cause is known to be slowness.

`SPINLAB_TEST_ALL_CHUNKS=1` ignores the earlier run and runs everything; use it to check a fix for a
failure that needs load.

After a failed `python3 scripts/run_python_tests.py --final`, the next final run can
reuse complete passes from `test_publish_research_topics.py` and
`test_research_topics_page.py`. It prints the credited files and count.
`test_web_library_publish_guards.py` always runs because it can use the installed app.
All other files run again, including files with skips or uncertain inputs. Nothing
retries automatically. A previously failing file that now passes cleanly is marked
`INTERMITTENT`. A skip in that file cannot clear the earlier failure.

Credit requires the same clean commit and worktree, file list, environment (excluding
temporary run paths and shell bookkeeping), Git settings, Python packages and tool
identities, within two hours of the first run's start. Missing tools, requested
screenshots, `PYTEST_ADDOPTS`, interrupted retries or invalid records disable reuse.
`SPINLAB_TEST_ALL_CHUNKS=1` also forces all Python files to run. Success clears
the resume record.

The latest Python failure leaves a local `.build/spinlab-python-failure.json`
with the commit, times, worker count, load, exit codes, available test names and
locations, and timeout or Chrome exit clues. The clues are observations. Check
the original output for the cause and assertion details. A successful retry keeps
this report. Diagnostic failures write `.build/spinlab-python-diagnostic.json` separately.

### Which Mac

The two macOS jobs of `Controls Contract` start on GitHub's Macs: clean machines that run them side by
side and leave Jack's Mac free. Jack's Mac, the self-hosted runner `spinlab-mac`, is the backup
(`scripts/ci_mac.py`):

- **GitHub has no Mac.** When a job of a pull request from this repository has had no machine for eight
  minutes, the `Mac backup` workflow cancels the run and restarts it on Jack's Mac. The cancelled
  attempt shows a failed `Controls Contract` until the restart replaces it. Pushes to main, the daily
  and manual runs and forks never move.
- **On Jack's Mac** the checkout keeps `.build`, the two jobs run one after the other, their heavy steps
  take turns with local full runs under `scripts/test_machine_guard.py`, and the Mac's own Xcode is used,
  not the version pinned for GitHub. A job waits while the Mac is off or asleep. If the Mac goes to
  sleep during a job (a closed lid on battery), GitHub marks it failed with no failing step.
- **"Re-run all jobs"** starts on GitHub's Macs again, unless GitHub had none in the attempt before; only
  the first attempt is moved automatically.
  Cancel a run that is still waiting before re-running it. "Re-run failed jobs" keeps the Mac it had.

### Chrome in the page tests

The page tests start the installed Google Chrome without a window. If Chrome is not allowed to run in the background (System Settings, General, Login Items & Extensions), macOS may ask such a Chrome to quit in the middle of a test, and the test reports `Chrome exited (code 0`. To confirm, look in the system log for `is not allowed to run non-foreground` from `loginwindow` at that moment. Allowing Chrome there is the Mac owner's decision. It is not a page failure, and a longer wait does not help.

### Cloud Test

Without a Mac, build and run tests with `.github/workflows/cloud-test.yml` instead of writing a
temporary workflow: push to a branch named `cloud-test/<task>` with the test selection in
`.cloud-test-filter` (empty: build only; `ALL`: every test; otherwise a `swift test --filter` value),
or dispatch it with the `filter` input. A `cloud-test/<task>` branch runs on Jack's Mac, the
self-hosted runner labelled `spinlab-mac`: its checkout keeps `.build` between runs, so builds are
incremental, and its tests run under `scripts/test_machine_guard.py` like a local full run (one at a
time per Mac, waiting for Game Mode). When the Mac is off, push to `cloud-test-github/<task>` (or
dispatch with `runner: github`) to use a GitHub macOS runner, which reuses main's build cache on a new
branch, saves its own cache even when the build or tests fail, and runs `ALL` in 3 processes; its
queue is GitHub's (5 to 15 minutes, or cancelled after 15 minutes without a runner) and real-data AFM
tests and tests that need local fonts fail there. The workflow runs only in this repository and has no
pull request trigger, so a fork cannot start it. It is a development aid, not a check: it never
replaces the local full run, and its result is not merge evidence.

### Shared machine lock

The suite commands, generated Swift builds and filtered tests, and `python3 scripts/research_e2e.py`
share `scripts/test_machine_guard.py`. For a standalone compile use
`python3 scripts/test_machine_guard.py -- swift build`. Direct Swift commands outside these
entry points do not take the lock.

After pytest selection, `scripts/tests/conftest.py` takes the same lock once if any selected test
belongs to its list of heavy browser files. A mixed selection waits as one unit. Collection alone
and selections of only small tests do not wait. A child of a guarded run inherits its slot so
the full Python suite keeps its parallel workers.

- **One heavy task per Mac account**: an `fcntl.flock` lock (`~/.cache/spinlab/full-test-run.lock`,
  override `SPINLAB_TEST_LOCK_FILE`) serializes concurrent runs across worktrees. The waiter
  prints who holds the lock (PID, worktree, branch, phase); the OS releases the lock automatically
  when the holder exits or dies, so stale metadata never blocks.
- **Game Mode wait**: before starting, the guard checks whether `gamepolicyd` reports
  `Game mode status is now on.` within the last 120 minutes with its last reported game PID still
  alive (not exited). While active it waits and rechecks every 15 s (`SPINLAB_GAME_MODE_POLL_SEC`);
  if detection fails it prints a warning and continues (fail-open). Once a run has started it is not
  killed or paused mid-run; the end line reports the final Game Mode state and load average so
  mid-run game launches are immediately visible.
- **Foreground priority**: child commands launched by the guard run under `nice -n 10` (`SPINLAB_TEST_NICE`, `0` disables)
  without pinning them to efficiency cores. In-process pytest and research checks keep their priority.
- **Machine context**: start and end lines identify the task and local or CI origin, HEAD, load average, Game Mode state, wait times,
  nice level, elapsed time and exit code.
- **Explicit bypass**: set `SPINLAB_SKIP_MACHINE_GUARD=1` (e.g., CI or explicit override) to skip
  the lock and Game Mode wait while still printing start/end machine context.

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

When a failure appears, including one that passes on its own or on a rerun, record
in the PR at that moment the suite and test, failing assertion lines, HEAD,
command and concurrent load, run and test durations; local logs disappear with
their worktree. A failure related to the change, or not shown to be unrelated,
is fixed and re-verified. A proven separate defect that cannot be fixed here gets
one GitHub issue (`bug` or `tech-debt`; reuse an existing one first) with impact,
evidence, next action and trigger, linked from the PR
(AGENTS.md); recording it waives no required acceptance or data, safety or
scientific correctness.

A wall-clock deadline on work that has to return to the main actor measures the
main-actor queue of a full parallel run; budget such waits in main-actor turns
(`MainActorPolling`, enforced by `scripts/check_test_waits.py` in CI).

## Test Selection Rule

Use one verification plan for the task, with four stages. Choose the required
acceptance scope from [Closeout Scope](#closeout-scope) and task-specific
requirements; the order below optimizes execution, not the acceptance standard.
Record checks and evidence in the task or PR under [Default delivery](../../AGENTS.md#default-delivery).

1. **Plan and preflight.** Identify affected behavior, dependencies, existing
   coverage and required environments before running tests; when GUI acceptance
   is required ([which changes](../../scripts/gui_validation/README.md#choosing-the-minimum-sufficient-verification)), preflight the isolated GUI environment up front. Determine and
   register the complete set of required acceptance checks up front
   (including full `swift test` when applicable)—do not speed up by delaying
   registration, omitting checks or relaxing gates. Reuse trustworthy baseline
   evidence for the same effective inputs and environment; do not routinely
   rebuild or run the full unchanged baseline, or compile just to obtain a
   count available from a source inventory. A baseline run is justified when
   needed to distinguish a suspected pre-existing failure, establish necessary
   missing/stale evidence or perform a controlled comparison.

2. **Develop and diagnose.** Run diagnostics directly and keep them separate from final evidence. Use the smallest
   sufficient targeted tests, `swift build`, and local isolated GUI debugging
   iterations; by default, do not push intermediate commits merely to debug
   or start remote CI early. Broaden verification when impact is uncertain or
   risk requires it: earlier direct full runs remain appropriate when needed
   for diagnosis, risk control, real-failure isolation or an explicit
   acceptance criterion (state the reason). Use `swift build` for app-only
   edit/compile iterations (it neither compiles nor runs tests, so it replaces
   no test or acceptance check); when tests immediately follow, build and run
   them directly rather than doing both builds ([measurements](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/test-run-cost-2026-12-04/CI_PERFORMANCE_FOLLOWUP.md)).
   Classify failures before retrying; fix flaky tests rather than hiding
   them behind reruns or weakening assertions. Reuse an isolated build for related
   mutation probes where safe, preserving causal attribution and restoring
   mutations; never run a stale test binary after a failed build or a change
   to its effective inputs.

3. **Stabilize the candidate.** When independent review is required before
   Draft handoff, normally complete it and its necessary fixes after targeted
   verification and before the expensive final acceptance run. Batch justified
   fixes, resolve any necessary `main` sync or version conflicts before
   converging the candidate (without forcing a `main` sync on every edit loop
   or changing merge rules), and decide on discretionary polish now. Do not add
   an independent review gate to tasks that do not require one. A reviewer may
   require further evidence; revalidate material changes and re-review under the
   independent review rules in AGENTS.md. After final verification, do not make a low-value
   optional edit merely to improve wording or polish if it would invalidate
   evidence. Required fixes always take priority.

4. **Verify the committed candidate and hand off.** Finish edits, commit the
   converged candidate, and run final verification on that exact HEAD before
   pushing. When GUI acceptance is required, verify it against the real isolated
   test bundle built from that same exact HEAD (do not pass off an earlier
   debug-build result as final HEAD evidence; valid existing evidence for the
   same effective inputs/HEAD need not be repeated). Execute the registered
   required checks on that exact HEAD—normally one full acceptance run
   via `./scripts/run_full_tests.sh --final` (which wraps `swift test` with the external
   hang-diagnostic watchdog `scripts/swift_test_watchdog.py` without dropping
   tests) when full `swift test` is required—then push;
   use the resulting build for dependent checks when inputs and environment
   match. Never substitute an earlier diagnostic or baseline run for required
   final checks. Reuse registered passes only when recorded for the
   current HEAD and their effective environment and external inputs remain
   valid. Do not repeat a valid check because the agent role changed. A later
   edit/commit (including post-GUI or post-Ready fixes), relevant input change,
   doubtful evidence or genuine failure requires the revalidation mandated by
   AGENTS.md and this strategy—never treat "once" as a hard cap. After pushing a
   Draft PR, read remote CI status once for the exact pushed HEAD; when
   permitted by the task and AGENTS.md, hand off while CI is pending (explicitly marked as
   not final or mergeable) instead of blocking an ordinary Draft handoff with
   `gh pr checks --watch`. Remote-only required proof, known failures,
   Ready/merge gates and other explicit requirements still follow AGENTS.md. Do
   not weaken, omit or silently skip any required check.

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
  (`AFMRealDataAcceptanceTests`,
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
  follow-up in a `tech-debt` GitHub issue with a reconsideration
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

Run `python3 scripts/delivery_checks` on a clean candidate with current
`origin/main` before final verification and again before merge. This
[minimum check list](../../scripts/delivery_checks) uses the committed diff
since the merge base. It prints JSON only. Run each command array directly
from the repository root and run each object's `argv` when `required` is true
or the task requires its ID. Record exits and outputs against `git rev-parse HEAD`.
Check working changes separately before committing. It includes full Swift for product
changes and unknown inputs, and selects named suites for isolated test
changes. Add any further checks required by behavior, indirect dependencies
or the task. The list cannot infer every indirect use or verify external
prerequisites and skipped browser scenarios.

The project exposes `python-suite` and `research-e2e` by ID. Research command,
publication, page and end-to-end harness changes select the isolated two-device
flow automatically. A task that needs this flow for other paths can require
`python3 scripts/research_e2e.py` in its acceptance plan. Its real browser and hidden app
process exercise synthetic data and a local site. This does not complete any
queued native GUI acceptance. The full Python suite uses the active `python3`
interpreter. Explicitly filtered commands and other environments remain separate.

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
  run `python3 scripts/run_python_tests.py --final` (all of `scripts/tests`, up to four files at once) as part of closeout, in addition to the otherwise
  applicable checks. This is a behavior-based scope: shared code, templates,
  scripts and fixtures that affect these flows count. Unrelated desktop image,
  PDF and other exports do not trigger this requirement by themselves.
- Keep private function code out of public PR jobs. In the local full Python
  suite, `scripts/tests/test_mobile_photo_cloud.py` needs Node with `node:sqlite`
  and the sibling `SpinLab-Web-Library` checkout with photo staging. Verify its
  result explicitly for photo changes. The packaged publishing case in
  `scripts/tests/test_web_library_publish_guards.py` requires the installed Mac app.
- For mobile writeback changes, these three browser-based end-to-end tests
  must actually execute and pass:
  - `scripts/tests/test_mobile_browser_e2e.py::test_mobile_phase1_chrome_e2e_and_fault_injection`
  - `scripts/tests/test_mobile_result_e2e.py::test_mobile_phase2_result_chrome_e2e`
  - `scripts/tests/test_mobile_note_e2e.py::test_mobile_phase3_note_chrome_e2e`

  They need a headless browser and the sibling `SpinLab-Web-Library` checkout;
  record that checkout's commit and local changes with the result, since it is
  part of what was tested. Before pytest, ensure the Swift test build is
  current: reuse a successful full `swift test` or other successful test
  build from the same checkout and build configuration for the same HEAD and
  effective inputs, otherwise run
  `swift build --build-tests` first. Their harnesses run Swift tests under
  short timeouts that a fresh build can exceed. A skip or unavailable
  prerequisite in these scenarios blocks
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
- `V515RulesBootstrapperMigrationTests`
- `V5116RecomputeBannerFalsePositiveTests`

### Workbench Main Search

- `V332WorkflowWorkspaceDispatchTests`
- `V537WorkbenchSearchMirrorTests`
- `V537WorkbenchSelectedHitsSnapshotTests`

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
- Use sample IDs and file names shaped like the lab's real ones; do not invent
  sample-ID shapes the user does not use.
- A test must not depend on files outside the repository unless it explicitly
  verifies filesystem access.

## Test files are always deleted

Every test process works in one private temporary folder, `spinlab-tests.<random>`, that is deleted
when the process ends, whether it passed, failed, crashed or was killed. No test has to clean up
after itself, and no test can opt out:

| Tests | Where they enter the folder |
|---|---|
| Swift, however they are started | `Tests/TestFilesBoundary`, when the test bundle loads |
| Python, with pytest or unittest | `scripts/tests/__init__.py` |
| Script tests (`scripts/test_*.sh`) that make temporary files | their first lines, through `scripts/test_files.py` |
| Every run through `scripts/test_machine_guard.py` (all full runs) | the guard, so what the tools around the tests leave is deleted too |
| Research end-to-end test | `scripts/research_e2e.py` (not with `--keep`) |

- **No folder, no tests.** If the folder cannot be set up, or macOS does not use it, the process stops
  before the first test. `TMPDIR` alone is not enough: Apple's own functions ignore it and follow
  `DIRHELPER_USER_DIR_SUFFIX`, which Apple does not document. Apple's `mktemp` follows neither, so
  every shell script gives it a path under `${TMPDIR:-/tmp}`.
- **The deletion is isolated.** `scripts/test_files_reaper.sh` is a process of its own. It gets only the
  folders of the one test process that started it, waits for that process to end, and deletes them. It
  reads no app state and never looks for other folders; it refuses any path that is not a real folder
  with that name, and does not follow links. `scripts/tests/test_test_files.py` proves this with
  neighbouring files, another running test and links.
- **Default app paths** of a test process (`AppInternalPaths.scratchDirectory`) are in that folder, so a
  test never reads or writes the real `Application Support/SpinLab`.
- **Failed parallel Swift logs** stay in `.build/spinlab-test-logs` for final verification and
  `.build/spinlab-diagnostic-logs` for diagnostics until the next full run of the same kind.
  A passing run keeps none unless `SPINLAB_KEEP_TEST_LOGS=1`.

- **One exception by macOS:** when Apple's file-replacing functions made a `TemporaryItems` folder inside,
  no program may delete it. Then the private folder stays with only that in it, at most one per guarded
  run, until macOS empties the temporary folder at the next restart.

Outside this rule: files a test writes to an explicit path elsewhere, and GUI task workspaces, which are
kept between runs on purpose and removed with `scripts/gui_validation/workspace.sh clean <task-id>`.
A `swift test` typed without the guard still leaves about five small `TemporaryDirectory.*` folders of
SwiftPM itself, none of the tests'. Only a power cut or system crash can leave a test folder behind.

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
- Follow [Test Selection Rule](#test-selection-rule) to avoid repeated
  baseline runs, premature final checks, premature Draft pushes and redundant
  builds. Keep GUI debugging local in Stage 2–3 and run final GUI acceptance
  plus registered checks on the same converged exact HEAD in Stage 4
  before pushing; if a GUI fix changes HEAD, invalidate the affected evidence
  and rerun what it requires.
- Read remote CI for a pushed Draft as stage 4 of the Test Selection Rule says;
  wait only where CI is the sole required functional proof or a project/user
  rule requires it. Other independent useful work may proceed in parallel when
  permitted by the task and AGENTS.md, without launching a second builder or bypassing
  required pre-handoff review, Ready or merge gates.
- Retain regression coverage, task acceptance criteria and applicable GUI checks,
  especially data correctness, persistence, transactions, recovery and failure
  visibility. Preserve isolation from real user data.
- Measure the critical path before restructuring shared state, changing module
  boundaries or adding infrastructure. Do not remove expensive tests merely
  to improve timing.
- Follow the workflow and review rules in AGENTS.md. Keep one task record.

The dated baseline and reproduction method are in
[test-run-cost-2026-12-04](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/test-run-cost-2026-12-04/README.md) (Git history).
Technical-debt lifecycle state lives only in `tech-debt` GitHub issues (AGENTS.md, Technical debt governance).
