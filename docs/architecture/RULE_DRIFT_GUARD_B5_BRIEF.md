# B5 — restore Rule Drift Guard coverage

Follow-up to merged [audit #274](https://github.com/Jiaze-Li/SpinLab/pull/274) and [test maintenance policy #275](https://github.com/Jiaze-Li/SpinLab/pull/275). This is a focused CI correctness repair, separate from test redundancy cleanup. Starting main: 21e65366 (post-C1 #279).

## Observed defects
- `scripts/test_rule_drift_guard.sh` still references deleted rule paths and `V225RulesConfigContractTests`. The active rule JSON files and RulesBootstrapper files are not covered by its trigger list; runtime hash reporting names old files.
- `.github/workflows/rule-drift-guard.yml` passes `origin/main` as the comparison base even on main pushes. When that ref equals HEAD, a three-dot diff is empty regardless of the pushed changes. Verify the actual workflow behavior and correct the event-specific comparison.

## Scope
- Inspect the current Rules Book/config resources, bootstrap/load/parse/routing dependencies and existing regression suites. Update change selection to cover the actual owning paths, including guard implementation and relevant test changes. Prefer stable directory/pattern ownership where suitable over another brittle exhaustive legacy filename list; keep unrelated changes inexpensive.
- Correct the PR versus push comparison (appropriate PR base/merge base and previous push SHA, including multi-commit changes). Missing/unusable base or untrustworthy diff must run the guard conservatively or fail explicitly, never report an unjustified skip. Include deletes and renames in change detection.
- Use the existing relevant Swift suites, retaining existing valid protection and selecting replacement coverage for the removed suite based on current rule semantics. Validate selected suite identities against discoverable tests; zero matching tests or missing required references must fail, not quietly pass. Update runtime hash reporting to current canonical file names/mapping; preserve its diagnostic nature and avoid exposing user data.
- Preserve the existing required workflow/check identity and failure propagation. Do not expand to a full CI redesign, change product code, introduce a second governance system, or simply replace all targeted tests with full swift test on every unrelated PR.

## Acceptance
- Demonstrate with focused reproducible checks that a current rule JSON change, rules bootstrap change, guard/test change, rule-file deletion/rename and a main push affecting rules trigger the selected suites; unrelated changes may skip with an explicit reason. Test invalid/unavailable base, stale/missing suite reference and test command failure; none may produce a false green. Cover genuine no-change behavior.
- Run the real selected Swift tests and applicable script/workflow checks, not just mocks. Demonstrate the updated hash report against isolated fixtures. Record the actual selected suites and why, and relevant remote CI evidence. Use #277's four-stage verification plan; do not rerun an unchanged baseline or run unrelated expensive checks solely by habit. Follow current Closeout Scope and task-specific acceptance, including check_required_actions.sh where applicable.
- Keep the existing shared TASK_BOARD entry updated; no duplicate tracker. Report any unverified scenarios explicitly. Test/CI/docs-only, no-release; retain Draft until implementation and acceptance evidence are complete.

B3 (disabled suites and broken scripts), C2/B4 (source-text tests) and C3 (feature-group redundancy audit/cleanup) remain separate. No product changes or test deletion authorized here.
