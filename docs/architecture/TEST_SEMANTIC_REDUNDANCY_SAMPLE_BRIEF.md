# Test suite value — staged random sampling audit

Owner-approved research following the merged [audit #274](https://github.com/Jiaze-Li/SpinLab/pull/274), [lifecycle policy #275](https://github.com/Jiaze-Li/SpinLab/pull/275), and [B1 #276](https://github.com/Jiaze-Li/SpinLab/pull/276). It replaces the earlier Workbench-only purposive sample, which could not answer the owner's question. This task is read-only with respect to product, tests and CI; it delivers findings and recommendations, not cleanup.

## Question

How much of the whole Swift test suite (more than 4,000 declarations) is unnecessary or of little value, where is it concentrated, and is a larger cleanup worth doing? The owner's aim is to remove a substantial amount if the evidence shows it is there. There is no target percentage, and a low result is a valid answer.

## Population and sample

- Pin main at 5f847250d070337763930c205d572eb95a9d7e48 (post-B1, pre-B2).
- Population: every compiled Swift Testing and XCTest declaration under `Tests/`. A parameterized declaration counts once. Declarations disabled by compilation conditions and Python or script tests are excluded; report their counts. Count each declaration once and reconcile the total with the compiled test list at the pinned revision (about 4,540 expected); explain any difference.
- List the population in a stable order (path, then position), shuffle it once with a recorded seed and method, and inspect declarations in that order in batches of 30, up to 150. Any completed prefix is then a random sample of the whole suite. Do not replace, skip or hand-pick items. Commit the seed, method and full shuffled list. Only a contiguous completed prefix, judged by one consistent standard, enters the estimate.
- Declarations in files being repaired by [B2 #277](https://github.com/Jiaze-Li/SpinLab/pull/277) stay in the sample so the estimate is not biased; mark them and treat their findings as not actionable until rechecked.

## Judging each declaration

Read the test, trace the production path it protects, and search all of `Tests/` by the production symbols and behavior it exercises, recording what was searched. Cap effort at about 15 minutes per item before any mutation check; unresolved items are Uncertain. Record exactly one class, preferring Strict retire over Merge over Value retire over Keep when several fit:

| Class | Meaning | Required evidence |
| --- | --- | --- |
| Strict retire | Removing it loses no protection | The obsolete contract, or equal or stronger remaining coverage |
| Merge | Protection is needed but the code repeats | The parallel tests and the proposed combined form; all distinct production paths stay exercised |
| Value retire | It protects something, but too little to justify keeping | State plainly what regression would no longer be detected |
| Keep | Needed, including tests that should be rewritten (flag these) | Protected behavior |
| Uncertain | Evidence insufficient; counts as keep | What is missing |

- Tests of data correctness, persistence, transactions, recovery, failure visibility and scientific calculation are not value-retire candidates unless the owner decides otherwise.
- A test that cannot fail but guards a contract still needed and not covered elsewhere is Keep (rewrite); count these separately.
- Count net reduction. In a symmetric group of k mutually redundant declarations, or k merged into one, a sampled member counts as (k−1)/k, not 1. Where a stronger test one-way covers a weaker one, the weaker counts as 1 and the stronger as Keep. Coverage cited to justify retirement must itself be retained, so tests cannot justify each other's removal.
- Value retire examples: asserting incidental implementation detail or a finished one-off migration with no supported path left may qualify; the only check of a user-visible behavior does not.
- Flag items that look low-value but stay Keep only because of the protected areas above, and count them, so the owner can decide whether to relax that rule.
- Parallel text across workflows is not redundancy when each copy exercises its own production path.
- Apply the [lifecycle evidence rules](TESTING_STRATEGY.md#test-suite-lifecycle). For retire candidates that guard important behavior, run a targeted negative or mutation check in an isolated temporary copy: confirm the unmodified baseline, record actual results and restore the probe. Report candidates verified this way separately from those judged by reading. No whole-suite mutation run and no new tooling or permanent infrastructure.

## Steps

1. **Calibration (batch 1, 30 declarations).** Report early counts, examples and measured time per item, and an estimate for the remaining batches. The owner accepts or rejects the value-retire examples; if the standard changes, rejudge batch 1. The early interval is wide and is not a conclusion.
2. **Remaining batches (2–5).** Add a short running total after each batch. Record progress in the report file so the work can pause after any batch and resume without redrawing. The owner may stop after any batch.
3. **Decision.** Report, over inspected declarations and with 95% intervals: strict retire; strict plus value retire; net merge reduction; and uncertain. Intervals on weighted counts may use Wilson as a stated approximation. Give net declarations and source lines for each class, and executed cases where they differ (parameterizing does not reduce them). Before the final report, a second independent reader rejudges all retire and merge candidates and a few Keep items; report disagreements. Retire or merge items still disputed count as Uncertain. Intervals reflect sampling only, not judgment. Strict and merge figures are likely lower bounds because single-test searches miss overlap; also show the result if every Uncertain item were retirable, and do not conclude there is little to remove while that bound is high.
   Module and test-kind breakdowns are descriptive counts; give no proportion or concentration claim for a group with fewer than about 20 sampled items. State the protection each value-retire category would give up. For each category recommended for full review, say how to list its members (files, module or searchable pattern), its estimated size, review cost from measured time, and expected net reduction. If members cannot be listed, say so and propose module-by-module review or stopping.
4. **Cleanup (not part of this task).** Review a chosen category or batch in full and remove or merge it in its own PR, rechecked against then-current main, under the owner decisions recorded in the report.

The sample estimates proportions; it is not a deletion list for uninspected tests, and no speedup may be promised from it. Report measured audit cost and limitations. Total effort is unmeasured: at 5–10 minutes per item, 150 items need about 12–25 hours of active work. Step 1 replaces this guess with a measurement; stopping on observed results slightly weakens the intervals.

## Running alongside other work

Other tasks, including B2, may proceed. Use this independent branch/worktree and isolated test/build directories; do not switch or modify another checkout, use its build products or change real Library data. Reading needs no coordination; stagger build-heavy probes against other heavy builds so results are interpretable. Later cleanup PRs must avoid files another active task is changing.

## Acceptance

Only the audit report and a compact evidence appendix (seed, method, full shuffled list, per-item class and evidence) may be committed besides this brief. Do not alter shared policies, test code, CI, product code or the B2 task. No second debt tracker; B2 updates the same shared TASK_BOARD cleanup entry, so report the needed update in handoff unless it can be applied without conflicting. Follow docs-only closeout and independent review, report actual checks and blockers; no full suite is required solely for report writing. Keep Draft pending findings and owner acceptance.
