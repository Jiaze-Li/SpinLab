# Test and build run cost: measurements of 2026-12-04

A dated baseline, not a current performance guarantee. Most items were measured
**once**, before #265 and #266. Keep the decision-relevant summary here; this
is not a task tracker.

## Method

- Local machine: Mac, 8 cores, 16 GB, macOS 27.2.1, Swift 6.4.2. CI used Swift 6.3.3.
- Source: `git archive` of commit `bf4027ba` (`main` at `c5bf65d1` plus docs only,
  **before** PR #265 merged) into a temporary directory. Experimental edits were
  made only in that copy.
- Steps ran sequentially, recording elapsed process time, return code and load
  average before/after. Before each step, the script waited until no other
  SwiftPM build or test process was seen at three 10 s intervals.
- Load average stayed above the core count for many steps (residue of earlier
  builds and other sessions). The cold build ended while another session's tests
  were running.
- Probes added to the copy: timing around `RulesGlobalStateGate` (wait and hold
  per test case), and stage timing inside the V571 "bulk existing count" test.
- Extra runs after the script: the V571 test alone (`--filter
  itemCountDoesNotScaleWithExistingBulk`), and a full run with `--skip
  "itemCountDoesNotScaleWithExistingBulk|AFMRobustPlaneRealDataComparisonTests|AFMRealDataAcceptanceTests|guardAcceptsRealTree"`.
- For reproduction: use `swift build --build-tests` (cold, unchanged,
  timestamp-only, single-file edits), then `swift test --skip-build` for test-only
  runs, adding `--no-parallel` for serial comparison. The timestamp probe
  touched all Swift files under Sources/Tests; the edits appended an empty
  private function, one test file and one app file. Copy `.build` into a second
  source copy for the relocation probe. Compile hotspots used 500 ms frontend
  warnings for function bodies and expressions. Gate probes timed acquisition
  and release with `ContinuousClock`.
- The exact experimental scripts and extracted timing tables are in the
  [pre-trim commit](https://github.com/Jiaze-Li/SpinLab/tree/d30a4c26f444dc9089414df02be432fb98f13a6d/docs/architecture/test-run-cost-2026-12-04/data).
  They are not maintained artifacts in the main tree. The complete logs (~12 MB)
  were never committed.

## Results (local)

| Step | Seconds |
|---|---|
| Cold `swift build --build-tests` (competing test run at the end) | 157.8 |
| Rebuild, nothing changed | 2.1 |
| Rebuild after `touch` on every Swift file (content unchanged) | 110.2 |
| Rebuild after adding one empty private function to one test file | 29.9 |
| Same for one app source file | 87.3 |
| Copy `.build` to a second directory (`cp -Rc`) | 2.5 |
| Build in that second directory | 125.2 |
| Full tests, parallel, run 1 (4264 tests, 1 issue) | 155.5 |
| Full tests, parallel, run 2 (7 issues) | 170.9 |
| Full tests, parallel, gate probe (passed) | 157.0 |
| Full tests, serial `--no-parallel` (passed) | 330.0 |
| Full tests, parallel, four heavy test groups skipped (4258 tests, passed) | 132 |
| Controls Contract test filter (179 tests) | 47.6 |
| `check_controls_contract.sh` | 16.6 |
| `test_controls_contract.sh` | 30.1 |

Times are process wall time; framework execution times were 152.109, 167.506,
151.885 and 326.827 s for the two normal, gate-probed and serial full runs;
128.995 s for the reduced run and 46.083 s for the Controls filter.

### Slow tests

- Serial run: test durations sum to 327.6 s; the 10 slowest are 156.7 s, the 50
  slowest 245.5 s; 62 tests take over 1 s (259 s together).
- V571 "Growing the bulk existing count does not grow plan.items": 53 s alone.
  Building the 300-row workbook fixture took 50.8 s (50 rows: 1.5 s). Parsing,
  dossier and planning together took under 1 s.
- Next largest: AFM real-data comparison (28 s) and acceptance (19 s) suites,
  which read real files on this machine; the AST guard on the real tree (16 s);
  Controls Surface layout suites.
- In parallel runs a test's reported duration includes waiting, so the
  serial figures are a better approximation of execution cost, not pure CPU time.

### Rules global-state gate

456 gated test cases in 45 suite types. Total time the gate was held in a
parallel run: 151.8 s, about the length of the whole run (151.9 s). Longest wait
132 s, mean wait 62.6 s. The same suites sum to 48.4 s in the serial run. Several
holders (for example V761 fileSampleKey, 0.017 s serially) held it for tens of
seconds (V761 first two holders: 43.10 s and 23.52 s).

### Intermittent failures (before PR #265)

Both unmodified parallel runs failed. Run 1: one single-writer lease failure.
Run 2: four lease-related issues in `Task12AssignmentGuardTests` (expected
stale value, changed definition or unknown definition; got `libraryChanged`)
and three issues in `V223AppEnvironmentIntegrationTests` ("importing files
projects into repository-backed app state", including incorrect pending-import
counts in app state and persisted state). The gate-probe run, serial run and
reduced run passed. #265 subsequently addressed the known shared-lease issue;
it does not establish that all intermittent failures are gone.

### Compile hotspots

Twelve locations exceeded 500 ms of type checking; one is in app code
(`LibraryWorkspaceLifecycle.swift:225`, about 3.0 s). The rest are tests.

## CI observations

| Run | Kind | Layout/registry test step | Note |
|---|---|---|---|
| [47193553817](https://github.com/Jiaze-Li/SpinLab/actions/runs/47193553817) | scheduled, no cache | about 688 s | |
| [47271880845](https://github.com/Jiaze-Li/SpinLab/actions/runs/47271880845) | push to `main` | about 316 s | |
| [47283729602](https://github.com/Jiaze-Li/SpinLab/actions/runs/47283729602) | pull request #260 | about 548 s | build 332.9 s, 179 tests 196.4 s |

In run 47283729602 the job took about 11 min 36 s: guard self-test about 60 s,
guard scan about 39 s. The SwiftPM cache was restored from an earlier commit, yet
all 650 app source files appear in the compile log. See the [job log](https://github.com/Jiaze-Li/SpinLab/actions/runs/47283729602/job/144875258983).

The scan of the real source tree runs three times in that job: at the end of the
self-test script, as its own step, and inside the test filter
(`ControlsContractRegistryTests`).

At the baseline, a docs-only pull request ran the same macOS job. `Controls Contract` is a
required status check on `main`, so the job must still report a result.

## Not verified

- That CI rebuilds everything because checkout changes file timestamps. Locally,
  changing only timestamps did force a large rebuild; CI was not tested in this
  baseline. See #266 for the subsequent cache experiment.
- That gate holders are waiting for the main actor, occupied by long layout
  tests. The timings fit this, but it was not observed directly.
- How much a full parallel run would shorten from any single change. The reduced
  run (132 s against 155 to 171 s) removed four groups at once, was run once, and
  is not a proposal to drop them.
- Whether PR #265 covers the `V223AppEnvironmentIntegrationTests` failure.
- Run-to-run variance for the single measurements, locally and on CI.

## End-to-end task baseline (#260)

Earlier session-log estimates for the ~70 min Task 11 P2a task (a different
revision with 4,295 tests in 482 suites; a warm full run took about 150 s):

| Command category | Approx. minutes |
|---|---:|
| Full tests (8 on branch, 2 on unchanged main) | 28 |
| Compilation and targeted tests during editing | 15 |
| Other work (reading, writing, review, GUI and delivery) | 27 |

The 43/70 ratio is cumulative command time divided by elapsed time, not a
measured blocking fraction; commands sometimes overlapped other work.
Approximately 13 min of the 43 min related to intermittent lease failures,
including baseline reproduction and delivery reruns. Do not count it twice.
Reducing full runs from 10 to 2–3 could avoid 17.5–20 min of test execution at
150 s/run before replacement checks and overlap; that is not a measured
end-to-end saving.

## Implications

- Prioritize the known flaky tests (#265) and avoid redundant validation.
- #266 separately addresses workbook fixture generation, timestamp-aware CI
  cache restoration and duplicate scans/docs-only CI. Its PR records the
  follow-up measurements; those are not mixed into this baseline.
- Copying build output to a new directory saved little in this experiment.
  `--filter` limits execution, not the compilation of the single test target
  and its application dependency. Defer target splitting pending evidence.
- Measure Rules gate/main-actor interaction and real-task blocking time before
  changing concurrency architecture. Keep the real-data and regression tests.
- The long-term policy is in [Testing Strategy](../TESTING_STRATEGY.md).
- End-to-end critical-path audit (#280, #283, #285, reusing #260/#272) and prioritized optimization roadmap (2026-12-05): [Delivery Performance Roadmap](DELIVERY_PERFORMANCE_ROADMAP.md).
