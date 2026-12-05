# C2 / B4 — source-text test cleanup

Follow-up to merged lifecycle audit #274, policy #275, B2 #277, sampling audit #278, C1 #279 and B5 #281. C2 subsumes B4: do this work once. Follow [Testing Strategy](TESTING_STRATEGY.md), the owner decisions in [the sample audit](TEST_VALUE_SAMPLE_AUDIT.md), and existing Deliver rules. Starting main includes B5 (14d372e5).

## Scope
Review the approximately 208 source-text test declarations from [the lifecycle audit appendix](TEST_SUITE_LIFECYCLE_AUDIT_SOURCE_TEXT.md) (89 keep, 102 rewrite, 3 retire, 14 uncertain were preliminary, not binding). Refresh membership against current main; locate by file/test identity and source inspection rather than old line numbers. Include newly found equivalent source-text tests in the same files where doing so avoids duplicate work; distinguish those from the original list. No general behavioral-test audit (C3), disabled suite/obsolete script work (B3), or product refactoring. The aim is reducing brittle, low-value implementation assertions while preserving real regression protection.

## Method and decisions
- Review by related feature/file groups in this PR. Economical parallel read-only first pass is encouraged, with builder rechecking proposed edits and their evidence; no second sampling study, blind re-rating, per-test owner approval or mandatory per-test mutation. Use one coordinated writer/integrator; avoid overlapping file edits with ongoing product PRs, particularly #280 (RT semantic work) and #263 (attachments), which were docs-only when this brief was prepared. If an overlap materializes, coordinate or defer only the affected cases with a clear record, rather than discarding current feature work.
- Classify each source assertion by the invariant it actually protects, current implementation and surviving coverage. The appendix's “rewrite” does not require mechanically rewriting every such test.
- Retire redundant or obsolete checks with concrete evidence (actual remaining behavior/compile/architecture check, or why the old constraint no longer applies). Retire trivial low-value protection under the previously accepted owner scale; name the protection given up. Merge overlapping checks when worthwhile. Do not remove a valid test only because it reads source, is old, or is inconvenient.
- Keep durable architecture/dependency/SSOT constraints, particularly scientific semantics/metric ownership, loader-versus-workflow responsibilities, persistence/data safety, supported compatibility, and explicitly accepted Controls/Publish boundaries. Source inspection can be the correct technique here. Preserve distinct meaningful invariants even if consolidated. Retired spellings, UI implementation details, incidental declarations and exact expression shapes are candidates, not automatic deletions.
- Where a material behavior lacks adequate real coverage, rewrite to a direct production-path assertion or extend existing tests. Do not replace a source-text check with another local imitation or a tautology. Do not add production APIs, a new test framework, generalized AST/source scanning infrastructure, or costly UI automation solely to replace these tests. Keep uncertain meaningful checks if replacement is disproportionate; record the limitation. Escalate only material unresolved scientific, data-safety or product-architecture decisions.
- Use existing SourceScan and other existing helpers if appropriate. Preserve failure visibility (missing/unreadable required source, empty scans, conditional assertions). Check current CI filters, selectors and trigger paths before removing/renaming suites or files; make only necessary associated adjustments, preserving B5's fail-closed behavior and required checks. No weakening CI or product semantics to make tests pass.

## Deletion rules (owner confirmed, 2026-12-05)
These widen the earlier owner scale for this batch. Where cheaper, prefer removing a low-value check over rewriting it into a more expensive test.

| What the test actually protects | Disposition |
|---|---|
| Icons, wording, non-critical styling, concrete code spelling | May retire |
| Non-critical UI problem that is both easy to notice and easy to fix | May retire |
| Core feature entry points, wiring of important actions | Keep or merge |
| Data, scientific results, save/restore | Keep or rewrite |
| Architecture constraints still in force | Keep or merge |

1. Judge by what is protected, not by what the assertion looks like. When several rows apply, use the stricter one. Visibility alone never justifies removal; weigh how important the function is.
2. No expensive rewrites for low-value protection. Rewrite into a behavior test only when important protection lacks effective coverage and existing means can test it cheaply.
3. Important but hard to rewrite (would need UI automation or a new test-only API): keep as is and record the limitation. A check that can no longer fail (for example it searches for a renamed symbol) is not protection: point it at the current subject or treat it as ineffective.
4. The agent judges "core" and "important": whether import, analysis, plotting, saving, export or publishing can still be completed, or a mistake could lose data. Keep when in doubt. Record removal rationale and protection given up per group; no per-test owner approval.

## Evidence and acceptance
Use a compact batch ledger in the existing PR record: current source-test inventory and dispositions (retire/merge/rewrite/keep/defer), grouped rationale with concrete surviving test or contract references for removals, distinct invariants retained, and before/after declarations and test-source LOC. Group common rationale rather than write repetitive individual reports. For important regressions where evidence is uncertain, use targeted negative/mutation checks where practical or explain the alternative evidence; no mandatory mutation of every deletion. Normal independent batch review of the candidate changes/evidence under existing project rules, not a new approval gate.

Apply #277's four-stage verification plan. Reuse valid baseline evidence and source counts; use focused diagnostics during implementation, consolidate changes before final verification. Because this batch spans multiple modules, run full swift test on the exact final committed HEAD once normally, plus applicable script checks (including check_required_actions.sh and affected guard checks if selectors change); report real failures and skips and follow existing revalidation rules after changes. No mandatory unrelated test runs beyond current rules. Report actual implementation/review/verification time if available; do not equate deleted declarations with measured compile speedup. No deletion quota.

Update the existing shared TASK_BOARD entry when safe, including deferred items and C2/B4 overlap resolution. Do not create a duplicate tracker. Test/docs-only except minimal necessary test selector maintenance; no-release. Keep Draft until implementation and acceptance evidence are complete.
