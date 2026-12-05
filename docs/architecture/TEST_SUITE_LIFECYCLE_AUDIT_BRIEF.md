# Test suite lifecycle audit and cleanup

Owner-approved direction, 2026-12-05. This brief defines a two-stage task, not a completed audit or a separate debt tracker.

## Stage 1: read-only audit
- Pin main SHA; inventory all tracked test suites, including Swift Testing/XCTest, parameterized cases, test support, and relevant shell/Python/CI checks. Distinguish source declarations from executable cases; map local full/filtered runs and GitHub CI selections. Record source size, compile time and execution time separately, using comparable evidence.
- Group tests by current owning behavior. Trace current requirements, production code, supported compatibility and replacement coverage. Classify keep, consolidate, rewrite, retire, or uncertain (retain). Age, version prefix, duration, green runs and raw coverage percentages alone do not justify removal.
- For each proposed removal/consolidation cite paths/symbols, rationale, surviving coverage and verification plan. Highlight unresolved compatibility decisions, false-pass risks and unreviewed areas. No changes to tests, product, CI or acceptance rules in this stage.
- Initial leads (not approved removals): V5114SharedSingletonAbsenceTests has an early return on unsuccessful save and a construction-only case; V5115RulesBootstrapperCharacterizationTests covers historical schema migrations; V213InboxClosedLoopTests may overlap later routing coverage. Locate actual suites and compare with current contracts.
- Read TESTING_STRATEGY.md, AGENTS.md and the dated test-run-cost studies including PR #273. The existing storage lifecycle cleans test artifacts, not test source. Avoid duplicating #273 timing work.

## Stage 2: policy, then cleanup
After audit review, update existing TESTING_STRATEGY.md (and minimal AGENTS.md pointer if necessary) before applying cleanup. Require agents/reviewers to inspect relevant existing tests before adding tests, revise/remove superseded tests when features/contracts change, preserve independent regression coverage, and justify removals with evidence. No per-test registry, quotas, expiry dates, automatic deletion, or mandatory global audit on each PR. Keep technical debt status in the canonical shared TASK_BOARD only.

Apply evidence-backed cleanup in reviewable batches. Preserve scientific correctness, data persistence, recovery, failure visibility, compatibility still in scope, safety, and test isolation. Do not weaken assertions to get green tests or change CI selection merely to accelerate runs. Verify remaining tests still detect the targeted regressions where practical, run affected tests and full swift test at final cleanup HEAD; check CI filters, script checks and applicable acceptance. Compare before/after counts, lines, compile/run timing with matching environments; no mandatory reduction target. No target splitting, broad product refactoring or new monitoring in this task.

Deliver audit findings before implementation. Do not mark the draft ready or merge until scope and evidence are reviewed. If the canonical shared board is unavailable, record the required update in handoff rather than creating a second tracker.
