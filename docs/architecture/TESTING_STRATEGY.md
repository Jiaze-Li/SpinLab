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

[Test Selection Rule](#test-selection-rule) says when each of these runs.

| Where | What runs |
|---|---|
| Full run (`./scripts/run_full_tests.sh --final`), on Jack's Mac or a GitHub Mac ([Full run on a GitHub Mac](#full-run-on-a-github-mac)) | Every `swift test` suite, including real-file tests, source-inspection tests, the Controls Contract tests, `MeasurementTableFormatFreezeTests` and the rule suites. It skips only `ControlsContractGuardTests`, which re-runs a script GitHub runs. It runs the tests in several test processes at once (`scripts/run_tests_in_parallel.py`; every test once, and it fails if fewer tests ran than `swift test list` lists) and prints the build time and the test time. The slowest group starts first. After a failed run it does not repeat everything ([Rerun after a failure](#rerun-after-a-failure)). |
| macOS job of `Controls Contract` (see [Which Mac](#which-mac)) | Controls Contract AST guard and its self-test, and the unused-code guard (Periphery) and its self-test. On a pull request it starts when the PR is Ready, on the first free Mac. It is skipped when `scripts/ci_needs_build.sh` finds only documentation or the automatic version number changed; the required check then passes without a Mac. After a merge into main and daily it also runs `ControlsSurfaceLayoutTests`, which enforces architecture rule 4b. |
| The same macOS job, daily and by hand only | `ResearchContractGoldenTests`, which compares the Research Contract v1 output of a fixed synthetic example with `Tests/SpinLabAppTests/TestData/ResearchContract/research-contract-v1.json`; the Swift watchdog tests (live macOS `sample`); D1 notes migration (synthetic SQLite and a built SpinLabApp). Before a merge the golden runs in the full run, and `scripts/delivery_checks` selects the other two when their scripts change. Docs Guard checks that the Web Library's research-topic fixture uses no field that golden lacks (`scripts/tests/test_research_contract_fixture.py`). |
| Python suite on GitHub, Linux (`.github/workflows/python-suite.yml`, job `python-suite`) | Every test of `scripts/tests` that does not need a Mac, with Chrome and Node, on the pull request merged with main: once with GitHub's Python and once with the version of Jack's Mac. It starts for each push to a Ready pull request for which `scripts/delivery_checks` requires `python-suite`, and by hand: `gh workflow run python-suite.yml --ref <branch>`. |
| Python suite on Jack's Mac (`python3 scripts/run_python_tests.py --final`) | The tests in `MAC_ONLY` and `ALSO_ON_MAC` of that script that a changed file calls for: the phone page tests for phone changes, and two others for the script they test. It first asks for GitHub's result for the same commit and stops without a pass. When the change calls for none, that pass is the result and no Mac is needed. The tests that run Swift in the checkout take turns, because SwiftPM lets only one command at a time use `.build`. |
| GitHub, Linux | The check that table-format records are never rewritten (first job of `Controls Contract`), and the Architecture, Docs, UI Rules, Plot Style, Version, Rules Book (`Run Rule Drift Guard`) and checkup guards, each with its self-test. Docs Guard uses pytest for Web Library export, publishing, headless Chrome persistence, parallel test scheduling, the machine guard and the 3ω disposition list. |

To test several pull requests at once, merge their branches into one temporary branch and do one
full run on it: one build and one test run instead of one per pull request. Each PR's review must have
passed first; the temporary branch has no PR of its own, so name them in `--without-review`.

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

A failed Python run is repeated whole: the Mac's part is short, and GitHub's part costs no Mac time. The
latest failure on the Mac leaves a local `.build/spinlab-python-failure.json` with the commit, times,
worker count, load, exit codes, available test names and locations, and timeout or Chrome exit clues.
The clues are observations. Check the original output for the cause and assertion details. Record a
file that failed and then passes on the same commit as
[Failure Classification](#failure-classification-before-editing) requires. Other runs write
`.build/spinlab-python-diagnostic.json` separately.

### Which Mac

A Ready pull request of this repository asks for its `Controls Contract` checks on a GitHub Mac and on
Jack's Mac, the self-hosted runner `spinlab-mac`, at the same time (`scripts/ci_mac.py`):

- **The first free Mac does the work,** and the job waiting for the other one is cancelled. Jack's Mac counts as
  free once no local full run or other heavy task holds it and no game runs. When both come at once, GitHub's does it.
- **What you see.** The given-up job, and with it the run, is listed as cancelled. The required check
  `Controls Contract` is the result.
- **GitHub gives up** a job that had no Mac for 15 minutes. After that only Jack's Mac is left, and the job
  waits while it is off or asleep. If it goes to sleep during a job (a closed lid on battery), GitHub marks it
  failed with no failing step.
- **On Jack's Mac** the checkout keeps `.build`, the heavy steps take turns with local full runs under
  `scripts/test_machine_guard.py`, and the Mac's own Xcode is used, not the version pinned for GitHub.
- **The daily run and a run by hand** ask both Macs in the same way, and one Mac does all their checks. The daily run
  starts without an old build on either Mac.
- **Only a GitHub Mac** runs the checks of pushes to main and of forks. A push that got none shows as failed with no
  step run; the next daily run checks the same rules.
- **To repeat a run** use "Re-run all jobs", which asks for both Macs again. Cancel a run that is still waiting first.
  "Re-run failed jobs" also starts the given-up job again and waits for it.

### Chrome in the page tests

The page tests start the installed Google Chrome without a window. If Chrome is not allowed to run in the background (System Settings, General, Login Items & Extensions), macOS may ask such a Chrome to quit in the middle of a test, and the test reports `Chrome exited (code 0`. To confirm, look in the system log for `is not allowed to run non-foreground` from `loginwindow` at that moment. Allowing Chrome there is the Mac owner's decision. It is not a page failure, and a longer wait does not help.

### Full run on a GitHub Mac

`./scripts/run_full_tests.sh --final` can run the same suite on a GitHub Mac (`scripts/cloud_full_run.py`): it
dispatches Cloud Test with `ALL` on the pull request's branch, for exactly the pushed HEAD, and waits. Its
pass is merge evidence like a local full run. If the command is cut off, start it again: it goes on with the
run of that commit, or reports its result.

- **On Jack's Mac.** When the Mac is free the run starts there at once. While another task holds it, or a game
  runs, the command waits in GitHub's queue as well. The first Mac that is free does the run, and the other
  place is given up. Without GitHub it only waits for the Mac.
- **In a session without Swift.** GitHub's Mac first. With no GitHub Mac within eight minutes the run moves to
  Jack's Mac.
- **Tests that need Jack's Mac.** Those that read his real AFM files carry `.onJacksMac("why")`
  (`Tests/SpinLabAppTests/Support/JacksMacTrait.swift`). A change to AFM code (`MAC_AREAS` in
  `scripts/cloud_full_run.py`) therefore runs only on his Mac. For any other change they are not required: a
  GitHub Mac names them as not run, and every full run on his Mac includes them. Any other skipped test fails
  the run at GitHub, unless its reason names the `SPINLAB_` setting that turns it on.
- **A new `.onJacksMac` test** is a last resort: first try a synthetic input. Its file and the code it checks
  must match `MAC_AREAS`.

### Python tests on Jack's Mac

A session elsewhere needs no session on Jack's Mac for the Python tests that only his Mac can run. The job
`python-suite-mac` of Cloud Test runs them there:

- **After a full Swift run** that GitHub started on his Mac, in the same folder, when a changed file calls for them.
- **Alone, after a build,** when `python3 scripts/run_python_tests.py --final` finds no such run for the commit. It
  starts one, waits, and reports the result. If the command is cut off, start it again.
- **Private output.** These tests read the private web checkout, named by `SPINLAB_PRIVATE_WEB_CHECKOUT` in the
  workflow. They start only by hand or through these commands, never from a pull request, and the token can only
  read. The public log says only `passed` or `failed`. The details of a failure stay in
  `~/.cache/spinlab/python-suite-mac/<commit>.log` on his Mac for 14 days.

### Cloud Test

Without a Mac, build and run tests with `.github/workflows/cloud-test.yml` instead of writing a
temporary workflow: push to a branch named `cloud-test/<task>` with the test selection in
`.cloud-test-filter` (empty: build only; `ALL`: every test; otherwise a `swift test --filter` value),
or dispatch it with the `filter` input. It runs on a GitHub Mac, which reuses main's build cache on a new
branch, saves its own cache even when the build or tests fail, and runs `ALL` in 3 processes. GitHub
cancels a run that has had no Mac for 15 minutes. For Jack's Mac, the self-hosted runner labelled
`spinlab-mac`, push to `cloud-test-mac/<task>` or dispatch with `runner: mac`: its checkout keeps
`.build` between runs, and its build and tests run under `scripts/test_machine_guard.py` like a local
full run (one at a time per Mac, waiting for Game Mode). The workflow runs only in this repository and has
no pull request trigger, so a fork cannot start it. A run you start yourself is a development aid, not
merge evidence; the full run before a merge goes through `--final`, which first checks the review.

A push of Swift changes to a `claude/**` branch starts its build alone, without tests, on a GitHub Mac
(`.github/workflows/cloud-compile.yml`), so a compile error shows on the commit while the pull
request is still a Draft. Pushes from Jack's Mac are left out: those sessions compile there.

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
- **SwiftPM's own lock on `.build`**: `swift build` and `swift test` in one worktree wait for each other,
  and `swift test` keeps the lock until its tests end. The groups of a full run therefore start the test
  programs directly (`test_programs` in `scripts/run_tests_in_parallel.py`), or one `swift test` at a time when
  this Xcode lacks them. In `scripts/swift_test_watchdog.py` a wait for this lock counts as neither idle nor
  running time while the process holding it uses the CPU. If that process hangs, the run ends with
  `swiftpm_lock_holder_idle` and names it.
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

### The record of a failed Swift test

Read it before you run anything again: a failure that comes and goes may not show its cause a second time.

- **Where.** The failed run prints it: `[tests] record:` lines of a full run, `[test-record]` lines of a filtered
  one, in the terminal or the job log at GitHub. Every run on Jack's Mac also keeps it there, in
  `~/.cache/spinlab/test-failures`, one text file per failed test (the newest 200), also when its worktree is gone.
- **What.** The whole message, then what was unusual at that moment, then what was looked at and was normal: how
  long work waited for a thread (shared background queue, Swift tasks, main thread), text fields that macOS gave
  another height than they ask for, layouts that still moved after the test measured them, a changed screen, a
  sleeping Mac or a process that stood still, the load, and the tests that ended just before.
- **How to read it.** Each unusual line is a lead, not a verdict. When nothing was unusual, suspect the change under test.
- **What it cannot show.** Two tests that disturb each other through shared state (only the neighbours are named),
  the disk or the network, a crash (macOS writes its own report), and a hang (`scripts/swift_test_watchdog.py`
  samples it). When a cause turns out to be one that no line names, add the fact that would have shown it.
- **A new layout test** gets the suite trait `.layoutNotes` and calls `LayoutNotes.measured` where it reads the
  layout. `ControlsSurfaceHost` calls it already.
- **Privacy.** The job log is public. In a run on Jack's Mac it leaves out the message of a test that reads his real
  files; the file on his Mac has it.

`scripts/test_failure_record.py` writes it. The test process measures itself with
`Tests/TestFilesBoundary/TestNotes.c` and `Tests/SpinLabAppTests/Support/LayoutNotes.swift`.

### What to write down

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

This section is the only place that says when a check runs. Other documents point here.

**Quick checks come first and the full suites come last, once.** A change after a full run makes that
run worthless, so everything that can still ask for a change comes before it.

| Step | What runs | What does not run |
| --- | --- | --- |
| 1. Develop (Draft) | The smallest targeted tests: `./scripts/run_full_tests.sh --filter <suite>`, `python3 -m pytest <file>`, `swift build` | Full suites, GitHub's Mac check |
| 2. Before Ready | The quick part of `python3 scripts/delivery_checks`: every required command except the full suites, `scripts/research_e2e.py` and queued GUI acceptance. Also `./scripts/check_controls_contract.sh` when app code changed | The slow checks named on the left |
| 3. Ready | The review bot, GitHub's Mac check and, when required, GitHub's part of the Python suite. Fix every finding, repeat step 2 for what changed, push the fixes together | Full suites |
| 4. Review `READY` for the HEAD | The slow required checks, once, on that exact commit: `./scripts/run_full_tests.sh --final`, and when required the Python suite (`python3 scripts/run_python_tests.py --final`), `python3 scripts/research_e2e.py` and GUI acceptance | |
| 5. Merge | Nothing new. The [merge gate](../../AGENTS.md#default-delivery) reads the results of steps 2 to 4 | |

- **The program holds the order.** `--final` asks GitHub and stops before the build unless this commit is
  the HEAD of an open, Ready PR whose latest review result is `READY`. It also stops on uncommitted
  changes or a conflict with the local `origin/main`, and when HEAD moves while it waits or runs. A newer
  `main` that merges cleanly needs no sync. When no review result can exist (GitHub or the bot is down,
  or a temporary branch for several PRs), use `--final --without-review "<why>"` and record the reason
  in the PR. It does not open the way for a Draft or a review that asks for changes. For Python it runs
  the whole suite on this machine, because GitHub's result is missing too.
- **When a slow check fails,** classify it ([below](#failure-classification-before-editing)). An unchanged
  commit reruns only what has not passed ([Rerun after a failure](#rerun-after-a-failure)). A fix goes
  back to step 2: targeted tests, push, review, then the slow checks on the new commit.
- **A full run during development** is only for a problem that targeted tests cannot show:
  `--diagnostic --reason "what needs the full run"`. It is never evidence for a merge. Do not run the
  unchanged baseline as a routine.
- **Plan at the start, run in order.** List the complete required set up front from
  [Closeout Scope](#closeout-scope) and the task, including the slow checks and the environment they
  need. Postponing a check never removes it: a missing or stale required result blocks the merge.
- **Evidence belongs to one commit.** Any later commit needs the slow checks again, so make optional
  edits before step 4 or not at all. A valid result for the same commit, inputs and environment is not
  repeated, also not because another agent took over. Results of steps 1 and 2 go into the PR
  description before Ready; results of step 4 go into the acceptance map, so the description under
  review does not change.
- **Do not wait idly.** GitHub's Mac check and the slow local checks may run at the same time. Do not
  push commits merely to debug.
- **Builds.** `swift build` neither compiles nor runs tests, so use it for app-only edits; when tests
  follow at once, build and run them directly ([measurements](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/test-run-cost-2026-12-04/CI_PERFORMANCE_FOLLOWUP.md)).
  Never run a stale test binary after a failed build or a change to its inputs.
- **Signature of the installed app.** `./scripts/check_required_actions.sh` stops an app branch in step 2 when something
  wrote into the installed app and broke its signature, because the fix may belong in the change under review.
- **GUI acceptance**, when [required](../../scripts/gui_validation/README.md#choosing-the-minimum-sufficient-verification),
  uses the isolated test bundle built from the commit of step 4. Check that its environment is available
  at the start.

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
  (`AFMRealDataAcceptanceTests` and `AFMRealFileSmokeTests`) are optional by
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
`origin/main` before Ready and again before merge. [Test Selection Rule](#test-selection-rule) says
which of its commands run at which step. This [minimum check list](../../scripts/delivery_checks) uses the committed diff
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
| Scripts that no Swift test uses, such as build, packaging or install scripts | Related script tests and applicable real build / install acceptance; full `swift test` not required, and the PR description says so |
| Test code or test support only | Affected tests; full `swift test` for shared fixtures, test isolation, the global harness, or unclear impact |
| Swift app behavior, scientific algorithms, data persistence, cross-module logic, dependencies or package definition, or unclear impact | Applicable targeted tests and full `swift test` |

- Classify by effect, not file extension: a change to Swift inputs, resources,
  rules, dependencies, toolchain, environment or test behavior (including through
  a generating script) is judged by what it affects.
- A version bump does not raise the scope: ignore the version-string change in
  `AppVersion.swift` when choosing the row. The version check and applicable
  build / install acceptance still apply.
- `scripts/delivery_checks` decides whether a script is used: a full run is required when Swift code names
  the script, or when a script that Swift code reaches names or imports it. It also stays required for the
  programs that run the Swift tests, for non-code files in `scripts/`, and for anything unknown. When only
  unused scripts changed, put the line from `python3 scripts/delivery_checks --note` into the PR
  description; Docs Guard fails without it.
- Some Swift tests and app code read non-Swift files (design documents,
  resources, scripts). Before skipping the full run, search `Tests/` and
  `Sources/` for the changed file names and paths, and run the tests that depend
  on any real use found. The search is only an investigation aid: it cannot find
  every indirect dependency (assembled paths, directory scans, scripts calling
  scripts). If the impact is still unclear, widen verification, up to the full run.

### Python and standalone checks

- The scripts must work with the Python version of Jack's Mac, which is older than GitHub's. On every pull request
  Docs Guard compiles all scripts with that version and runs the tests of the test runner and the machine guard
  with it. The workflows `docs-guard.yml` and `python-suite.yml` name the version: change both when his Mac's
  Python changes.
- Changes affecting Web Library behavior, mobile writeback (phone note, result
  or operation flows), or static Web Library export (including
  `scripts/export_static_library.py` and `scripts/web_library_export/`) must
  run the Python suite (all of `scripts/tests`) as part of closeout, in addition to the otherwise
  applicable checks. This is a behavior-based scope: shared code, templates,
  scripts and fixtures that affect these flows count. Unrelated desktop image,
  PDF and other exports do not trigger this requirement by themselves.
- The suite is split in `scripts/run_python_tests.py`. GitHub runs every test that is not in its
  `MAC_ONLY` or `ELSEWHERE` list. `MAC_ONLY` and `ALSO_ON_MAC` name, with a reason, the tests that Jack's Mac
  runs, and the changed files that call for each. `ELSEWHERE` names the tests that a GitHub Mac runs in another
  job. A new test runs on GitHub unless it is added to a list with a reason. In both parts a skipped test, or
  a listed name that no longer exists, fails the run, so no test can drop out unnoticed. `--final` passes only
  when GitHub's part passed for the same commit, and it can run anywhere when no changed file calls for the Mac.
- Keep private function code out of public PR jobs. In the Mac's part,
  `scripts/tests/test_mobile_photo_cloud.py` needs Node with `node:sqlite`
  and the `SpinLab-Web-Library` checkout with photo staging next to the main checkout (a Git worktree
  uses the one of its main checkout). Verify its
  result explicitly for photo changes.
- For mobile writeback changes, these three browser-based end-to-end tests
  must actually execute and pass:
  - `scripts/tests/test_mobile_browser_e2e.py::test_mobile_phase1_chrome_e2e_and_fault_injection`
  - `scripts/tests/test_mobile_result_e2e.py::test_mobile_phase2_result_chrome_e2e`
  - `scripts/tests/test_mobile_note_e2e.py::test_mobile_phase3_note_chrome_e2e`

  They need a headless browser and the sibling `SpinLab-Web-Library` checkout;
  record that checkout's commit and local changes with the result, since it is
  part of what was tested. `scripts/run_python_tests.py --final` builds first by itself.
  Before a direct pytest, ensure the Swift test build is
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
- Follow the order in [Test Selection Rule](#test-selection-rule).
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
