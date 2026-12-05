# C3.1 — shared plot rendering, axis and legend geometry tests

C3 starts after B1–B5, C1 and C2/B4. Baseline includes merged #285 (c9371de1). Follow [Testing Strategy](TESTING_STRATEGY.md), the owner decisions in [TEST_VALUE_SAMPLE_AUDIT.md](TEST_VALUE_SAMPLE_AUDIT.md), the accepted C2 deletion rules in [TEST_SUITE_CLEANUP_C2_BRIEF.md](TEST_SUITE_CLEANUP_C2_BRIEF.md), and Deliver. This is implementation and cleanup, not another sampling/audit-only PR.

## Bounded feature group
From [c3-files.tsv](test-value-audit/c3-files.tsv), these 21 files had 283 declarations at the original audit baseline (NOT the current count). Refresh the inventory at current main, accounting for C1/C2 removals and rewrites. Do not reopen settled decisions just to repeat prior work; examine remaining assertions and cross-file equivalence. Related surviving coverage outside this group can be read, but do not expand the implementation batch to unrelated suites.

- `Tests/SpinLabAppTests/DualAxisRenderPathTests.swift`
- `Tests/SpinLabAppTests/MathMarkupRendererTests.swift`
- `Tests/SpinLabAppTests/NonFiniteCartesianRenderingTests.swift`
- `Tests/SpinLabAppTests/PlotAxisBoundCommitDecisionTests.swift`
- `Tests/SpinLabAppTests/PlotAxisLayoutTests.swift`
- `Tests/SpinLabAppTests/PlotFiniteRangeTests.swift`
- `Tests/SpinLabAppTests/PlotLegendDragSharedTests.swift`
- `Tests/SpinLabAppTests/PlotStyleRulesTests.swift`
- `Tests/SpinLabAppTests/PlotTickConfigurationTests.swift`
- `Tests/SpinLabAppTests/V400PlotRendererTests.swift`
- `Tests/SpinLabAppTests/V4412LegendBoxGeometryTests.swift`
- `Tests/SpinLabAppTests/V4412LegendDragMathTests.swift`
- `Tests/SpinLabAppTests/V532WorkbenchRenderPipelineTests.swift`
- `Tests/SpinLabAppTests/V556DualAxisMathMarkupRenderingTests.swift`
- `Tests/SpinLabAppTests/V7110LegendDragCGClampTests.swift`
- `Tests/SpinLabAppTests/V7110LegendFinalBoxClampTests.swift`
- `Tests/SpinLabAppTests/V711PlotRectOwnershipTests.swift`
- `Tests/SpinLabAppTests/VPlotScaleTransformTests.swift`
- `Tests/SpinLabAppTests/WorkbenchPlotCanvasAspectLockTests.swift`
- `Tests/SpinLabAppTests/WorkbenchPlotCanvasAspectTests.swift`
- `Tests/SpinLabAppTests/WorkbenchPlotCanvasHoverPreviewTests.swift`

This group covers shared Cartesian and dual-axis rendering, axis bounds/ticks/scales, math labels, legend drag geometry and canvas layout/preview. Workflow-specific scientific analysis, heatmap/RSM persistence, global save/restore and broader Controls/selection groups remain future C3 batches. Avoid conflict with #280 and #263; coordinate/defer if actual overlap arises. #284 follow-ups are not automatically implementation scope.

## Economical implementation
- Group related suites by protected behavior; use parallel low-cost read-only screening (e.g. Haiku) if available. Provide concrete candidates and replacement coverage rather than verbose per-case essays. One integrator rechecks candidate removals against actual current paths/contracts, applies edits and resolves overlap. Do not repeat an already completed C1/C2 audit or blindly repeat the earlier statistical sample. No separate candidate approval, blind second rating, per-test owner approval, or compulsory mutation per item.
- Delete/consolidate demonstrably duplicate, obsolete, compile-enforced or accepted low-value checks. For important uncovered behavior, use a cheap direct production-path assertion or strengthen a surviving test. Keep if uncertain or replacement cost is disproportionate; do not force a rewrite. Use previously accepted C2 rules for incidental UI style/wiring only, not core plot behavior.
- Preserve scientific plotting correctness (units, data/axis mapping, finite values, log/linear transforms, bounds, scale/precision, label meaning, actual rendering), meaningful interaction/geometry boundary cases, data safety and durable architecture. Distinct numerical edge cases, genuinely different code paths and reproducibility are not duplicates merely because setup or assertion shapes look similar. Keep existing physics and geometry contracts; no weakening assertions solely for easier passes. For high-value uncertain replacement coverage, use targeted negative/mutation evidence or retain; ask the owner only about material scientific/product decisions.
- Use existing test helpers and fixtures. Do not introduce new frameworks, product APIs, broad refactors or new test governance. No production changes; separately record real product defects or gaps that require a broader decision. If a test suite/file is removed or renamed, check selectors, guard paths, scripts and docs and make only necessary associated adjustments without relaxing safeguards.
- Independent review is normal whole-batch review under current rules, not a second full research exercise. Favor concise group-level evidence naming surviving tests and protection intentionally relinquished. No deletion target, and no fixed stop threshold.

## Verification and closeout
Use the four-stage plan from #277. Reuse valid baseline evidence; avoid a full unchanged baseline just for counting. Run targeted diagnostics/necessary probes during editing; stabilize before final checks. Full swift test on exact final committed HEAD normally once for this multi-suite batch; apply relevant script/guard checks and check_required_actions.sh under existing rules. Report actual failures, skips and blockers, never silently pass; revalidate required checks after material changes. No unrelated mandatory tests beyond policy.

Report refreshed group inventory, net declarations/LOC removed, retire/merge/rewrite/keep/defer counts, concise replacement evidence and material unresolved risks, and actual elapsed or active implementation/review/test times where available. Compare benefit to effort before choosing next C3 group; do not claim build/runtime speedup from counts. Record completed files in the existing shared TASK_BOARD entry to avoid re-review, preserving prior changes; no separate tracker. Test/docs-only plus necessary selector maintenance, no-release. Draft until implementation and acceptance evidence complete.
