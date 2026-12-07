# Plot stability — final proactive fixes

## Scope
After #309 (main aea1a086, v6.23.1). Owner approved opening this bounded PR on 2026-12-07. Track #284 section E. Two failures reported by the local executor during #308, not independently reproduced in chat. Reproduce each on the production path before deciding the smallest fix.

## A. Axis tick generation can hang
- Reported at PlotAxisLayout.swift:366 when axis values are very close. Locate the actual loop and capture a reproducible finite input/range and the reason progress stops (e.g. floating-point step does not advance; confirm rather than assume).
- Ensure tick generation terminates with bounded work for valid and degenerate ranges. Preserve existing normal axis/tick formatting, endpoints, direction and count conventions. Use a safe, meaningful fallback consistent with existing invalid-range handling, not an arbitrary scientific range or a silent data alteration.
- Add a focused regression on the real tick generation path using the reproduced values; verify termination and finite/useful output or the existing explicit fallback. Also check a representative ordinary range; reuse existing coverage. No axis-system redesign.

## B. 3ω Scaling first calculation cancelled by redraw
- Reproduce: enter valid geometry and RT/3ω inputs, start first Scaling calculation, trigger redraw before it finishes. Reported symptom: calculation is cancelled and view remains “waits for Analyze”; another Analyze recovers.
- Trace real computation/render task ownership and cancellation. A purely visual redraw must not invalidate the current valid scientific calculation or leave it stranded. Genuine input changes, new analysis, reset or workspace disposal must still cancel/ignore obsolete results; prevent stale tasks publishing results or provenance. Preserve current #308 save/target/RT semantics and existing user-triggered analysis policy.
- Prefer the smallest lifecycle correction, not a new global task framework. Add a targeted behavior regression using deterministic synchronization where practical, not timing-dependent sleeps or copied algorithm. Check redraw during active calculation, eventual correct current result, and obsolete-result protection when inputs actually change (reuse sufficient existing tests).
- Use isolated synthetic data for a practical GUI smoke check if feasible, including first Scaling calculation plus immediate redraw. Never write formal Library. If GUI cannot be exercised report the limitation and available direct behavior evidence.

## Completion
- Only these two bugs. No changes to scientific formulas, fitting definitions, sample identity, selection or result attribution; no Add Line, RT channel picker, historical repair, unrelated test cleanup, or new audit.
- If a reported defect cannot be reproduced, explain concrete evidence and avoid speculative broad changes. Record each disposition, reproduction, root cause, tests and remaining limits.
- Product fix normal patch version (expected v6.23.2 unless main advances), project build/install and Deliver acceptance/review process. Run appropriate focused tests and final exact-HEAD verification under ordinary machine load; do not mask test failures by repeated reruns. Keep Draft until acceptance. Follow shared TASK_BOARD and existing project rules. After merge record completion in #284 section E; original five deferred items remain open. End the proactive governance round, not the issue or the ongoing product roadmap.
