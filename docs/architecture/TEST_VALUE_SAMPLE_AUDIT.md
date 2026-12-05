# Test suite value audit — running report

Method and rules: [brief](TEST_SEMANTIC_REDUNDANCY_SAMPLE_BRIEF.md). Pinned revision `5f847250`. This is a dated audit record, not a deletion list or a debt tracker. **Progress: all 5 batches done (items 1–150).** Per-item class and evidence: [results.tsv](test-value-audit/results.tsv).

## Population and order

- 4,542 compiled declarations in 432 files; `swift test list` at the pinned revision also lists 4,542 (counts compared, not a name-by-name diff). 9 declarations in the two files disabled by `PORT_TESTS_TO_NEW_RULEBOOK_API` are excluded. Python and script tests are outside the population.
- Order: declarations sorted by path and line, shuffled with Python 3.11 `random.Random(278)`. Generator: [enumerate.py](test-value-audit/enumerate.py) (run from the repository root with an output directory). Full order: [shuffled.tsv](test-value-audit/shuffled.tsv) (number, path under `Tests/SpinLabAppTests/`, line, name).

## Final results (150 of 4,542)

| Class | Net count of 150 | Share | 95% Wilson interval (approximate) | Scaled to 4,542 |
|---|---:|---:|---|---|
| Strict retire | 24.0 | 16% | 11–23% | about 730 (500–1,030) |
| Strict plus value retire | 29.0 | 19% | 14–26% | about 880 (630–1,200) |
| Merge, net reduction | 6.2 | 4% | 2–9% | about 190 (90–390) |
| Strict, value and merge | 35.2 | 23% | 17–31% | about 1,060 (790–1,400) |
| Uncertain | 12 | 8% | 5–13% | about 360 (210–610) |
| Upper bound with all Uncertain retirable | 47.2 | 31% | 25–39% | about 1,430 (1,120–1,780) |

- Source lines of the sampled test declarations (2,907): strict 334 (12%), plus value 372 (13%), plus net merge 467 (16%); Uncertain 238. This excludes helpers and file overhead. Executed-case effect was not measured; merging by parameterizing reduces declarations, not executed cases.
- Intervals reflect sampling only, not judgment. Strict and merge are likely lower bounds because single-test searches miss overlap.
- Scaled figures are estimates, not a deletion list for uninspected tests. No speedup is claimed.

| After items | Strict | Strict plus value | Strict, value and merge | Uncertain | Strict in that batch alone |
|---:|---:|---:|---:|---:|---:|
| 30 | 28% | 35% | 35% | 7% | 28% |
| 60 | 22% | 26% | 29% | 5% | 17% |
| 90 | 21% | 24% | 27% | 6% | 17% |
| 120 | 16% | 19% | 23% | 7% | 3% |
| 150 | 16% | 19% | 23% | 8% | 15% |

Batch 1 was high; use the 150-item figures.

### Where it is (descriptive)

Groups and source-text flags are the `group` and `source_text` columns of [results.tsv](test-value-audit/results.tsv), produced by [classify.py](test-value-audit/classify.py) from file names and a text pattern, so both are approximate.

| Group | Sampled | Strict | Value | Merge (net) | Uncertain |
|---|---:|---:|---:|---:|---:|
| Workbench / plot / analysis | 69 | 17.5 | 2 | 4.2 | 3 |
| Library / registry | 28 | 2 | 1 | 0.5 | 2 |
| Other | 26 | 3.5 | 1 | 1 | 0 |
| Import / rules | 10 | 1 | 0 | 0.5 | 6 |
| Assets, AFM, work tracker | 17 | 0 | 1 | 0 | 1 |

Workbench shows more to remove: strict plus value 28% (about 19–40%), with merge 34% (about 24–46%), against 12% (6–21%) and 14% (8–23%) for the rest. The split was chosen after sampling and the intervals nearly touch or slightly overlap. Groups under 20 items support no proportion.

Source-text inspection tests: 11 sampled; 3 strict, 2 value, 4 keep, 1 rewrite, 1 uncertain. The group is small, so no proportion is claimed. This is still more removal than the [lifecycle audit's source-text list](TEST_SUITE_LIFECYCLE_AUDIT_SOURCE_TEXT.md) suggested (3 retire candidates of 208); that pass judged assertion lines without searching for other coverage and had no value-retire class.

### Value-retire protection given up

- Retired names staying retired (items 4, 140): reintroduction goes unnoticed.
- Minor guarantees (items 1, 85, 145): counter increment, empty-input boundary of a chart lookup, determinism of a synthetic fixture generator. Items 85 and 145 are classed under the scale the owner accepted for item 1.
- Still-valid architecture constraints are **kept** by owner decision: items 68 (physics ownership outside the shared save coordinator), 122 (single source of the tick range; agent judgment under the same rule) and 128 (where the publish entry belongs). They were first judged value retire; figures above reflect Keep.

### Kept only by the protected-area rule, though low-looking

Six of 150 were flagged by a small-model reader: items 21, 29, 73, 101, 106 and 144. This is one reader's flag, not an exhaustive review.

### Weak coverage found (keep, rewrite)

Items 17, 33, 52, 96, 110, 129, 131, 146. Notably 129: RSM colormap restore is exercised only through a test-local restore copy, so production precedence is not reached; 33 describes a function that no longer exists. Item 65 (kept) names more workspaces than it asserts, and the second reader found that the search-preservation half of item 94 cannot fail.

### Recommended full reviews

| Order | Category | How to list members | Size | Expected net reduction | Review cost (estimate) |
|---:|---|---|---|---|---|
| 1 | Tests exercising test-local copies | tests calling `plotNormalizedForTest` in `V4412LegendDragMathTests` (6 of 11), `restoreHeatmap` in `V822RSMRestoreIntegrationTests` (10 of 13), `restoreFromPackConfig` in `V823RSMPackRestoreRuntimeTests` (13 of 21) | 29 declarations; the other tests in these files are not this category | not estimated; some need rewrite against production instead of deletion | small |
| 2 | Source-text inspection tests | the lifecycle audit's list, rechecked for source reads on current main | about 200 | possibly a large share (5 of 11 sampled retire or merge), not reliably estimable | about 2M first-pass tokens plus verification |
| 3 | Workbench / plot / analysis, by file groups | [c3-files.tsv](test-value-audit/c3-files.tsv), 165 files | 1,990 declarations | strict plus value about 560, merge about 120 (wide) | about 20M first-pass tokens plus verification |

The categories overlap, so their yields and costs do not simply add. Library, registry, assets and AFM showed little; no full review is recommended for them now. Recheck everything against then-current main after B2. Items 25, 102 and 123 touch files in B2. Item 138 relies on `V823` coverage that itself uses a local restore helper; recheck it in category 1 before removing either.

### Agreed follow-up (owner decisions, 2026-12-05)

Cleanup is not part of this PR. After this audit is accepted and merged, work proceeds in separate PRs, auditing and removing batch by batch in order of expected benefit:

| Stage | Scope | Decision |
|---|---|---|
| C1 | category 1: tests exercising test-local copies (discussed as about 45; corrected to 29) | review all |
| C2 | category 2: about 200 source-text tests | review all |
| C3 | category 3: Workbench, plot and analysis (discussed as about 2,200; listed as 1,990) | review by feature group |
| C4 | Library, Assets, AFM and the rest | deferred; maintain during ordinary development |

- No fixed stop threshold. Weigh lines actually removed, maintenance cost, review cost and serious ineffective coverage found; a share around 15% is only a prompt to reassess, and one low group says little about the next.
- The owner does not approve tests one by one. Strict redundancy needs agent evidence plus an independent reviewer. Low-value candidates follow the accepted scale above. Unclear questions of scientific correctness, data safety or product architecture go to the owner.
- A reduction of roughly 700–900 declarations was considered worth pursuing; it is an estimate, not a target. After the second reading, category 3 alone suggests about 700 with wide error, so expect the low end.
- The existing test lifecycle policy stays as is: no new tools, quotas or governance process.

### Method, verification and limits (items 31–150)

- First pass: 12 Haiku subagents, 10 items each, in parallel. The main session (Sonnet) rejudged all 44 retire and merge candidates, seeing the first judgment, and changed 6 (item 85 strict to value; 133, 83, 94, 126 and 135 to Uncertain).
- Independent second reading: two further Sonnet readers, without access to earlier judgments or this report, judged all 36 retire and merge candidates then standing among items 31–150, mixed with 6 other items (59, 68, 90, 94, 122, 133; none judged removable). Of the 36, 31 were again judged removable or mergeable and 22 matched class and weight exactly. The 5 they would keep or rewrite (36, 82, 102, 113, 137) are now Uncertain. Strict-versus-merge differences take the smaller net reduction; 92 uses the smaller merge group and 108 a symmetric weight. Only 6 non-candidates were mixed in, so the reading was not fully blind to selection.
- Keep judgments were otherwise only spot-checked (items 46, 57, 63, 67, 90, 150; no change).
- Search records: rows give the cited coverage or the main absence claim, not a full log of searches, short of what the brief asks. For several merge candidates not every partner was reread: confirm partners during cleanup.
- Probes: baseline of 188 selected tests passed; five probes (Library mutation permission forced on, saved tab key dropped, axis-bound crossing check removed, fixed lower X bound ignored, rule transform ignored) were each detected by retained coverage (items 149, 88, 108, 42, 55). With batch 1, 8 retire candidates are mutation-verified; the rest are judged by reading. The probe copy was restored.
- Cost: first pass about 1.25 million Haiku tokens; the two second readers about 0.37 million Sonnet tokens. Main-session token use was not measured.
- Shared TASK_BOARD: not updated; the existing test cleanup entry should record this audit and stages C1–C4 after B2 updates it.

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
