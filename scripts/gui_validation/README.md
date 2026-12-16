# SpinLab GUI Validation Harness

Isolated macOS GUI validation harness using `cua-driver` in the background against an independent `SpinLabGUITest.app` bundle (`com.spinlab.guitest`). Isolation rules live in [`docs/architecture/ISOLATED_LAUNCH.md`](../../docs/architecture/ISOLATED_LAUNCH.md); agent operational rules live in the shared `spinlab-gui-validation` skill.

## Choosing the Minimum Sufficient Verification

| Change type | Verification method | Notes |
| --- | --- | --- |
| Calculations, parsing, grouping, sorting, persistence model | Deterministic `swift test` | Zero user interference, fastest feedback |
| Plot pixels, figure layout math, sheet geometry | Offline rendering / `CGImage` / `NSHostingView` tests (e.g. `AFMFigureFormatTests`, `AdaptiveSheetGeometryTests`) | Zero user interference, avoids launching the desktop app |
| Existing user flow regression (save/reopen, multi-page, real AppKit layout) | Single-command `run_session.sh` replaying an existing scripted flow | Reuses one session-scoped virtual display across dual launches |
| New visible UI or interaction not covered above | Write a short scripted flow using `// @use-helpers` (`flow_helpers.js`), replay via `run_session.sh` | One run, zero model polling; never use ad-hoc clicks as final evidence |

## Development vs Final Delivery Policy (Avoid Screen Flashing)

`agent_display create` / `remove` calls macOS WindowServer `CGXVirtualDisplayCreate` / `CGXVirtualDisplayDestroy`, which can visibly flash physical monitors on every create/remove cycle. Follow this lifecycle:

- **Development & debugging**: run `python3 scripts/gui_validation/test_harness_offline.py` (mock `cua` runtime, zero virtual displays, zero app launches) to verify phase checks, window-bounds logic, and cleanup guards. Never create/destroy a virtual display per retry.
- **Multiple GUI flows within one task (task-scoped virtual display)**: wrap the task's acceptance command(s) in `session_vd.sh run` so the creator creates **one** virtual display, exports `SPINLAB_GUI_VD_STATE`, and **always** removes it on normal exit, failure, `INT`, or `TERM`. Each independent `run_session.sh` call keeps its own process, fixture, lock, and timeline isolated:
  ```zsh
  ./scripts/gui_validation/session_vd.sh run "$WORK/task_vd.json" --session "spinlab-task" -- \
    ./scripts/gui_validation/run_session.sh --app "$APP" --fixture "$FX" --run-dir "$RUN1" --flow ... --flow2 ...
  ```
- **Final delivery**: batch all genuinely required real-GUI acceptance runs into one task-scoped virtual display lifecycle (`1 create + 1 remove` total), then verify zero leaked displays/processes/locks.
- **Dual-launch flows**: always pass explicit `--phase1 launch1 --phase2 launch2` (defaults in `run_session.sh`); flows must never guess their phase from current data.

## Single-Command Pure-Scripted Suite Replay (`replay.sh` + `verify_replay.py`)

For deterministic regression of mature flows (`area_smoke`, `sample_gallery`, `three_omega_batch_screening`), run `replay.sh` once on the target `SpinLabGUITest.app` (no model polling; works identically with `--mode virtual-display` on the host or `--mode background` inside a guest VM):

```zsh
./scripts/gui_validation/replay.sh \
  --app "$APP" --work-dir "$WORK_DIR" \
  --mode virtual-display --flows all \
  --out "$WORK_DIR/report.json"
```

- **Fail-closed verification (`verify_replay.py`)**: checks `manifest.json`, exit codes, HEAD/bundle identity, per-phase `metrics.jsonl`, `focus.json` (zero preemption), `timeline.jsonl`, virtual-display isolation (when requested), and PNG existence/non-emptiness/IHDR dimensions/SHA-256 (recording `sha256`, `size_bytes`, `width`, `height` in `report.json`). Use `--verify-report <report.json>` to re-verify hashes/sizes/dimensions against files on disk, and `--format-evidence <report.json>` to generate the Markdown screenshot evidence table directly from `report.json` (never hand-copied). Any step failure, assertion failure, missing screenshot, hash mismatch, timeout, signal interruption (`SIGINT`/`SIGTERM`), or app crash produces `"pass": false` and a non-zero exit code.
- **Visual review reuse**: screenshots are written under `<work-dir>/screenshots/<flow>/<phase>/<name>.png` (e.g. `sample_gallery/launch1/gallery.png`, `three_omega_batch_screening/launch1/02_batch_overview_this_import.png`) so independent visual review inspects those captures directly without re-running the suite.

## Single-Command Session Runner (`run_session.sh`)

Runs preflight, production fingerprint, session-scoped virtual display creation (before Launch 1), launch(es), flow(s), fail-closed focus/isolation checks, cleanup, and a unified `timeline.jsonl` summary in one command (zero model polling).

```zsh
# Single launch
./scripts/gui_validation/run_session.sh \
  --app "$APP" --fixture "$FX" --run-dir "$RUN_DIR" \
  --preset 3w --flow scripts/gui_validation/three_omega_units_flow.js \
  --shots "$RUN_DIR/shots" --label 3w-units

# Dual launch (reuses the SAME fixture and SAME virtual display; removes VD only after Launch 2 exits)
./scripts/gui_validation/run_session.sh \
  --app "$APP" --fixture "$FX" --run-dir "$RUN_DIR" \
  --flow scripts/gui_validation/sample_gallery_flow.js \
  --flow2 scripts/gui_validation/sample_gallery_flow.js \
  --shots "$RUN_DIR/shots1" --shots2 "$RUN_DIR/shots2" --label gallery
```

- **Isolation mode**: default `--mode virtual-display` creates one virtual display per session, verifies full 4-edge containment for every on-screen window of the test PID, and refuses to send input if isolation is unverified, `focus_monitor.py` is unhealthy, or a preemption abort file is present. Use `--mode background` only when explicitly testing normal background mode without a virtual display.
- **Pre-launch mapping check**: pass `--require-mappings` to `preflight.sh` or `run_session.sh` when a flow requires `measurement_mappings.json` in the fixture Rules Book; missing or corrupt files fail before the app launches.
- **Shared helpers**: add `// @use-helpers` to new flows to get `SL` (`windows`, `waitFor`, `mainWindow`, `tree`, `shows`, `findById`, `button`, `press`, `pressById`, `shot`) injected by `run_flow.sh`.

## Presets (`prepare_fixture.sh`)

- **Legacy empty fixture** (compatible with existing callers):
  `./scripts/gui_validation/prepare_fixture.sh <fixture-dir>`
- **Library preset** (bundled Rules Book from `Sources/SpinLabApp/config/` + synthetic batch `PN99` / sample `PN99|b|STO|111`):
  `./scripts/gui_validation/prepare_fixture.sh --preset library <fixture-dir>`
- **RT preset** (`library` preset + synthetic PPMS `.dat` measurement & `.spinlab.json` sidecar):
  `./scripts/gui_validation/prepare_fixture.sh --preset rt <fixture-dir>`

- **3w preset** (`library` preset + synthetic PPMS RT curve and eight multi-temperature (10-300 K) Zurich LVM 3ω field sweeps with sidecars, device `0deg`; the Library is already condition-converted so the #407 review sheet stays closed):
  `./scripts/gui_validation/prepare_fixture.sh --preset 3w <fixture-dir>`
  It uses the file layout, not standard Datasets, so the device dimensions are typed in the flow instead of read from a Sample device table.
- **3w-batch preset** (`three_omega_batch_screening_flow.js`): exports `ThreeOmegaBatchOverviewTests` (or reuses `--export-dir <dir>`), replaces `library/batches`, installs `docs/architecture/spinlab/rules/measurement_mappings.default.json` as `measurement_mappings.json`, copies `incoming_batch/`, and rewrites `pending_imports.json` paths to the isolated fixture:
  `./scripts/gui_validation/prepare_fixture.sh --preset 3w-batch [--export-dir <dir>] <fixture-dir>`

Target directories must be empty or non-existent, non-symlink, and outside the repo and real Application Support paths.

## Task-Level Workspace Lifecycle (`workspace.sh`)

Default root: `~/Library/Caches/spinlab-gui-work/<task-id>/` (override via `SPINLAB_GUI_WORK_ROOT`, still subject to symlink/overlap safety checks).

```zsh
WORK=$(./scripts/gui_validation/workspace.sh init pr290 --preset rt)
./scripts/gui_validation/build_test_bundle.sh "$WORK/app" >/dev/null
APP="$WORK/app/SpinLabGUITest.app"

RUN_DIR=$(./scripts/gui_validation/workspace.sh new-run pr290)
./scripts/gui_validation/preflight.sh --preset rt "$APP" "$RUN_DIR/fixture"
./scripts/gui_validation/prod_fingerprint.sh > "$RUN_DIR/prod_before.txt"
./scripts/gui_validation/launch.sh "$APP" "$RUN_DIR/fixture" "$RUN_DIR/run.json"
./scripts/gui_validation/run_flow.sh "$RUN_DIR/run.json" scripts/gui_validation/rt_workflow_flow.js
./scripts/gui_validation/verify_rt_artifacts.sh "$RUN_DIR/fixture"
./scripts/gui_validation/run_flow.sh "$RUN_DIR/run.json" scripts/gui_validation/library_preset_flow.js
./scripts/gui_validation/finish.sh "$RUN_DIR/run.json" "$RUN_DIR/prod_before.txt"
```

- **3ω plot display units** (`3w` preset; screenshots for each claim are written to `SPINLAB_GUI_SHOTS_DIR`, which must exist):
  `mkdir -p "$RUN_DIR/shots"; SPINLAB_GUI_SHOTS_DIR="$RUN_DIR/shots" ./scripts/gui_validation/run_flow.sh "$RUN_DIR/run.json" scripts/gui_validation/three_omega_units_flow.js`
  The flow asserts the default units on the Scaling Law and Temperature Dependence axes, a same-dimension unit change, and a refused wrong-dimension unit, reading every value back from the app.
- **Sample gallery and restart** (`sample_gallery_flow.js`): export a synthetic V2 Library with `SPINLAB_GALLERY_GUI_EXPORT_DIR=<new dir> swift test --filter SampleGalleryTests`. As for the Detail fixture below, replace the `library` preset’s synthetic batches with this export. Run twice with separate screenshot directories, closing and relaunching the same fixture between runs. Require four figures and a new save on the first run, five after restart and AHE on the second Sample on the second run.
- **Library Detail pane fit and move-photo sheet** (`library_detail_fit_flow.js`, screenshots in `SPINLAB_GUI_SHOTS_DIR`): export the two-Batch standard Library with `SPINLAB_DETAIL_GUI_EXPORT_DIR=<new dir> swift test --filter LibraryDetailPaneFitTests`, make a `library` preset fixture, delete its `library/batches`, copy the exported Library over `library/`, then run the flow on a fresh launch.
- **Workbench speed on a real-size V2 Library** (`v2_real_size_rt_flow.js`, `v2_real_size_afm_flow.js`; one fresh launch per flow): export the synthetic Library with `SPINLAB_REAL_SIZE_EXPORT_DIR=<new dir> SPINLAB_REAL_SIZE_TIMING=1 swift test --filter RealSizeWorkbench` (it also prints the headless timings), make a `library` preset fixture, delete its `library/batches`, copy the exported Library over `library/`, then run the flows with `SPINLAB_GUI_SHOTS_DIR` set. Each flow takes one screenshot per second without reading the Accessibility tree (reading it loads the app's main thread and distorts the timing); the first screenshot equal to the last one is the time to result.
- **Reset fixture between runs** (refuses if active lock points to the workspace):
  `./scripts/gui_validation/workspace.sh reset-fixture pr290 --preset rt`
- **Clean up task workspace** (only deletes directories carrying `.spinlab-gui-work-root` with no active lock):
  `./scripts/gui_validation/workspace.sh clean pr290`

## Diagnosing Failures

- **Preflight fails on locked screen**: `preflight.sh` checks `IOConsoleUsers` via `ioreg` before launching Cua or the app (`--check-screen-unlocked` tests this directly). Unlock the macOS session before running GUI validation.
- **Preflight fails on GUI lock**: Another GUI run is active (`cat ~/Library/Caches/spinlab-gui-validation.lock/run`). Confirm with `ps aux | grep SpinLabGUITest` before ever removing the lock manually.
- **Preflight fails on permissions**: Grant Accessibility and Screen Recording to `CuaDriver.app` (`cua-driver permissions status --json`).
- **Selftest exits 78**: Isolated launch refused a path (symlink, missing `.spinlab-isolated-test-root`, or overlap with real settings). Re-run `selftest.sh <app> <fixture>` directly to read the JSON refusal reason.
- **`run_flow.sh` times out waiting for an element**: Check the returned `error` message (`timeout waiting for ...`), inspect the exact `accessibilityIdentifier` in `Sources/SpinLabApp/`, and verify the preset matches the flow (`rt` for `rt_workflow_flow.js`).
- **`finish.sh` fails on production fingerprint**: Do not ignore. Inspect the `diff` output and timestamps against launch time (e.g., concurrent `swift test` runs write `logs/app_events.log`).
