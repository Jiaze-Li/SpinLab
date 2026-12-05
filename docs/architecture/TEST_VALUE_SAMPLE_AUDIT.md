# Test suite value audit — running report

Method and rules: [brief](TEST_SEMANTIC_REDUNDANCY_SAMPLE_BRIEF.md). Pinned revision `5f847250`. This is a dated audit record, not a deletion list or a debt tracker. **Progress: batch 1 of up to 5 (items 1–30).**

## Population and order

- 4,542 compiled declarations in 432 files; `swift test list` at the pinned revision also lists 4,542 (counts compared, not a name-by-name diff). 9 declarations in the two files disabled by `PORT_TESTS_TO_NEW_RULEBOOK_API` are excluded. Python and script tests are outside the population.
- Order: declarations sorted by path and line, shuffled with Python 3.11 `random.Random(278)`. Generator: [enumerate.py](test-value-audit/enumerate.py) (run from the repository root with an output directory). Full order: [shuffled.tsv](test-value-audit/shuffled.tsv) (number, path under `Tests/SpinLabAppTests/`, line, name).

## Batch 1 results

| Class | Weighted count of 30 | Share | 95% Wilson interval (approximate) |
|---|---:|---:|---|
| Strict retire | 8.5 | 28% | about 15–46% |
| Strict plus value retire | 10.5 | 35% | about 21–53% |
| Merge (net) | 0 confirmed | — | — |
| Uncertain (disputed merges) | 2 | 7% | — |
| Upper bound if Uncertain were all retirable | 12.5 | 42% | — |

By source lines of the sampled declarations (626 lines): strict 115 (18%), strict plus value 129 (21%). Retirable tests are shorter than average in this batch.

**Early and wide.** Intervals reflect sampling only, not judgment. No module or kind concentration is claimed at 30 items. Value-retire examples await owner acceptance.

## Per item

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

## Verification and second reading

- Probes (isolated `git archive` copy): baseline of the selected suites passed. Three probes (style overrides written into the manifest; XY restore committing a run trace; read-only snapshot writing the index) each failed both the sampled test and the cited remaining coverage. The copy is scratch material and was not reused.
- Second reading: three Haiku subagents judged 10 items each without seeing the first judgments. Initial agreement 24/30. Disagreements: 7 and 13 (merge or keep: now Uncertain); 11 and 25 (they found coverage the first reader missed; verified and adopted); 24 (they were unsure about render coverage; found in `V400PlotRendererTests`); 26 (merge of three or retire of a duplicate pair: wiring verified, strict preferred by the class order). They also marked items 21 and 29 as kept only by the protected-area rule; the first reader considers both clearly needed.

## Cost

About 10 minutes of wall time for the batch, including one isolated build and the probes; far below the brief's 5–10 minutes per item. The three Haiku readers used about 213,000 tokens (40–75 seconds each). The main session's token use was not measured.
