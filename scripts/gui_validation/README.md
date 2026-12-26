# SpinLab GUI Validation Harness

Isolated macOS GUI validation harness using `cua-driver` in the background against an independent `SpinLabGUITest.app` bundle (`com.spinlab.guitest`). Isolation rules live in [`docs/architecture/ISOLATED_LAUNCH.md`](../../docs/architecture/ISOLATED_LAUNCH.md); agent operational rules live in the shared `spinlab-gui-validation` skill.

The test bundle is signed by `scripts/sign_app_bundle.sh`, like the installed app. With the local certificate "SpinLab Local Signing" every build has the same code identity, so macOS keeps an answered permission prompt over rebuilds; without the certificate it asks again after each build. macOS also attributes to the test app what its child processes ask for (the publish scripts, headless Chrome).

## Choosing the Minimum Sufficient Verification

SpinLab is used mainly through AI agents and its interface is kept as a fallback, so a change is verified by command by default. A pull request needs real GUI acceptance only for the last row, the three steps where a mistake is costly (Jack, 2026-12-24). The other screens are replayed together [once per checkup](#replay-of-every-flow-at-each-checkup). When a change fits several rows, each of them applies.

| Change type | Verification method | Notes |
| --- | --- | --- |
| Calculations, parsing, grouping, sorting, persistence model | Deterministic `swift test` | Zero user interference, fastest feedback |
| Plot pixels, figure layout math, sheet geometry | Offline rendering / `CGImage` / `NSHostingView` tests (e.g. `AFMFigureFormatTests`, `AdaptiveSheetGeometryTests`) | Zero user interference, avoids launching the desktop app |
| Behavior an agent command reaches (`--inbox-agent`) | Run the command on an isolated Library with synthetic data ([isolated launch](../../docs/architecture/ISOLATED_LAUNCH.md)) and check its numbers, figures and what it wrote | Proves the behavior, not the button that also triggers it |
| Interface change outside the last row: a control, page, sheet or multi-step interaction, including one that writes data or makes a deletion that can be undone | `swift test` for what the control does and writes, plus offline rendering or geometry tests when layout or shown text changes | No virtual-machine run. State in the PR that it was not clicked in the real app |
| Interface step that (1) gives, widens or revokes the publish authorization or releases a held-back update, (2) adopts a result, or (3) deletes something that cannot be restored | Real GUI acceptance through the queue below: replay an existing flow, or write a short one using `// @use-helpers` (`flow_helpers.js`) | Only when the change touches the step itself: its button, its confirmation, when it is allowed, or what it writes, sends or deletes. Text or a figure added to the same page or sheet belongs to the row above. Zero model polling; never use ad-hoc clicks as final evidence |

## Replay of every flow at each checkup

Every architecture checkup ([AGENTS.md](../../AGENTS.md#architecture-rules), at most one every 2 days) replays all queue flows on current `main`, so the fallback interface stays usable although most PRs no longer run it. The number of the checkup issue stands in for the PR number:

```zsh
python3 scripts/gui_validation/gui_queue.py enqueue --pr <checkup issue> --sha origin/main --flows every
python3 scripts/gui_validation/gui_queue.py run
python3 scripts/gui_validation/gui_queue.py check --pr <checkup issue> --sha <the queued commit> --flows every
```

- The checkup report gives the result per flow. A failed flow ends its task, so queue the flows after it separately with `--flows`. Each failure is classified as product or script and gets an issue.
- When the virtual machine is not available, the report says that the flows did not run, and the checkup may still close. When the previous checkup did not run them either, the report asks Jack to connect the disk.

## Scope of Automated GUI Acceptance (#605, approved by Jack 2026-12-18)

> Automated GUI acceptance checks only the interface SpinLab draws itself: what it shows, its buttons and its states. System windows (open/save panels, permission prompts) are not automated acceptance steps: verify the data behind them from the command line or the settings file, then confirm in the GUI that the result is shown. Any step the task requires to be done through the GUI but that was not verified must be stated as not verified; this is not an exemption.

- Automated GUI acceptance covers what SpinLab draws itself: what it shows, its buttons and its state.
- System windows (Open/Save panels, permission prompts) are not automated acceptance steps. Verify the data behind them from the command line or the settings file, then confirm in the GUI that the result is shown.
- A GUI operation the task asks for that was not verified is listed in the PR as unverified. This is not an exemption.
- Design principle that makes this possible: every setting has a non-GUI entry (command line or settings file), as the archive folders setting has `--inbox-agent archive-folders`. The Inbox's folder drop has one for isolated launches only: `seed_inbox_drop.txt` in the config directory (`inbox_discard` flow; see `ISOLATED_LAUNCH.md`).

## Default execution: Tart guest + local acceptance queue (`scripts/gui_validation/gui_queue.py`)

Real GUI acceptance runs in a disposable Tart guest (2 vCPU / 4 GB, clone of a prepared master image on external storage). The host only compiles. Nothing is created on, or driven from, the host desktop.

```zsh
python3 scripts/gui_validation/gui_queue.py enqueue --pr 542 --sha HEAD     # prints PENDING_ACCEPTANCE (exit 3); works with the disk unplugged
python3 scripts/gui_validation/gui_queue.py run [--wait-busy 600]            # one batch = one VM for every pending task, then shut down + delete the clone + unmount
python3 scripts/gui_validation/gui_queue.py check --pr 542 --sha HEAD       # exit 0 only with valid evidence: this is the GUI acceptance gate
python3 scripts/gui_validation/gui_queue.py status [--pr 542]                # tasks, attempts, superseded_by, failures
python3 scripts/gui_validation/gui_queue.py retry --id <task>                # failed -> pending (same commit only)
python3 scripts/gui_validation/gui_queue.py unblock --pr 542 --flows <flow> --reason "<what changed>"   # lift a stop (controller only)
```

Run `python3 scripts/gui_validation/gui_queue.py check --pr NUMBER --sha HEAD` with the actual PR number. Record the exit status, full commit SHA and evidence links in the acceptance map. A PR that needs GUI acceptance cannot be delivered while this check fails (queued, failed, stale or never queued).

- **State** lives in `~/Library/Caches/spinlab-gui-queue` (override `SPINLAB_GUI_QUEUE_DIR`): one JSON per task, evidence per task, `batch.json` for the running batch. No daemon and no timer: every command runs once and exits.
- **Configuration** is the untracked `config.json` in that folder (machine paths never go in the repo): `bin` (tart binary), `home` (Tart storage folder on the external volume), `image` (sparse image holding it), `master_vm`, `storage_marker` (a path that exists only while the storage is online; the image path works).
- **Task** = PR + exact commit + flows + fingerprints: `source_fp` (app sources), `fixture_fp` (fixture, flows and replay harness; not docs, offline tests or the queue itself), environment (`guest image`, Cua version, Tart version) and `bundle_fp` (hash of the test executable), plus the verifier's `report.json` and a SHA-256 list of every evidence file.
- **Superseding**: enqueueing a new commit of a PR voids that PR's unfinished/failed older tasks; they are never run, also when the new commit is accepted at once by reusing an earlier pass. A passed task stays valid for later commits only while `source_fp`, `fixture_fp`, the environment fingerprint and the evidence files are all unchanged (a docs-only commit does not need a new run); otherwise `check` says STALE.
- **Stop after the same step fails twice**: when a flow of a PR fails at the same step in two finished runs in a row, counted across commits, retries and rewritten flow scripts, the queue stops that flow for the PR: `enqueue` and `retry` exit 4 with `STOPPED`, `check` says `STOPPED`, and `run` never replays it. The step is read from the run's own records (the `waitFor` label in `timeout waiting for <label>`, else the last step the flow recorded). A pass, a failure at another step, or an interrupted run is not a repeat, and a flow that never started (an earlier flow failed) or a failure outside the flows (VM proof, bundle identity) does not count; `status` lists those under `not_counted`. The two failed runs keep their failures and evidence (`status` shows `failed_steps` and `evidence_dir`). What to do next is to change the verification method or report it: other flows of the PR can still be queued with `--flows`, and a GUI operation that stays unverified is listed as unverified in the PR. Only the controller lifts a stop, with `unblock` and a reason; the count starts again after it.
- **Interruption**: a task is finalized (verified on the host by `verify_replay.py` with the guest paths mapped, then hashed) right after it ends, so a crash/unplug/power loss only loses the unfinished tasks. The next `run` removes the leftover clone, unmounts the image, keeps the finished results, and reruns the rest (max 3 attempts).
- **Host load**: no batch starts, and none continues between tasks, while a host full test run (`swift test`, `xctest`, `xcodebuild`, `run_full_tests.sh`) is active: `run` exits 75 (`--wait-busy N` waits up to N seconds).
- **Batch record**: `evidence/batch-<id>/batch_report.json` (program-measured build/boot/test time, memory-free minimum, swap before/after/delta, host display change, frontmost-app changes, leftover VM processes/clone/mount) next to the sampler CSV.
- **Never a silent fallback**: if the storage or Tart is unavailable the tasks stay queued; nothing falls back to the host.

### Host execution needs Jack's explicit authorization

The lowest-level entry points (`replay.sh`, `run_session.sh`, `launch.sh`, `session_vd.sh create`) call `gui_val_require_guest_or_host_auth` first: they run only inside a Tart guest (hypervisor flag set) or when `SPINLAB_HOST_GUI_AUTH_FILE` (or `replay.sh --host-auth FILE`) names a regular non-symlink file inside `~/.config/spinlab/` owned by the current user (`0600`/`0400`) with JSON `authorized_by == "Jack"`, non-empty `reason`, and ISO date/timestamp `granted_at`; every use is appended to `<record>.uses.log`. Otherwise they exit 77 before any display, app or Cua call. Direct calls, rework rounds and retries all go through the same guard. Agents never create the record.

## Development vs Final Delivery Policy (Avoid Screen Flashing)

On the host (only with the authorization above), `agent_display create` / `remove` calls macOS WindowServer `CGXVirtualDisplayCreate` / `CGXVirtualDisplayDestroy`, which can visibly flash physical monitors on every create/remove cycle. Follow this lifecycle:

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
- **How a saved 3ω result came about** (queue flow `three_omega_sample_result`): the fixture is the V2 Library that `resultWithoutChoosingRT` exports with `SPINLAB_3W_RESULT_GUI_EXPORT_DIR=<new dir>`. The flow writes α and β from the Workbench, types a number over α in the Library and reads the line under each value; the verifier also checks what `sample.json` holds.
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
- **A flow waits on a system file or folder picker**: the Open/Save panel (`NSOpenPanel`) is not SpinLab's window, and background Accessibility cannot browse it (Cmd+Shift+G does not open its go-to sheet). A flow that has to drive it fails at that step, and the queue stops it after the second such failure. Reach the same saved data through the app's own non-GUI entry, as `archive_folders_settings_flow.js` does with `--inbox-agent archive-folders`, and check in the GUI that the result is shown; the picker step itself stays unverified and is listed as such.
- **`finish.sh` fails on production fingerprint**: Do not ignore. Inspect the `diff` output and timestamps against launch time (e.g., concurrent `swift test` runs write `logs/app_events.log`).
