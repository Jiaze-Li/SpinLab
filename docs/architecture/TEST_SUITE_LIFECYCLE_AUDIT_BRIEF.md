# Test suite lifecycle audit and cleanup

Owner-approved direction, 2026-12-05. This brief defines the task, not a completed audit or a separate debt tracker.

## Aim
Clear the most obvious existing test debt and stop new debt from accumulating; not remove all historical debt. Reliability and maintenance cost come first, performance second. No reduction target.

The audit's most important output is evidence-based answers to two questions:
- Why have agents kept adding tests during past development but rarely cleaned them up?
- Which low-cost engineering rules would make test maintenance happen naturally during normal development?

## Delivery

| PR | Responsibility |
| --- | --- |
| #274 | Read-only audit, report and cleanup recommendations |
| Follow-up A | Long-term test lifecycle rule |
| Follow-up B and later | Cleanup in reviewable batches, based on the audit |

## Audit (#274, read-only)
Pin the audited main SHA. No changes to tests, product, CI or acceptance rules.

| Subject | Depth |
| --- | --- |
| All test files, counts, distribution by module | Full inventory |
| Tests that may pass falsely | Deep |
| Stale test references (including script and CI filters) | Deep |
| Tests that check source text instead of behavior | Deep, priority |
| Historical-version, migration and characterization tests | Deep |
| Obvious duplicates | Deep |
| Ordinary feature and scientific-computation tests | Not examined unless a lead points there; keep by default |

Do not read all test code or justify each test's existence. State what was not examined; it is retained.

Also record how local full or filtered runs and GitHub CI selections differ, including tests that depend on real data on one machine. Classify examined tests as keep, consolidate, rewrite, retire, or uncertain (retain). Age, version prefix, duration, green runs and raw coverage percentages alone do not justify removal. For each proposed removal or consolidation cite paths and symbols, the reason and the evidence required below. Highlight unresolved compatibility decisions.

Initial leads (not approved removals):
- `V5114SharedSingletonAbsenceTests` returns early when a save is unsuccessful and has a construction-only case.
- `scripts/test_rule_drift_guard.sh` still names the deleted `V225RulesConfigContractTests`.
- Many files assert on source text; a rough search is only an upper bound because they also hold behavior tests.
- `V5115RulesBootstrapperCharacterizationTests` may overlap other migration coverage; `V213InboxClosedLoopTests` may overlap later routing coverage.

Do not repeat the earlier performance investigations; read `TESTING_STRATEGY.md`, `AGENTS.md` and `test-run-cost-2026-12-04/`.

## Lifecycle rule (follow-up A, after audit review)
Update the existing `TESTING_STRATEGY.md` (and a minimal `AGENTS.md` pointer if necessary). Agents and reviewers inspect relevant existing tests before adding tests, revise or remove superseded tests when features or contracts change, preserve independent regression coverage, and justify removals with evidence. No per-test registry, quotas, expiry dates, automatic deletion or mandatory global audit on each PR.

## Cleanup (follow-up B and later)
Evidence needed to remove a test:

| Reason for removal | Evidence |
| --- | --- |
| Obsolete feature or architecture constraint | Show the constraint no longer applies; do not rebuild retired behavior to prove it |
| Duplicate | Show the remaining tests give equal or stronger protection |
| Regression test for important behavior | Prefer mutation testing: break the behavior in a temporary copy and confirm the replacement coverage fails |
| Safety cannot be shown | Keep |

Preserve scientific correctness, data persistence, recovery, failure visibility, compatibility still in scope, safety and test isolation. Do not weaken assertions to get green tests or change CI selection merely to accelerate runs. Run affected tests, and full `swift test` at the final cleanup HEAD; check CI filters, script checks and applicable acceptance.

After cleanup, make one simple before/after comparison of counts, lines, compile time and execution time (measured separately, in matching environments).

No target splitting, broad product refactoring or new monitoring. Keep technical debt status in the canonical shared TASK_BOARD only; if it is unavailable, record the required update in the handoff.
