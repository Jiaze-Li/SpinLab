# C3.3 — shared plot controls and appearance tests

Continue C3 after merged C3.1 #286, scientific regression fix #288 and C3.2 #293. Apply current [Testing Strategy](TESTING_STRATEGY.md), [sample audit](TEST_VALUE_SAMPLE_AUDIT.md), [C2 owner-confirmed deletion rules](TEST_SUITE_CLEANUP_C2_BRIEF.md) and the economical batch method in [C3.1](TEST_SUITE_CLEANUP_C3_1_BRIEF.md). This is bounded implementation, not another statistical study.

## Scope
These 17 files (an 18th, V78CPlotRangeResetArchitectureTests, was already retired in 84b6ef3b) account for 286 declarations in the original [C3 inventory](test-value-audit/c3-files.tsv), not the current count. Recount on the actual main baseline; #282 already consolidated many source-text checks in these files. Do not repeat settled C2 decisions. Examine remaining declarations and cross-suite redundancy.

- `Tests/SpinLabAppTests/ControlsContractRegistryTests.swift`
- `Tests/SpinLabAppTests/ControlsRepeatedRowAndCompactMenuTests.swift`
- `Tests/SpinLabAppTests/ControlsRestoreTests.swift`
- `Tests/SpinLabAppTests/ControlsSurfaceLayoutTests.swift`
- `Tests/SpinLabAppTests/ControlsSurfaceWorkflowTests.swift`
- `Tests/SpinLabAppTests/ControlsWorkflowAdapterTests.swift`
- `Tests/SpinLabAppTests/PlotSystemAppearanceAndRangeTests.swift`
- `Tests/SpinLabAppTests/V323PlotParameterOverrideTests.swift`
- `Tests/SpinLabAppTests/V328PlotUXFreezeTests.swift`
- `Tests/SpinLabAppTests/V557PlotRangeResetTests.swift`
- `Tests/SpinLabAppTests/V557StandardXYSharedTypographyTitleTests.swift`
- `Tests/SpinLabAppTests/V564GlobalPlotDefaultsTests.swift`
- `Tests/SpinLabAppTests/V567TitleVisibilitySchemaTests.swift`
- `Tests/SpinLabAppTests/V568TitleVisibilityRendererLayoutTests.swift`
- `Tests/SpinLabAppTests/V569TitleVisibilityUIInteractionTests.swift`
- `Tests/SpinLabAppTests/V710PlotControlsMigrationTests.swift`
- `Tests/SpinLabAppTests/V78CPlotControlsSpecializationTests.swift`

Organize inexpensive parallel screening by related behavior: controls registry/surface/adapter and shared ownership; plot appearance, range reset and defaults/overrides; title visibility and layout. One integrator verifies candidates and performs edits. Read equivalent coverage outside this group when needed but avoid expanding the implementation scope to other workflows, selection, save/restore, rendering or heatmap suites. Verify current main and active PR overlap before starting; preserve #280's merged RT work and #293's resolved heatmap cases.

## Decisions
- Retire demonstrably duplicate, obsolete, compile-enforced echoes and accepted low-value checks. Consolidate common cases where it actually reduces maintenance; parameterize without losing meaningful branches. Do not chase another 10–15 declarations through expensive mechanical rewrites or cosmetically consolidate already clear tests.
- Keep meaningful Controls Contract guarantees, shared ownership, scientific axis/range/units semantics, default/local override precedence, title visibility and actual rendered layout, interaction wiring for important operations, and display-versus-persisted-data separation. In particular, preserve the actual `chartStyleOverrides` manifest-purity protection in V564 verified during #286; distinguish different render paths and state lifecycles. Do not weaken checks for publication/export style requirements or genuine regressions.
- Apply the accepted C2 rules to incidental styling, retired implementation spellings and easily noticed/fixed non-critical UI, not to core actions or data semantics. If a high-value assertion can falsely pass (e.g. nil/empty checks), strengthen it using existing production APIs and helpers when inexpensive, rather than recording an avoidable weak assertion again. Important uncertain protection stays. Use targeted negative evidence for meaningful uncertain replacements; no per-test mandatory mutation, blind rating, separate candidate approval or new review gate.
- Issue #284 lists four possibly unused controls. In this group, opportunistically check whether the finding still holds using current references; record evidence or supersession in the existing task board / issue reference. Do not delete production UI code or broaden into product refactoring without separately scoped authorization. Clear Selected and the tab-persistence difference remain separate follow-ups.
- No product changes, new test infrastructure, new governance, or arbitrary deletion quota. Preserve existing C1/C2/C3 coverage and test isolation. Review selector/guard references whenever retiring or moving suites; retain required Controls Contract and other CI checks, including B5 fail-closed behavior. If a real product bug or unresolved scientific/design contract is found, record reproducible evidence and the smallest appropriate follow-up.

## Verification
Follow the current four-stage plan. Register required Deliver acceptance checks up front; reuse valid baseline evidence; diagnose directly without intermediate pushes or unnecessary full baselines. Batch fixes to convergence, then run full swift test on exact final committed HEAD (normally once for this multi-suite task), check_required_actions.sh and applicable Controls Contract/script/guard checks. Do not waive registered acceptance. Log actual failures (including intermittent failures) under current Testing Strategy; fix and revalidate as required. No unrelated mandatory checks, GUI infrastructure or additional independent local review gate beyond existing project/Deliver requirements. Draft handoff may report pending CI accurately where allowed.

Report refreshed inventory, net declaration and source LOC reductions, retired/merged/rewritten/kept/deferred cases, actual executed-case changes versus declaration consolidation, surviving protection and relinquished checks, important gaps, and measured wall time / token use if available. Do not claim speedup without measurement. Compare actual maintenance benefit and effort with C3.1/C3.2 before choosing the next group. Update existing shared TASK_BOARD entry with completed group and outstanding follow-ups, respecting unrelated changes. Keep #284 open until its individual remaining items are resolved. Test/docs-only plus necessary selector/reference maintenance; no-release. Keep Draft until implementation and acceptance evidence complete.
