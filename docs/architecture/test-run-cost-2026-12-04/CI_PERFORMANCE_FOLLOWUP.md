# CI performance follow-up — PR #272 evidence

Date: 2026-12-05 (Singapore). Investigation brief; no product, CI or acceptance behavior is changed by this document.

## Objective and scope

Extend the existing [Testing Strategy](../TESTING_STRATEGY.md) and [dated baseline](README.md), not a second delivery policy or debt tracker. The goal is to reduce the time a real SpinLab task is blocked by CI, without reducing assurance. The owner authorized opening a separate Draft PR for this investigation and optimization; implementation choices remain subject to the findings and review.

PR #266 already introduced timestamp-aware SwiftPM caching, removed duplicate scans, and skipped expensive work for docs-only PRs. Do not redo those changes. PR #272 is independent and must not be modified by this work.

## Observed baseline

- [PR #272](https://github.com/Jiaze-Li/SpinLab/pull/272), head `8788c757c0d4a1374c6f3533d0b4301d138d855b`, tested merge commit `9bbcf08099b7b2037983de013a7031c9212a4231`.
- [Controls Contract job 145168609780](https://github.com/Jiaze-Li/SpinLab/actions/runs/47369603766/job/145168609780), hosted macOS ARM64, 2026-12-04 UTC.
- [Rule Drift job](https://github.com/Jiaze-Li/SpinLab/actions/runs/47369603552/job/145168608201) started at 15:52:26; Controls Contract started at 15:57:27, ended at 16:06:39. About five minutes of relative start delay plus 9m13s of job execution. Actual queued duration must be recovered from Actions metadata; relative job-start delay is only a proxy.
- Restored fallback build cache (~357 MB), then restored timestamps of 1400/1426 tracked files. This does not establish effective reuse of compiled outputs.
- Guard self-test: ~31 s; real-tree scan: ~38 s.
- SwiftPM build: 404.38 s; 1072 compile-log entries, not necessarily 1072 distinct files. Actual selected Swift Testing execution: 126 tests / 11 suites, 19.003 s. Cache saved successfully.
- The current [workflow](https://github.com/Jiaze-Li/SpinLab/blob/8788c757c0d4a1374c6f3533d0b4301d138d855b/.github/workflows/controls-contract-guard.yml) and [package definition](https://github.com/Jiaze-Li/SpinLab/blob/8788c757c0d4a1374c6f3533d0b4301d138d855b/Package.swift) show one app target and one test target. Filtering tests does not restrict the compilation dependency graph.
- [PR #266](https://github.com/Jiaze-Li/SpinLab/pull/266) showed an identical-revision cache rerun with zero compile entries and a 23 s build, versus 463 s on its first run. It explicitly left changed-source performance unmeasured. #272 confirms that a fallback cache restore can still accompany substantial compilation.
- Worker reported 41 min task wall time, ~14 min waiting on remote CI and ~6 min GUI acceptance. These are session estimates, not a measured overlap trace; do not infer a causal savings claim from them.

Hypotheses to distinguish: source/module dependency invalidation, fallback-cache provenance/scope, toolchain and build-path compatibility, runner scheduling/load, and remaining workflow overhead. No root cause has yet been established for the widespread recompilation.

## Investigation and decision sequence

1. **Historical baseline.** Inspect the latest approximately 20 eligible PRs (separate code vs docs/CI-only; record skipped/canceled/failed runs and retry attempts rather than treating them as successes). For each representative Controls Contract attempt record PR, head/merge SHA, workflow/run/job IDs, event, queue and start/completion times, runner/toolchain, exact vs fallback vs miss, source timestamp restoration, compile count/time, guard and test durations, result, and evidence links. Report median and p90 with sample sizes, missing data, and queue separated from execution. Distinguish pre-/post-#266; if the recent post-change population is small, report it as such. Compare other required checks and main/scheduled runs separately, not by mixing populations.
2. **Delivery overlap, lowest complexity.** Evaluate pushing a stable Draft head after required local checks while isolated GUI verification and evidence preparation proceed concurrently. Preserve Deliver as the owner of common workflow; propose any cross-project workflow change there separately. Final acceptance must bind CI, local checks and UI evidence to the same effective revision; if UI fixes change it, invalidate affected evidence and rerun required checks. No ready/merge transition before required acceptance; do not silently waive a failed check.
3. **Cache/compilation experiments.** Reproduce unchanged-revision warm, cold, realistic small app edit and test-only edit on the same toolchain and comparable runner class; compare effective compilation and total time with and without the proposed change. Record cache origin and dependency invalidation; investigate why #272 recompiled so much despite restored timestamps. Prefer minimal cache or incremental-build improvements over architectural changes. Never treat timestamp restoration or cache presence alone as proof that outputs are valid. Include changed, added, removed, renamed inputs, package/config/toolchain changes, missing/corrupt cache and unsafe cache provenance in correctness tests where relevant.
4. **Other opportunities.** Audit whether static-only Guard jobs need macOS/Xcode; examine conservative path classification for heavyweight work only after proving transitive coverage and testing false-negative cases. Compare provider queue variability, any duplicated work, and CI cost before choosing infrastructure. Keep required status checks reporting explicit results for every relevant PR. Default to running checks for unknown changes. Do not assume a Library-only change cannot affect Workbench.
5. **Decision gate.** Compare measurable gain, maintenance complexity and correctness risk. Implement only evidence-backed, narrowly scoped optimizations; if broad target splitting, dedicated runners, policy changes or reduced test/check coverage appear necessary, present alternatives and obtain a separate decision before implementing. A self-hosted runner is not a default solution; isolation from personal files, production data and untrusted PR code is mandatory. No paid infrastructure or secret changes are authorized here.

## Acceptance and non-goals

- Preserve existing required-check names/semantics, guard self-tests, real-tree contract scans, selected PR test coverage, full local closeout when required by Testing Strategy, and clean scheduled backstop. No weakening assertions, hiding failures, reusing stale evidence or touching real Library/Rules Book. Any changed execution strategy must demonstrably retain equivalent verification; unknown impact runs the full relevant check.
- Show before/after results for representative changed-code PRs, not just an identical-head rerun. Distinguish job execution, queue latency and user/worker blocked wall time; report overlapping intervals without double counting, as in Testing Strategy.
- Proposed research target: routine code PR end-to-end remote CI median around or below 5 min where practical; report p90 and queue separately. This is not a hard merge gate or an unconditional SLA. Existing blocked-time targets (<20%, longer-term <10%) remain the project-level metric.
- Deliver a short evidence table, causal diagnosis (with uncertainty), chosen minimal change or explicit no-change decision, validation and rollback plan. Keep the scheduled no-build-cache verification and compare against clean builds when cache behavior changes.
- For docs/CI-only changes follow existing no-release and closeout rules. Do not bump app version or rebuild/reinstall the app just for this investigation.
- No speculative package-wide refactor, new monitoring service, reduced test counts, or changes to #272. This document records evidence and task scope, not technical-debt lifecycle status; use the canonical shared board when an existing debt is actually updated/resolved.

