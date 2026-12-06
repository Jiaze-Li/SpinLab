# C3.2 — RSM and Heatmap test cleanup

Resume C3 after merged C3.1 #286 and scientific regression fix #288. Follow current [Testing Strategy](TESTING_STRATEGY.md), [sampling audit](TEST_VALUE_SAMPLE_AUDIT.md), [C2 owner-confirmed deletion rules](TEST_SUITE_CLEANUP_C2_BRIEF.md), and the economical batch method used in [C3.1](TEST_SUITE_CLEANUP_C3_1_BRIEF.md). Implement a bounded cleanup; do not create a separate audit or governance process.

## Scope
The following 15 files account for 286 declarations in the original [C3 inventory](test-value-audit/c3-files.tsv), not the current count. Recount on the branch's actual main baseline, noting prior C1/C2 deletions/rewrites. Review remaining declarations and cross-suite redundancy; do not reopen settled decisions. In particular, C1 already replaced local restore copies in V822/V823 with real production coverage. Preserve those effective regression guarantees.

- `Tests/SpinLabAppTests/HeatmapGwyddionPaletteAndLayoutTests.swift`
- `Tests/SpinLabAppTests/HeatmapPlotLayoutAspectTests.swift`
- `Tests/SpinLabAppTests/HeatmapSharedRowsLayoutTests.swift`
- `Tests/SpinLabAppTests/V3iRSMTextLoaderMigrationTests.swift`
- `Tests/SpinLabAppTests/V559RSMVocabularyLabelMigrationTests.swift`
- `Tests/SpinLabAppTests/V820HeatmapCanvasSmokeTests.swift`
- `Tests/SpinLabAppTests/V820HeatmapRenderPathTests.swift`
- `Tests/SpinLabAppTests/V820RSMHeatmapPayloadBuilderTests.swift`
- `Tests/SpinLabAppTests/V820RSMWorkflowWiringTests.swift`
- `Tests/SpinLabAppTests/V821RSMPackStateTests.swift`
- `Tests/SpinLabAppTests/V822RSMRestoreIntegrationTests.swift`
- `Tests/SpinLabAppTests/V823RSMPackRestoreRuntimeTests.swift`
- `Tests/SpinLabAppTests/V824RSMSaveToLibraryTests.swift`
- `Tests/SpinLabAppTests/V825HeatmapTabRenderStatePersistenceTests.swift`
- `Tests/SpinLabAppTests/VHeatmapZDomainTests.swift`

Split the read-only screening into related groups (RSM ingestion/payload and wiring, heatmap render/layout/ranges, pack/save/restore). V820HeatmapRenderPathTests is large; divide its review by behavior if useful. Read relevant surviving coverage outside the group, but do not broaden implementation to unrelated Cartesian, AFM, Workbench or Library suites. #280 has merged; check actual current product contracts and active PR overlap before editing. #284's remaining items are not automatically in scope.

## Implementation and safety
- Use parallel inexpensive read-only screening where available, then one integrator to verify and implement candidates. Prefer concrete group-level rationale and existing production-path coverage. No blind re-rating, per-test owner approval, compulsory mutation per item or new local review gate. Normal whole-batch independent review through Deliver/PRBot is sufficient where applicable.
- Retire demonstrably obsolete, duplicate, compile-only echoes and genuinely low-value checks under the accepted scale; consolidate shared assertions where useful. Parameterize without discarding meaningful cases. Rewrite only important weak coverage with an economical direct check. Keep uncertain checks when verification or replacement is disproportionate. No deletion quota.
- Preserve scientific interpretation of RSM coordinates/planes, detector selection, units, gridding and missing/invalid points, orientation, intensity normalization, log/linear scales and non-positive values, Z-domain limits and percentiles, colormap precedence, export text/style and actual rendering guarantees. Preserve save/restore, data/provenance identity, failure reporting, display-versus-scientific state separation and important architecture boundaries. Distinct data paths and numerical edge cases are not duplicates merely because their fixtures or assertions look alike.
- C3.1 recorded weak coverage of the separate `HeatmapPlotLayout.niceTicks` implementation. Within the relevant existing tests, inspect actual tick behavior and current coverage. If a material gap can be closed cheaply, add/strengthen a direct behavior assertion with meaningful expected values and a discriminating negative check where useful. Do not assume that heatmap and Cartesian must share a tick algorithm; do not unify or refactor product code under this task. Record any remaining gap or real defect in the existing shared TASK_BOARD entry with evidence and trigger.
- Reuse existing test helpers/fixtures. Keep asynchronous restore checks tied to actual completion, isolated from user data; preserve fail-closed missing/empty fixtures and explicit optional skips. Follow current MainActorPolling guidance where applicable. No new infrastructure or test-only production API. No product changes; report actual defects/ambiguous scientific semantics for separate scoped decisions. Verify selectors, guard trigger paths and documentation references when deleting/moving suites, preserving B5's fail-closed CI behavior.

## Verification and reporting
Use the CURRENT four-stage verification policy: register required Deliver checks up front; diagnose directly, reuse trustworthy baseline evidence, avoid unnecessary intermediate pushes and duplicate builds, stabilize before exact-HEAD final checks. Run full swift test at final closeout for this multi-suite cleanup, normally once, plus applicable guard/script checks and check_required_actions.sh. Record failures as required by current Testing Strategy, including intermittent ones, and do not conceal them through retries. Revalidate after relevant changes; no unrelated mandatory checks or GUI acceptance added merely for test-only edits. Draft handoff may report CI pending where Deliver allows; do not represent it as mergeable.

Report refreshed inventory, net declarations and LOC, retire/merge/rewrite/keep/defer counts, meaningful executed-case changes versus parameterized declarations, surviving coverage, any protection intentionally relinquished, and material findings. Record actual implementation/verification time and first-pass token cost if available; no claimed speedup without comparable measurements. Update canonical shared TASK_BOARD with completed group and follow-ups, respecting unrelated local changes. Test/docs-only plus necessary selector/reference maintenance; no-release. Keep Draft pending normal implementation and acceptance.
