# Test suite cleanup B1 — low-risk retirement

Owner-approved follow-up to [#274](https://github.com/Jiaze-Li/SpinLab/pull/274) and [#275](https://github.com/Jiaze-Li/SpinLab/pull/275). Apply the current [Test Suite Lifecycle](TESTING_STRATEGY.md#test-suite-lifecycle) policy to the B1 candidates in the [audit](TEST_SUITE_LIFECYCLE_AUDIT.md). The audit is a dated lead list, not blanket deletion authorization.

## Scope

- Recheck the empty HeatmapPluginControlsSlotTests suite, unused private helpers, unused branches in test path maps, constant-true or otherwise ineffective checks, and clearly redundant compile-only checks.
- Recheck the identical IV/ThreeOmega generic-loader test pair and the two identified migration-overlap candidates. Consolidate only with equivalent or stronger remaining coverage; use a targeted mutation/negative check where needed, particularly for the migration regression.
- Repair stale documentation references (architecture index and Controls spec); map still-valid invariants to their actual verification before changing references. Do not silently drop an invariant.
- Preserve INV-16c unless independent coverage of the injected rule provider is established; preserve the supported migrations and Inbox behavior tests identified in the audit. No deletion based solely on age, name, duration, or absence of explicit assertions.

## Boundaries

No production changes, CI filter/trigger changes, test target split, new testing infrastructure, broad source-text rewrite, or further global audit. False-pass repairs including optional AFM data handling, disabled suites, broken shell scripts and Rule Drift Guard repair remain separate follow-ups; do not disguise missing coverage by removing tests. If a candidate requires substantive replacement coverage or its safety is uncertain, retain it and record the reason for follow-up.

## Acceptance

- Pin the starting main revision and confirm each candidate still exists. In the existing PR evidence, identify deleted/consolidated tests or helpers by path/symbol, reason, surviving protection (or obsolete contract evidence), and checks performed; record retained candidates and why. Do not create a second lifecycle tracker.
- Search affected tests, scripts, CI filters and docs for references; no orphaned references or silently weakened checks. Run affected tests and full swift test on final HEAD, with actual failures/skips reported. Apply existing closeout, independent review and delivery rules; run check_required_actions.sh and relevant document/guard checks. No app installation expected for test/docs-only changes; follow actual check output.
- Record before/after test counts and test source lines for this batch; no minimum deletion target and no speedup claim. Comparable compile/run timing belongs to the final cleanup comparison, not a repeated performance investigation in B1.
- Keep the canonical shared TASK_BOARD entry consistent with actual work. If inaccessible, report the required update in handoff instead of creating a duplicate tracker.

Keep Draft until implementation and acceptance evidence are available; do not merge on the basis of this brief alone.
