# Test and build run cost: measurements of 2026-12-04

A dated record. Numbers describe the stated commit and machine; they are not a
current guarantee. Most items were measured **once**.

## Method

- Local machine: Mac, 8 cores, 16 GB, macOS 27.2.1, Swift 6.4.2. CI used Swift 6.3.3.
- Source: `git archive` of commit `bf4027ba` (`main` at `c5bf65d1` plus docs only,
  **before** PR #265 merged) into a temporary directory. Experimental edits were
  made only in that copy.
- `data/measure.sh <dir>` ran the steps one after another (`<dir>/src` holds the
  copy). Each step waited until no other SwiftPM build or test process was seen
  for 30 s, and recorded wall time and load average (`data/results.txt`).
- Load average stayed above the core count for many steps (residue of earlier
  builds and other sessions). The cold build ended while another session's tests
  were running.
- Probes added to the copy: timing around `RulesGlobalStateGate` (wait and hold
  per test case), and stage timing inside the V571 "bulk existing count" test.
- Extra runs after the script: the V571 test alone (`--filter
  itemCountDoesNotScaleWithExistingBulk`), and a full run with `--skip
  "itemCountDoesNotScaleWithExistingBulk|AFMRobustPlaneRealDataComparisonTests|AFMRealDataAcceptanceTests|guardAcceptsRealTree"`.
- `data/analyze.py <logs>` and `data/analyze_gate.py <logs> <src>` produced the
  summaries. The full logs (about 12 MB) are not committed.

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

Times are process wall time; the test framework's own figures are slightly lower
(`data/run-summaries-and-failures.txt`).

### Slow tests

- Serial run: test durations sum to 327.6 s; the 10 slowest are 156.7 s, the 50
  slowest 245.5 s; 62 tests take over 1 s (259 s together).
- V571 "Growing the bulk existing count does not grow plan.items": 53 s alone.
  Building the 300-row workbook fixture took 50.8 s (50 rows: 1.5 s). Parsing,
  dossier and planning together took under 1 s.
- Next largest: AFM real-data comparison (28 s) and acceptance (19 s) suites,
  which read real files on this machine; the AST guard on the real tree (16 s);
  Controls Surface layout suites.
- In parallel runs a test's reported duration includes waiting, so only the
  serial figures describe a test's own cost.

### Rules global-state gate

456 gated test cases in 45 suite types. Total time the gate was held in a
parallel run: 151.8 s, about the length of the whole run (151.9 s). Longest wait
132 s, mean wait 62.6 s. The same suites sum to 48.4 s in the serial run. Several
holders (for example V761 fileSampleKey, 0.017 s serially) held it for tens of
seconds. Data: `data/rules-gate.tsv`.

### Intermittent failures (before PR #265)

Both unmodified parallel runs failed. Run 1: one single-writer lease failure.
Run 2: seven issues, including lease failures in `Task12AssignmentGuardTests` and
failures in `V223AppEnvironmentIntegrationTests` ("importing files projects into
repository-backed app state"). The gate-probe run, the serial run and the
reduced run passed.

### Compile hotspots

Twelve locations exceeded 500 ms of type checking; one is in app code
(`LibraryWorkspaceLifecycle.swift:225`, about 3.0 s). The rest are tests.

## CI observations

| Run | Kind | Layout/registry test step | Note |
|---|---|---|---|
| 47193553817 | scheduled, no cache | about 688 s | |
| 47271880845 | push to `main` | about 316 s | |
| 47283729602 | pull request #260 | about 548 s | build 332.9 s, 179 tests 196.4 s |

In run 47283729602 the job took about 11 min 36 s: guard self-test about 60 s,
guard scan about 39 s. The SwiftPM cache was restored from an earlier commit, yet
all 650 app source files appear in the compile log. Step timings and a log
excerpt are in `data/`.

The scan of the real source tree runs three times in that job: at the end of the
self-test script, as its own step, and inside the test filter
(`ControlsContractRegistryTests`).

A docs-only pull request runs the same macOS job. `Controls Contract` is a
required status check on `main`, so the job must still report a result.

## Not verified

- That CI rebuilds everything because checkout changes file timestamps. Locally,
  changing only timestamps did force a large rebuild; CI was not tested.
- That gate holders are waiting for the main actor, occupied by long layout
  tests. The timings fit this, but it was not observed directly.
- How much a full parallel run would shorten from any single change. The reduced
  run (132 s against 155 to 171 s) removed four groups at once, was run once, and
  is not a proposal to drop them.
- Whether PR #265 covers the `V223AppEnvironmentIntegrationTests` failure.
- Run-to-run variance for the single measurements, locally and on CI.
