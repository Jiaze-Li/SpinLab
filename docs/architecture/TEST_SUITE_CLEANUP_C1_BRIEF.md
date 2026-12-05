# Test suite cleanup C1 — test-local copies

Follow-up to merged [#274](https://github.com/Jiaze-Li/SpinLab/pull/274), [#275](https://github.com/Jiaze-Li/SpinLab/pull/275), [B1 #276](https://github.com/Jiaze-Li/SpinLab/pull/276), [B2 #277](https://github.com/Jiaze-Li/SpinLab/pull/277), and [sampling audit #278](https://github.com/Jiaze-Li/SpinLab/pull/278). Apply the current [Testing Strategy](TESTING_STRATEGY.md). Review and clean this category in one bounded batch, not a second research exercise.

## Scope
Recheck the 29 declarations identified in [the sample audit](TEST_VALUE_SAMPLE_AUDIT.md) against starting main:
- V4412LegendDragMathTests: six callers of plotNormalizedForTest.
- V822RSMRestoreIntegrationTests: ten callers of restoreHeatmap.
- V823RSMPackRestoreRuntimeTests: thirteen callers of restoreFromPackConfig.

Other cases in these files are not automatically in scope. Check cited surviving coverage, including sample item 138: a copied V823 helper is not a valid replacement for real production coverage. Verify actual call paths and current contracts, not just matching function names.

## Implementation
- Where a test only exercises a test-local imitation and existing tests actually exercise equivalent or stronger production behavior, retire or consolidate it.
- Where the behavior still matters and real coverage is missing, rewrite to exercise the actual production path (including legend drag math and RSM restore/colormap precedence as applicable). Preserve independent behaviors, boundary conditions and scientific/data correctness. Do not substitute a second copy of product logic.
- Remove unused helper code once safe. If necessary production changes, unresolved product semantics, or a real defect are discovered, report the concrete gap and retain the unresolved case pending a scoped decision; this task does not authorize production refactoring or weakening a failing assertion.
- Assess candidates in a single batch, with concise evidence for deletion/consolidation and reasons for material retained/rewritten cases. Use economical model-assisted initial screening if helpful, then builder judgment. No per-test owner approval, blind re-rating, mandatory per-test mutation, separate candidate-list approval gate, or new tooling. Use targeted negative/mutation evidence when important coverage is uncertain; preserve accepted architecture, safety and scientific constraints. Apply ordinary batch-level review under the current project and Deliver rules.

## Verification and closeout
Use the four-stage verification plan introduced in #277. Pin baseline, reuse valid baseline evidence; do not rerun a full baseline solely to count tests. Develop with focused diagnostics and necessary negative checks, finish applicable independent review and necessary fixes before final acceptance, then run required checks on exact committed HEAD. Run full swift test at final closeout for this batch; follow existing rules for other applicable checks (including check_required_actions.sh), report actual skips and failures, and fix rather than hide flaky failures. Avoid unnecessary duplicate builds or low-value edits after final checks. Do not add a review gate beyond the existing requirements.
Report before/after declarations, test source lines, actual executed cases where relevant, removed/merged/rewritten/retained counts, material gaps, and a short cost/benefit observation. No required deletion percentage, no claimed speedup without comparable evidence. Update the existing cleanup entry in the canonical shared TASK_BOARD when safe; otherwise report the needed update.

No CI changes, target split, new governance, general source-text cleanup (C2/B4), B3/B5, or broad Workbench audit (C3). Test/docs-only scope, no-release. Keep Draft until implementation and acceptance evidence are complete.
