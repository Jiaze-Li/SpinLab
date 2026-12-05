# Test suite value audit — running report

Method and rules: [brief](TEST_SEMANTIC_REDUNDANCY_SAMPLE_BRIEF.md). Pinned revision `5f847250`. This is a dated audit record, not a deletion list or a debt tracker. **Progress: all 5 batches done (items 1–150).** Per-item class and evidence: [results.tsv](test-value-audit/results.tsv).

## Population and order

- 4,542 compiled declarations in 432 files; `swift test list` at the pinned revision also lists 4,542 (counts compared, not a name-by-name diff). 9 declarations in the two files disabled by `PORT_TESTS_TO_NEW_RULEBOOK_API` are excluded. Python and script tests are outside the population.
- Order: declarations sorted by path and line, shuffled with Python 3.11 `random.Random(278)`. Generator: [enumerate.py](test-value-audit/enumerate.py) (run from the repository root with an output directory). Full order: [shuffled.tsv](test-value-audit/shuffled.tsv) (number, path under `Tests/SpinLabAppTests/`, line, name).

## Final results (150 of 4,542)

| Class | Net count of 150 | Share | 95% Wilson interval (approximate) | Scaled to 4,542 |
|---|---:|---:|---|---|
| Strict retire | 24.5 | 16% | 11–23% | about 740 (500–1,050) |
| Strict plus value retire | 33.5 | 22% | 16–30% | about 1,010 (730–1,360) |
| Merge, net reduction | 8.25 | 6% | 3–10% | about 250 (140–450) |
| Strict, value and merge | 41.75 | 28% | 21–35% | about 1,260 (950–1,590) |
| Uncertain | 7 | 5% | 2–9% | about 210 |
| Upper bound with all Uncertain retirable | 48.75 | 32% | 26–40% | about 1,480 |

- Source lines of the sampled test declarations (2,907): strict 337 (12%), plus value 417 (14%), plus net merge 553 (19%). This excludes helpers and file overhead. Merging by parameterizing reduces declarations, not executed cases.
- Strict share by batch of 30: 28%, 17%, 17%, 5%, 15%. Batch 1 was high; use the 150-item figures.
- Intervals reflect sampling only, not judgment. Strict and merge are likely lower bounds because single-test searches miss overlap.
- Scaled figures are estimates, not a deletion list for uninspected tests. No speedup is claimed.

### Where it is (descriptive; modules assigned by file name, so approximate)

| Group | Sampled | Strict | Value | Merge (net) | Uncertain |
|---|---:|---:|---:|---:|---:|
| Workbench / plot / analysis | 69 | 18 | 3 | 4.25 | 3 |
| Library / registry | 28 | 2 | 1 | 1 | 1 |
| Other | 26 | 3.5 | 3 | 1 | 0 |
| Import / rules | 10 | 1 | 1 | 2 | 2 |
| Assets, AFM, work tracker | 17 | 0 | 1 | 0 | 1 |

Workbench shows more to remove: strict plus value 30% (about 21–42%), with merge 37% (about 26–49%), against 15% and 20% for the rest. Groups under 20 items support no proportion.

Source-text inspection tests: 11 sampled; 3 strict, 5 value, 1 merge, 1 keep, 1 rewrite. The group is small, so no proportion is claimed. This is much more removal than the [lifecycle audit's source-text list](TEST_SUITE_LIFECYCLE_AUDIT_SOURCE_TEXT.md) suggested (3 retire candidates of 208); that pass judged assertion lines without searching for other coverage and had no value-retire class.

### Value-retire protection given up

- Retired names staying retired (items 4, 140): reintroduction goes unnoticed. Accepted by the owner through item 4.
- Source-text boundary checks (68, 122, 128), **not yet accepted**: physics or metric names moving into the shared save coordinator; a hardcoded copy of the tick range; a publish entry reappearing in Library sources.
- Minor guarantees: counter increment (1, accepted), tag de-duplication that callers repeat (36), empty-input boundary of a chart lookup (85), determinism of a synthetic fixture generator (145). 36, 85 and 145 are **not yet accepted**.

### Kept only by the protected-area rule, though low-looking

First-pass readers flagged items 21, 29, 73, 101, 106 and 144.

### Weak coverage found (keep, rewrite)

Items 17, 33, 52, 96, 110, 129, 131, 146. Notably 129: RSM colormap restore is exercised only through a test-local restore copy, so production precedence is not reached; 33 describes a function that no longer exists. Item 65 (kept) names more workspaces than it asserts.

### Recommended full reviews (each its own PR, owner approves the list first)

| Order | Category | How to list members | Size | Expected net reduction | Review cost (estimate) |
|---:|---|---|---|---|---|
| 1 | Tests exercising test-local copies | `V4412LegendDragMathTests` (copy helper `plotNormalizedForTest`), `V822RSMRestoreIntegrationTests` and `V823RSMPackRestoreRuntimeTests` (local restore helpers) | about 45 declarations | not estimated; some need rewrite against production instead of deletion | small |
| 2 | Source-text inspection tests | the lifecycle audit's list, rechecked for source reads on current main | about 200 | possibly a large share (8 of 11 sampled retire), not reliably estimable | about 2M first-pass tokens plus verification |
| 3 | Workbench / plot / analysis, by file groups | module file list | about 2,200 | strict plus value about 660, merge about 150 (wide) | about 20–25M first-pass tokens plus verification |

Library, registry, assets and AFM showed little; no full review is recommended for them now. Recheck everything against then-current main after B2. Items 25, 102 and 123 touch files in B2.

### Method, verification and limits (items 31–150)

- First pass: 12 Haiku subagents, 10 items each, in parallel. The main session (Sonnet) then rejudged all 44 retire and merge candidates, seeing the first judgment, so this second reading is not blind. It changed 6: item 85 strict to value; 133, 83, 94, 126 and 135 to Uncertain. For several merge candidates only the sampled test, not every partner, was reread: confirm partners during cleanup.
- Keep judgments were only spot-checked (items 46, 57, 63, 67, 90, 150; no change).
- Probes: baseline of 188 selected tests passed; five probes (Library mutation permission forced on, saved tab key dropped, axis-bound crossing check removed, fixed lower X bound ignored, rule transform ignored) were each detected by retained coverage (items 149, 88, 108, 42, 55). With batch 1, 8 retire candidates are mutation-verified; the rest are judged by reading. The probe copy was restored.
- Cost: first pass about 1.25 million Haiku tokens; the batch took roughly 5–10 minutes of wall time including the probes. Main-session token use was not measured.
- Shared TASK_BOARD: not updated; the existing test cleanup entry should record this audit and the three review categories after B2 updates it.

## Batch 1 results

| Class | Weighted count of 30 | Share | 95% Wilson interval (approximate) |
|---|---:|---:|---|
| Strict retire | 8.5 | 28% | about 15–46% |
| Strict plus value retire | 10.5 | 35% | about 21–53% |
| Merge (net) | 0 confirmed | — | — |
| Uncertain (disputed merges) | 2 | 7% | — |
| Upper bound if Uncertain were all retirable | 12.5 | 42% | — |

By source lines of the sampled declarations (626 lines): strict 115 (18%), strict plus value 129 (21%). Retirable tests are shorter than average in this batch.

Batch 1 only. The owner accepted its two value-retire examples (items 1 and 4) on 2026-12-05.

## Batch 1 per item

"Mutation" means a probe in an isolated copy was detected by the cited remaining coverage; all other judgments are by reading.

| # | Class | Evidence (cited coverage, or protected behavior) |
|---:|---|---|
| 1 | Value retire | Only asserts a one-line selection counter increments. Lost: noticing that the counter stops advancing |
| 2 | Strict retire | A second same-named top-level type, including a private one, is a compile error (checked with `swiftc -typecheck`); `V557PlotRangeResetTests` guards a second reset button; the file path is loaded by another case in the same suite |
| 3 | Keep | Permission failure leaves deletion pending and retryable |
| 4 | Value retire | Guards a retired marker protocol from returning. Lost: its re-declaration with no conformer |
| 5 | Keep | Invalid growth rules are rejected whole |
| 6 | Keep | Zero-change sync review decision |
| 7 | Uncertain | Disputed merge with the neighbouring case 15 (differs by Library value) |
| 8 | Keep | Import sheet cannot close while applying |
| 9 | Keep | Failure without a stage prefix is reported |
| 10 | Keep | Missing drawer error propagates |
| 11 | Strict retire | `V564GlobalPlotDefaultsTests.restoreInteractionAppliesIVStackControls` and `captureRestoreRoundTripsIVTitleTemplate` cover both fields |
| 12 | Keep | Crash recovery at fault points |
| 13 | Uncertain | Disputed merge with sibling v6 round-trip cases |
| 14 | Keep | Non-contributing notes are dropped |
| 15 | Keep | Coordinate counts match matrix dimensions |
| 16 | Keep | Dual-axis title toggle rerenders and restores |
| 17 | Keep (rewrite) | Source-text check of result-header wiring; no behavioral replacement found |
| 18 | Strict retire (mutation) | `V564GlobalPlotDefaultsTests` "merges global plot defaults with local style overrides" |
| 19 | Keep | Database ownership constraints |
| 20 | Keep | Partial phone pickup stays waiting and retries |
| 21 | Keep | Broken Rule Book yields an inert rule set |
| 22 | Keep | Dataset-keyed search hits and title resolution |
| 23 | Strict retire (mutation) | Behavioral `xyRestoreTraceNilAfterRestore` in the same file |
| 24 | Strict retire | `V536CurveDragOrderTests` same hit test; `V400PlotRendererTests` non-empty render |
| 25 | Strict retire | `PR148LVMParserValidRowWindowTests.retainedArraysRemainAligned` asserts the column mapping without a fixture. **File is in B2: recheck before action** |
| 26 | Strict retire, weight 1/2 | Mutual duplicate of `V730SecondaryInputSearchBaselineTests.guard_rtSearchResultsNotInSearchSnapshot`; `rtSearchResults` forwards to the same runtime slot |
| 27 | Strict retire (mutation) | `P0ReadOnlyStartupTests` legacy-layout and missing-root cases |
| 28 | Strict retire | Only assigns and reads a property; `hideTabRow` no longer exists in `Sources/` |
| 29 | Keep | Automatic and manual AFM plot values are identical |
| 30 | Keep | Manual Z-range layout geometry |

## Batch 1 verification and second reading

- Probes (isolated `git archive` copy): baseline of the selected suites passed. Three probes (style overrides written into the manifest; XY restore committing a run trace; read-only snapshot writing the index) each failed both the sampled test and the cited remaining coverage. The copy is scratch material and was not reused.
- Second reading: three Haiku subagents judged 10 items each without seeing the first judgments. Initial agreement 24/30. Disagreements: 7 and 13 (merge or keep: now Uncertain); 11 and 25 (they found coverage the first reader missed; verified and adopted); 24 (they were unsure about render coverage; found in `V400PlotRendererTests`); 26 (merge of three or retire of a duplicate pair: wiring verified, strict preferred by the class order). They also marked items 21 and 29 as kept only by the protected-area rule; the first reader considers both clearly needed.

## Batch 1 cost

About 10 minutes of wall time for the batch, including one isolated build and the probes; far below the brief's 5–10 minutes per item. The three Haiku readers used about 213,000 tokens (40–75 seconds each). The main session's token use was not measured.
