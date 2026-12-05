# Compile performance follow-up (local and CI)

Date: 2026-12-05 (Singapore). Dated measurements and decisions, not a current
performance guarantee or a task tracker. Extends the
[Testing Strategy](../TESTING_STRATEGY.md) and the
[2026-12-04 baseline](README.md).

## Scope and owner decisions

The task started as a remote CI latency investigation prompted by
[PR #272](https://github.com/Jiaze-Li/SpinLab/pull/272). The owner widened it to
compile performance shared by local work and CI, without widening the
implementation:

| Direction | Decision |
|---|---|
| `swift build` as the compile check while editing | Adopt; never replaces targeted tests or full closeout |
| Remote CI in parallel with GUI acceptance | Adopt |
| Test-module compile bottleneck | Investigate with temporary-directory prototypes (time box 1-2 h) |
| Switching the build backend | Drop: no measured gain |
| Further CI cache tuning | Drop: no evidence of gain |
| Large module restructuring | Not now; separate task and decision if justified |

Both "Drop" rows rest on local measurements with Swift 6.4.2; neither was tested
on CI. The original brief's history study of about 20 PRs (median and p90), its
before/after results on changed-code PRs, its rollback plan and its research
target of about 5 minutes median remote CI were **not done**: the owner narrowed
the work to decision experiments. They are not claimed as met.

The blocked-time target (below 20% of task elapsed time) stays, but is not a
merge gate for this work. It has not been shown that the adopted practices reach it.

Unchanged: required check names and semantics, guard self-tests, real-tree
scans, test coverage, local closeout rules, the scheduled no-build-cache run,
isolation from real Library and Rules Book data. No product, package, workflow
or cache change is made here.

## CI starting point (PR #272)

- [Controls Contract job](https://github.com/Jiaze-Li/SpinLab/actions/runs/47369603766/job/145168609780):
  queued 5 min 04 s (job creation to start), ran 9 min 16 s.
- Fallback cache restored (about 357 MB), timestamps restored for 1400/1426
  files; the build still took 404.38 s with 1072 compile-log entries (622 app,
  450 test). The 126 selected tests ran in 19.0 s.
- Queue delay across 32 recent successful Controls Contract runs was bimodal:
  27 started in 2-7 s, 5 waited about 5 or 10 minutes, including jobs that then
  ran for seconds. Cause not established.
- Repository caches totalled about 10.4 billion bytes, around the default 10 GB
  quota. No inspected run missed its cache because of this.

## Local results

Mac, 8 cores, Swift 6.4.2 (CI used 6.3.3). All experiments ran in clones under a
temporary directory. Base `7c9f6345` (the revision of the restored CI cache),
changed revision `9bbcf080` (the tested merge commit of #272). Load varied
between sessions; compare numbers only within a table.

### The cache and the build backend are not the main cause

- The deprecated `native` backend (the one CI used) reproduced exactly 622 app +
  450 test compile entries locally, both building in place and after a CI-like
  fresh checkout with restored cache and timestamps.
- Default `swiftbuild` backend against `native`, rebuilding the #272 change,
  alternating, two rounds at load 15-19: 103.7 s and 104.8 s against 98.4 s and
  99.7 s.
- With `swiftbuild`, a freshly checked-out unchanged revision with restored
  cache and timestamps rebuilt in 2 s.
- **Measurement trap:** counting rewritten object files under `swiftbuild`
  showed only 27-28 app and 18 test objects, which wrongly looked far more
  incremental. About 570-580 app and 253 test dependency files were rewritten.
  Compare wall time.

### Edit-rebuild cost (`swiftbuild`, two rounds, machine initially idle)

| Edit in one app file | `swift build` | `swift build --build-tests` | `swift test --filter` (one suite) |
|---|---|---|---|
| Change inside a private function body | 11.8-12.9 s | 13.1-14.0 s | 17.5-18.5 s |
| Add a private top-level function | 14.0-18.6 s | 66.6-70.7 s | 73.7-74.4 s |

`swift build` is not free when tests follow at once: running it and then
`swift build --build-tests` after a new declaration took 18.6 + 71.6 s and
14.0 + 73.7 s, against 66.6-70.7 s for building tests directly. It saves time
only across edit-compile iterations that do not go on to build tests.

### Why a new declaration costs about a minute more

Compiler statistics (`-stats-output-dir`) from instrumented builds: one body
edit and two new-declaration edits. The temporary raw files are not kept.

- Body edit: the app's `.swiftmodule` was byte-identical and no test-module
  compiler process started.
- New private function: the `.swiftmodule` changed, and the test module was
  processed again. In the first run, primary source lines across its compile
  processes summed to 117,324, which is the whole test tree (the app side
  compiled 35,002 lines).
- Test compile processes summed to 334-375 s of process wall time across 8
  cores (including the reproduction run below); module emission took 38-43 s in one process, in parallel with them.
- In the first run's test compile processes, type checking took 245 s of the
  summed time (expressions 150 s, declarations 89 s; timers nest).

Inference, not verified: `@testable import` makes every test file depend on the
whole app module file, so any change to it invalidates all of them. The driver's
own invalidation reason was not captured. How much Swift Testing macros
(4,322 `@Test`, 13,030 `#expect`) contribute to type checking was not measured.

## Prototype: a second, small test target

Three self-contained test files moved to a new target `ProbeTests` in the
temporary clone.

| Route after adding a private app function | Time |
|---|---|
| One test target, `swift test --filter` (load 16-20) | 81.3 s, 78.0 s |
| Two test targets, `swift test --filter` (load 23-28) | 79.8 s, 79.6 s (one earlier outlier 105.8 s) |
| Two targets, `swift build --product ProbeTests` | 18.6-19.8 s |
| ... then `swift test --skip-build --filter` | 1.4-1.5 s |

- A second target alone gives nothing: `swift test` builds every test target.
- Building only the small product, then running without building, took about
  21 s. The closest comparison is the 78-81 s filtered `swift test` above (higher
  load); the idle baseline in the earlier table was about 74 s.
- The cost is deferred, not removed: the next ordinary
  `swift build --build-tests` still took 65.3 s to catch up the large target.
- A deliberately failing assertion on new app code
  failed through this route and passed after the fix, with both `--product` and
  `--target`.
- **Stale-binary trap:** when the small target failed to compile,
  `swift test --skip-build` still reported 15 passing tests, run from the old
  `SpinLabAppTests` bundle built before the files were moved. Any wrapper must stop on build failure and must not let the filter
  match tests in a target it did not rebuild.
- Real groups are not free to move: `Tests/SpinLabAppTests/Assets` (21 files,
  about 6,500 lines) does not compile alone because it uses `V2Fixture` and
  `LibraryWriteLeaseTests` defined elsewhere. Shared test support would have to
  be extracted first. 47 test files use the shared Rules helpers.

Not verified: a full `swift test` with two targets (including process-level
global state and write leases), CI behaviour with two targets, Swift 6.3.3,
which test group would repay a split, and end-to-end effect on a real task.

## Recommendation (needs a separate decision)

There is a real opportunity: a pilot that moves one actively edited test group,
with its shared support, into its own target and adds a safe build-then-run
script. Before adopting it, require: unchanged total test count, passing full
`swift test`, unchanged CI selection, no stale-binary path, and a before/after
measurement on a real task that includes the deferred catch-up build. Stop if extracting the shared support turns into
broad restructuring. Nothing is implemented here.

## Session timing context

Foreground command time in local Claude Code SpinLab sessions over the 14 days
before 2026-12-05 (Codex excluded, overlaps not removed, so not a blocked-time
fraction): remote CI or review waits 226 min, full `swift test` 105 min,
filtered tests 63 min, registered delivery checks 49 min, `swift build` 44 min,
app build/install 19 min. The analysis script is not kept, so these figures are
context only and cannot be reproduced from this repository.

## Reproduction

The commands delete and recreate every tracked file, so they run only in a new
throwaway clone. Wait for other builds and record load. Run the whole block in
one `bash` shell.

It was run end to end once on 2026-12-05: both native routes compiled 622 app +
450 test entries (104.3 s in place, 106.7 s CI-like, 1400/1426 timestamps
restored); the filtered test took 92.7 s after the new declaration and 29.2 s
after the body edit (load about 12 at the end, so slower than the table above);
the prototype route took 19.9 s + 1.5 s.

```bash
set -e
BASE=7c9f634527c2847a6846c5ebe76074b5778a6434
CHANGED=9bbcf08099b7b2037983de013a7031c9212a4231
WORK=$(mktemp -d)
git clone https://github.com/Jiaze-Li/SpinLab.git "$WORK/repo"
cd "$WORK/repo"
git fetch origin $BASE $CHANGED
git show $CHANGED:scripts/ci_source_mtimes.py > "$WORK/mtimes.py"
B="--build-system native"          # set B="" for the default swiftbuild backend

# Base build, with source timestamps recorded in .build, then snapshot it
git checkout -q $BASE && mkdir -p .build && python3 -I "$WORK/mtimes.py"
swift build $B --build-tests
cp -Rcp .build "$WORK/snapshot"

# In-place incremental build of the change
git checkout -q $CHANGED && time swift build $B --build-tests

# CI-like: restored cache, every tracked file recreated, timestamps put back
rm -rf .build && cp -Rcp "$WORK/snapshot" .build
git ls-files -z | xargs -0 rm -f && git checkout -q -f $CHANGED -- .
python3 -I "$WORK/mtimes.py" && time swift build $B --build-tests

# Edit probes, default backend (build once first)
swift build --build-tests
F=Sources/SpinLabApp/Library/Assets/LibraryAssetModels.swift
printf '\nprivate func _probe() { _ = 0 }\n' >> $F          # new declaration
time swift test --filter ControlsRestoreTests
sed -i '' 's/_probe() { _ = 0 }/_probe() { _ = 1 }/' $F     # body-only edit
time swift test --filter ControlsRestoreTests

# Compiler statistics: changing flags forces one full rebuild, so empty the
# directory afterwards, make one edit, and build again with the same flags
mkdir "$WORK/stats"
S="-Xswiftc -stats-output-dir -Xswiftc $WORK/stats"
swift build --build-tests $S && rm -f "$WORK"/stats/*
printf '\nprivate func _probeStats() {}\n' >> $F
swift build --build-tests $S    # JSON per compiler process: time.*, AST.NumSourceLines

# Prototype: second test target
mkdir Tests/ProbeTests
for n in DecodedPlotImageCacheTests PowerLawFitModuleTests EnvelopeBackgroundSlopeTests; do
  mv Tests/SpinLabAppTests/$n.swift Tests/ProbeTests/
done
python3 -I - <<'PY'
s = open('Package.swift').read()
marker = '        .testTarget(\n            name: "SpinLabAppTests",'
probe = '        .testTarget(name: "ProbeTests", dependencies: ["SpinLabApp"], path: "Tests/ProbeTests"),\n'
assert marker in s
open('Package.swift', 'w').write(s.replace(marker, probe + marker))
PY
swift build --build-tests
printf '\nprivate func _probeSplit() {}\n' >> $F
time swift build --product ProbeTests && time swift test --skip-build --filter EnvelopeBackgroundSlope
```
