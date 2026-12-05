# SpinLab End-to-End Delivery Performance Audit & Optimization Roadmap

Date: 2026-12-05 (Singapore, UTC+8). Starting `main`: `c9371de1`.
Scoped and converged by Jack (PR [#287](https://github.com/Jiaze-Li/SpinLab/pull/287), [brief](../DELIVERY_PERFORMANCE_AUDIT_BRIEF.md)).
Dated research & roadmap decision document; not a live guarantee, merge gate, or new task tracker.

## Executive Summary

- **Primary finding:** On feature/GUI tasks like [#280](https://github.com/Jiaze-Li/SpinLab/pull/280) (~91 min net execution from authorization to Draft handoff), **~30–38% of net critical-path time** went to repeated full-suite `delivery.js check` / `swift test` runs during active bugfix loops, multi-round GUI fixture/locator friction, and synchronous `gh pr checks --watch` waiting before Draft handoff—not to Swift build backend or PRBot review latency.
- **Small / non-GUI tasks are already fast:** [#283](https://github.com/Jiaze-Li/SpinLab/pull/283) (mobile/Web fix) completed PR creation to merge in **40.2 min** (PRBot Round 1 `READY` in **3.5 min**); [#285](https://github.com/Jiaze-Li/SpinLab/pull/285) (test cleanup) completed PR creation to merge in **19.7 min** (PRBot Round 1 `READY` in **6.7 min**).
- **Recommended minimal roadmap (2 prioritized directions, 1 deferred, 1 not worth optimizing):**
  1. **Priority 1 — Validation Scheduling & Check Lifecycle:** Strictly separate Stage 2–3 direct diagnostics (`swift build` / `swift test --filter`) from Stage 4 `delivery.js check` (full `swift test`), and forbid synchronous CI waiting (`gh pr checks --watch`) before Draft handoff. Standalone net saving on GUI/feature PRs: **~15–22 min** (~16–24% of `#280` net time), zero code/maintenance cost.
  2. **Priority 2 — GUI Harness & Reusable Workflow Fixtures:** Extend `scripts/gui_validation/` with preset workflow fixtures (Rules Book + synthetic sample/mapping), stable `accessibilityIdentifier` hooks, explicit state waiting, and scratch-dir lifecycle cleanup. Standalone net saving on GUI PRs: **~8–14 min** (~9–15% of `#280` net time), by cutting 4 GUI rounds down to 1–2.
  - **Combined P1 + P2 net critical-path saving (deduplicated):** **~19–29 min (~21–32% of `#280` 91 min net)**, accounting for **~4–7 min overlap** (fewer GUI rounds also eliminate GUI-triggered `delivery.js check` / `--filter` reruns that P1 already removes).
  3. **Defer — Test/Build Architecture (target splitting, `RulesGlobalStateGate` refactor):** Re-evaluate only if single full `swift test` exceeds ~4 min or closeout becomes >30% of net task time after Priority 1 lands.
  4. **Do Not Optimize — Delivery & PRBot Review Loop:** PRBot Round 1 `READY` takes 3.5–6.7 min on clean PRs; not a bottleneck.

---

## 1. Real-Task Measurements & Critical Paths

### Evidence Integrity & Limitations

| Label | Meaning in this report |
|---|---|
| **Verified** | Directly observed in GitHub PR/commit/CI timestamps, repository files, or deduplicated local Claude Code session tool-call timestamps. |
| **Estimated** | Derived from interval unions, owner-reported pause boundaries, or cross-session alignment where exact sub-step boundaries overlap. |
| **Unknown** | Missing local agent session logs (e.g., `#283`, `#285` local command logs not present in local Claude/Codex stores) or unlogged thinking/idle gaps. |

### 1.1 Focus Case: PR #280 (`implementation/task11-p2b-rt-semantic-workflow`)

- **Scope & Strategy:** Large feature + GUI workflow PR (40 files, +1,871 / -278), executed after `#277` 4-stage `TESTING_STRATEGY.md` and `CI_PERFORMANCE_FOLLOWUP.md` rules were active.
- **Wall-time structure (Verified from GitHub + deduplicated Claude session logs):**
  - Pre-auth evaluation (`07:44Z..08:19Z` / `15:44..16:19 SGT`): ~35 min (2 read-only evaluation rounds before Jack authorized start at `08:19:09Z`, HEAD `86083880`).
  - **Authorized window (`08:19:09Z..12:02:25Z` / `16:19..20:02 SGT`): 223.3 min total wall time** (matches owner-reported 224 min).
    - Phase 1 (`08:19Z..08:38Z`): **~19 min** active work (merge `main`, shared layout & RT mapping + targeted tests).
    - Quota pause (`08:38Z..10:54Z`): **~136 min** non-execution pause (owner-reported 133 min; excluded from net execution).
    - Phase 2 (`10:54Z..12:02Z`): **~68 min** net execution to Draft acceptance handoff (HEAD `4184e79f`).
    - Total net execution wall time (Phase 1 + Phase 2): **~87–91 min** (Estimated; aligns with owner-reported 91 min).
  - Post-handoff fix (`12:06Z..12:18Z`, `f2194cda`): **~12.2 min** (harmonic DAT refusal + full `swift test` 153.7s).

#### Deduplicated Command Breakdown in Authorized Window (`08:19:09Z..12:02:25Z`)

Cross-checked against `blocked_time.py` (which reported **52.7 min foreground / 56.0 min all-bg** union across 35 matched commands, 24–25% of total wall time, **~61% of 91 min net execution**). Deduplicating forked/resumed session logs yields **58.08 min** union across all non-trivial shell commands:

| Category | Calls | Union (min) | Share of 91m net | Notes & Trigger Assessment |
|---|---:|---:|---:|---|
| Filtered tests (`swift test --filter`) | 21 | 20.71 | 22.8% | Mostly legitimate Stage 2 diagnostics, though ~3–5 min overlapped with GUI debug loops. |
| `delivery.js check` (incl. full `swift test`) | 6 | 16.30 | 17.9% | **High waste:** Triggered repeatedly on intermediate commits (`b6dbc3d8`, `61103131`, `6048ec9f`, `4184e79f`) before GUI converged. |
| Full `swift test` + `gh pr` watch | 2 | 14.05 | 15.4% | **11:06Z** (6.2m) pre-GUI full run + **11:54Z** (7.8m: full `swift test` ~2.5m + synchronous `gh pr checks --watch` ~5.3m before Draft handoff). |
| GUI harness / Cua (`gui_validation` / `cua-driver`) | 38 | 5.93 | 6.5% | Direct CLI execution time; actual wall time across 4 GUI rounds (setup, fixture failure, script writing, inspect, fix) was **~19 min** (Estimated/Owner). |
| `swift build` / `build_desktop_app.sh` | 10 | 1.93 | 2.1% | Low direct share; `build_test_bundle.sh` rebuilds were absorbed inside `filtered_test`/`gui` blocks. |
| Other shell / `deliver` CLI / git | 110 | 1.74 | 1.9% | Lightweight git/inspection commands. |

**Key `#280` critical-path inefficiencies & checkpoints (Verified):**
1. **6 full-scale test/check cycles before handoff:** `11:06Z` (pre-GUI full test), `11:21Z` (`delivery.js check`), `11:27Z` (`delivery.js check`), `11:38Z` (`delivery.js check`), `11:47Z` (`delivery.js check` after `main` merge), `11:54Z` (full `swift test` + CI watch). Only **1** final exact-HEAD `delivery.js check` was required by Stage 4.
2. **4 GUI rounds (~19 min wall time), lifecycle & state waiting:** Round 1 failed immediately because `prepare_fixture.sh` creates an empty `config/` with no Rules Book (`11:18Z`); Round 2 uncovered two pure logic/mapping bugs (`"Unknown: rt"` case mismatch and empty-path dataset dedup); Round 3–4 re-verified fixes and post-`main`-merge HEAD `4184e79f`. Existing `launch.sh`/`finish.sh` enforce single-controller locking, pid/start-time binding, plist cleanup, and fail-closed `prod_fingerprint.sh`, and `#280` removed its temp scratch dir at `12:02:23Z`; however, `finish.sh` leaves caller scratch-dir recycling to ad-hoc shell commands, and `cua-driver` flows lack built-in UI-state waiting (`accessibilityIdentifier` polling).
3. **Main merge, version conflict (`4184e79f`), and version-check cost:** `#280` bumped `AppVersion.swift` (`v6.20.0` -> `v6.21.0`) at `11:06Z`; `#283` merged `v6.20.1` into `main` at `11:37Z`, causing a merge conflict in `AppVersion.swift` at `11:47Z` (`4184e79f`). Resolving the conflict (`11:47:09..11:47:13Z`) and running `check_version_bump.sh` (`11:26:04Z`) took only seconds—the real cost (~6.5 min) was that changing HEAD triggered another `delivery.js check` (`4.3m`) + GUI Round 4 (`2.2m`).
4. **Synchronous CI wait before Draft (`11:54Z..12:02Z`):** ~5.3 min spent watching `Controls Contract Guard` before posting the Draft handoff comment, despite `TESTING_STRATEGY.md` permitting asynchronous CI during Draft.

### 1.2 Supplementary Cases: PR #283, PR #285 & PR #277 Context

Per Jack's converged scope (2026-12-05), `#280` is the primary deep-dive while `#283` and `#285` provide post-`#277` non-GUI comparison cases. [#277](https://github.com/Jiaze-Li/SpinLab/pull/277) (`f3da24cd`, `06:01:04Z..07:02:03Z`, **61.0 min** PR lifetime, 32 files, +535 / -452) established the 4-stage `TESTING_STRATEGY.md` rules, repaired false-pass tests, and added AFM real-data skips; its local session breakdown was not re-forensically reconstructed under the converged timebox. Local agent session logs for `#283` and `#285` were not present in local Claude/Codex stores (**Unknown** internal command breakdown); GitHub PR, commit, CI, and PRBot timestamps are **Verified**:

| Metric | PR #283 (`fix/mobile-new-sample-persistence`, HEAD `b1f8e764`) | PR #285 (`maintenance/test-suite-cleanup-b3`, HEAD `e403acb1`) |
|---|---|---|
| Scope & acceptance | Mobile/Web fix; 6 files (+1,124 / -42); targeted Swift + pytest/e2e | Test cleanup B3; 8 files (+33 / -657); affected Registry/script checks |
| Brief -> PR created | `10:57:03Z` -> `10:57:13Z` | `11:23:44Z` -> `11:23:54Z` |
| Implementation -> Last commit | `11:13:52Z` -> `11:26:11Z` (12.3 min) | `11:33:13Z` (**9.3 min** from PR create) |
| Last commit -> PRBot `READY` | `11:26:11Z` -> `11:29:43Z` (**3.5 min**, R1/1 att) | `11:33:13Z` -> `11:39:53Z` (**6.7 min**, R1/1 att) |
| PRBot `READY` -> Merged | `11:29:43Z` -> `11:37:24Z` (7.7 min) | `11:39:53Z` -> `11:43:24Z` (3.5 min) |
| **Total PR lifetime** | **40.2 min** | **19.7 min** |

### 1.3 Reused Baseline Cases: PR #260 & PR #272

Reused directly from [2026-12-04 Baseline](README.md) and [Compile Follow-up](CI_PERFORMANCE_FOLLOWUP.md) (no redundant re-measurement):
- **#260 (~70 min elapsed):** 10 full `swift test` runs (28 min, 8 on branch + 2 on `main`), ~13 min lost to intermittent lease failures (fixed in `#265`), ~15 min build/targeted tests.
- **#272 (Compile/CI follow-up):** Proved CI fallback cache + `native` vs `swiftbuild` backend is **not** the primary bottleneck; editing 1 app file (adding a top-level private function) triggers ~67–71s `swift build --build-tests`; full `swift test` is ~150–160s (`RulesGlobalStateGate` held 151.8s across 456 cases; V571 300-row workbook fixture ~53s).

---

## 2. Root-Cause Classification

| Category | Observed Mechanism | Evidence |
|---|---|---|
| **Rule-Design Defect** | `deliver` §4 forbids pushing before `delivery.js check` passes, and `TESTING_STRATEGY.md` Stage 4 places full `swift test` in `check`. Pushing intermediate candidates for GUI/CI forces repeated 3–4.5 min `delivery.js check` runs. | `#280`: 6 `delivery.js check` calls (16.3m union). |
| **Rule-Design / Harness Gap** | `ISOLATED_LAUNCH.md` & `prepare_fixture.sh` enforce fail-closed isolation but provide only an empty directory. Every GUI PR must hand-build Rules Book, sample fixtures, `synthetic_mappings`, and Cua scripts. | `#280`: `11:18Z` Rules fixture failure + 4 GUI rounds (~19m). |
| **Execution Defect** | Running full `swift test` before GUI (`11:06Z`), running `delivery.js check` before GUI converged, and blocking ~5.3 min on `gh pr checks --watch` before Draft handoff (`11:54Z..12:02Z`). | `#280` log timestamps vs `TESTING_STRATEGY.md` §Test efficiency. |
| **Technical Architecture Bottleneck** | Single `SpinLabApp`/`SpinLabAppTests` target fan-out (~67–71s incremental test build on signature/top-level edits) and ~150–160s full `swift test` floor. | `#260`/`#272` measurements; only hurts when multiplied by 4–6× reruns. |

---

## 3. Global Roadmap Comparison Matrix

| Direction | Root Cause Addressed | Est. Net Critical-Path Saving | Task Coverage | Dependencies | Impl / Maint Cost | Safety & Data Risk | Decision |
|---|---|---|---|---|---|---|---|
| **1. Validation Scheduling & Check Lifecycle** | Premature `delivery.js check`, pre-GUI full runs, synchronous Draft CI wait | **~15–22 min** standalone (~16–24% of `#280` net); ~2–5m on small PRs | All PRs | In-repo `TESTING_STRATEGY.md` (:298–301) alignment (Option A); or external `agent-delivery` change if pre-check push is desired (Option B) | **Very Low** (Option A: no new scripts/gates) | **None** (exact-HEAD full `swift test` still runs once at Stage 4) | **Prioritize (P1)** |
| **2. GUI Harness & Reusable Workflow Fixtures** | Empty `prepare_fixture.sh`, missing Rules/sample presets, brittle AX locators, ad-hoc temp cleanup & state waits | **~8–14 min** standalone (~9–15% of `#280` net; **~19–29 min / ~21–32% combined P1+P2** after ~4–7m overlap) | GUI-heavy feature/UI PRs | `scripts/gui_validation/` + SwiftUI `accessibilityIdentifier`s on touched controls | **Low–Med** (no general UI framework) | **Low** (keeps `ISOLATED_LAUNCH.md` & `prod_fingerprint.sh` intact) | **Prioritize (P2)** |
| **3. Test / Build Architecture** (target split, `RulesGlobalStateGate`, V571 fixture) | ~67s incremental test build, ~150s full `swift test` floor | **~1–3 min** per PR once P1 removes 4–6× reruns | Swift PRs | SwiftPM target boundaries / `RulesGlobalStateTrait` | **High** (module/concurrency refactor, regression risk) | **Medium** (concurrency/isolation regressions) | **Defer** (reconsider if single full `swift test` > 4 min) |
| **4. Delivery & PRBot Review Loop** | Ready -> PRBot `READY` -> Merge | **< 1–2 min** (already 3.5–6.7 min in `#283`/`#285`) | All PRs | External `agent-delivery` / PRBot | N/A | **High** if gates weakened | **Do Not Optimize** |

### Prioritized Minimal Route

1. **Priority 1 (Do First — Eliminate Rule Conflict, Option A):**
   - **Owner-approved execution order (Jack, 2026-12-05):** Revise `docs/architecture/TESTING_STRATEGY.md` lines 298–301 (*"push the Draft head once its required local checks pass, so remote CI runs while GUI acceptance runs against that same HEAD"*), which in practice conflicts with `deliver` §4 (*"Never push before final check passes"*) + Stage 4 full `swift test`:
     1. **Develop & converge candidate:** edit code, targeted `swift test --filter` / `swift build`, local GUI debugging, fix issues (keep local—no intermediate push, no `delivery.js check`).
     2. **Final acceptance:** commit final candidate, run full `delivery.js check` once on exact HEAD.
     3. **Push Draft PR:** push exact HEAD so remote CI runs asynchronously; do not run `gh pr checks --watch` unless the task has remote-only required proof (read CI once after push and label pending items `CI pending, not final or mergeable` per `deliver` `guide ops §3`).
     4. **Human acceptance -> PRBot Review:** preserve existing safety and merge gates.
   - **Deferred (`agent-delivery`):** Time/frequency heuristic guardrails in `delivery.js check` (Option B) are **not** adopted—they cannot reliably distinguish necessary vs unnecessary reruns and add heuristic state to generic Deliver. If repeated full checks persist after A + P2, revisit `deliver` only from **diagnostic vs delivery-acceptance command semantics**, not time thresholds.
   - **Stop/rollback condition:** If skipping pre-GUI full `swift test` causes >1 post-GUI regression cycle on 2 consecutive feature PRs, restore a targeted pre-GUI integration filter (not full `swift test`).
2. **Priority 2 (Do Second — GUI Harness Presets):**
   - Add preset fixture seeding to `scripts/gui_validation/prepare_fixture.sh` (e.g., bundled Rules Book + minimal synthetic samples/mappings per workflow) and a single-command preflight (`selftest` + permissions + lock check).
   - Add stable `accessibilityIdentifier`s on primary Workbench/Library navigation & action controls as workflows are touched, avoiding ad-hoc pixel/title hunting.
   - **Stop/rollback condition:** Keep strictly inside `scripts/gui_validation/`; do not build a general UI test runner or relax `prod_fingerprint.sh`.
3. **Explicitly Deferred / Not Done:**
   - Swift module/target splitting and `RulesGlobalStateGate` refactoring remain deferred until single-run closeout cost exceeds ~4 min or >30% of net task time after P1+P2.
   - PRBot / Deliver review loop requires no changes.

---

## 4. Before / After Evaluation & Owner Decision (Jack, 2026-12-05)

- **Owner Decision (Jack, 2026-12-05):**
  - **Implement:** **A** (eliminate the `TESTING_STRATEGY.md` vs `deliver` §4 rule conflict via the 4-step execution order above) + **P2** (`scripts/gui_validation/` preset fixtures, preflight, and control `accessibilityIdentifier`s).
  - **Defer:** Heuristic `deliver` guardrails (Option B — revisit only via command semantics if A + P2 fail to curb repeated checks) and **P3** (test/module architecture refactor).
  - **No-op:** **P4** (Deliver/PRBot review loop).
- **Before/After Evaluation Method:** Track the next **2–3 GUI-heavy feature PRs** and **2 non-GUI PRs** using the same `blocked_time.py` + GitHub PR timestamp method:
  - Record: (a) net execution wall time (auth -> Draft handoff, excluding quota/owner pauses), (b) count of full `swift test` / `delivery.js check` runs per PR (target: **1** at final acceptance), (c) GUI round count (target: **1–2**), (d) post-merge/post-Draft escaped defects (must not increase).
