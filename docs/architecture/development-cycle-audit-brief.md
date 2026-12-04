# Development cycle efficiency audit — brief

**Scope authorized on 2026-12-04 (本决策来自 Jack).** One cross-repository
audit to shorten SpinLab's actual end-to-end code iteration time, both locally
and on GitHub. Challenge overengineering and redundant acceptance, rather than
assuming every current check is necessary. Take the lowest-risk gains first.

This PR is an audit task, not implementation authorization. Audit repositories
read-only; write the consolidated findings in this SpinLab draft. Do not modify
the other repositories, production data, tests, CI, branch protection, workflow
rules, or acceptance requirements during the audit.

## Scope and ownership

| Repository | Audit |
|---|---|
| [SpinLab](https://github.com/Jiaze-Li/SpinLab) | Local build, targeted/full tests, flaky tests, architecture checks, Controls Contract (CC), other CI, desktop build and GUI acceptance. |
| [agent-delivery](https://github.com/Jiaze-Li/agent-delivery) | Required vs diagnostic checks, evidence lifecycle, repeated checks, exact-HEAD validation, phase transitions, waits, handoffs and cross-repo overlap. |
| [pr-bot](https://github.com/Jiaze-Li/pr-bot) | Review trigger, scope, repeated reviews, retries, queue/runner latency and integration with Deliver; preserve independent review. |
| [DocFlow](https://github.com/Jiaze-Li/DocFlow) | Lightweight check for dependencies or blocking on the critical path only. No full audit unless evidence warrants it. |

SpinLab is the coordination and audit-report location, not the owner of generic
Deliver or pr-bot policies. Each eventual implementation belongs to its owning
repo. Do not introduce another orchestrator, role, gate or task tracker.
The shared TASK_BOARD remains the sole technical-debt lifecycle authority.

## Method

1. Pin actual repo revisions and inspect active policies, implementation, CI
   workflows and available required-check settings. Note inaccessible settings
   instead of assuming they are absent.
2. Reconstruct 3–5 representative completed tasks/PRs where evidence exists:
   #260 as a large implementation, a typical feature/fix, and a docs/CI change.
   Use #264's dated measurements and #265/#266 follow-up evidence; do not repeat
   expensive experiments just to reproduce already trustworthy numbers.
3. Trace task start → development → local verification → Draft handoff →
   user acceptance/Ready → CI/review/fixes → merge-ready. Separate useful work,
   blocking waits, rework, runner queue time and human authorization latency.
   Overlapping waits are counted once. Report missing local session evidence;
   GitHub timestamps alone cannot establish the local blocking fraction.
4. Inventory relevant checks across repos: purpose, trigger, owner, inputs,
   evidence, timing, independent protection and potential overlap. Inspect
   actual call paths, not just similarly named tests.
5. Classify findings as DELETE / MERGE / DEFER / ACCELERATE / KEEP. For each
   proposed change, show its code/log basis, expected end-to-end benefit,
   confidence, risk, safeguards, implementation cost and ownership.
   Separate verified facts, estimates and hypotheses.

## Key questions

- Does Deliver turn transient diagnostic checks into permanent required checks,
  rerun already-valid checks, or force avoidable waits? Verify actual task
  registration and execution evidence, not just the possibility in source.
- Where do local full tests, separate targeted tests, CC scans/self-tests and
  remote checks overlap? Is each layer's independent protection meaningful?
- Can CI, review and independent delivery preparation overlap without bypassing
  explicit human authorization, changing reviewed inputs, or accepting stale
  evidence? Account for the pre-push exact-HEAD local gate.
- Which CC parts dominate elapsed time (queue, build, scan, layout tests)?
  Evaluate #266 on changed-code PRs, not just an identical-HEAD rerun; assess
  whether documented non-app changes can avoid heavyweight jobs safely.
- Does desktop rebuild use real build inputs or merely timestamps? Which checks
  are duplicated by hooks, and which need the exact staged/committed snapshot?
- Are remaining flakes and reruns material? Is any review round or wait
  unnecessary? Avoid assuming all failures share #265's root cause.
- What useful protection would be lost by removing or deferring each check?
  Independent environment verification is not redundant merely because tests
  share names. Do not infer safe UI impact from file paths alone.

## Deliverable and acceptance

One concise consolidated audit report in this PR, with:
- End-to-end timeline and bottleneck ranking, separately for local and GitHub;
  distinguish measured blocking time from cumulative command duration.
- Cross-repo check inventory and responsibility/overlap map.
- Prioritized implementation batches: first remove proven redundant work,
  then speed necessary checks, and defer architecture changes until justified.
  Name the owning repo, dependencies, expected benefit and rollback for each
  actionable proposal. Include what should stay unchanged.
- Evidence references (commit/file/line, PR, CI run, available session logs),
  explicit uncertainties, and any decisions requiring Jack's approval.
- Simple real-task validation plan (3–5 subsequent representative tasks).
  Main outcome: total elapsed time to merge-ready, with engineering time and
  human authorization waits reported separately. Secondary: actual local/CI
  verification blocking fraction, review/rework, queue and build times.

Exploration targets: 20–35% lower end-to-end engineering lead time, verification
blocking below 20% (longer-term below 10%). These are improvement targets, not
guarantees, universal merge gates or permission to weaken acceptance.

Prefer no business-code changes, no new scheduling infrastructure and fewer
rules. Preserve required checks, independent review, task acceptance, scientific
correctness, persistence/transaction/recovery safeguards, failure visibility and
data isolation. Any change to protection or acceptance is a proposal requiring
explicit approval. Avoid heavy new experiments without a demonstrated need.
Keep summaries and links, not bulk logs or thousands of lines of one-off data.

Before handing over, follow Deliver's applicable read-only independent review
requirement for substantive proposals. Keep this PR Draft at audit handoff;
implementation starts only after the consolidated recommendations are reviewed
and scoped separately. No merge or Ready transition without authorization.
