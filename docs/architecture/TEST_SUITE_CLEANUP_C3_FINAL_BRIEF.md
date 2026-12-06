# C3.5 + C3.6 — final test-suite cleanup batch

Owner decision: complete the remaining C3 groups in one PR, using internal parallel task decomposition and one external delivery. Baseline includes merged #295 (56c8e8b7). Apply current [Testing Strategy](TESTING_STRATEGY.md), [sampling audit](TEST_VALUE_SAMPLE_AUDIT.md), [C2 deletion rules](TEST_SUITE_CLEANUP_C2_BRIEF.md), and Deliver. This is the final planned C3 implementation batch, not another standalone audit. C4 (broader Library, Assets, AFM and unrelated tests) remains deferred to ordinary maintenance.

## Inventory and scope
Reconciled [c3-files.tsv](test-value-audit/c3-files.tsv) against C3.1–C3.4 briefs: 92 of 165 original files / 1,273 of 1,990 historical declarations were assigned to preceding groups, including previously retired files. The following 73 files / 717 original declarations are the exact remaining original inventory. Counts are historical, not the current source or executed-case totals. Refresh against actual main; missing or previously retired files are accounted for, not recreated. Do not expand to all subsequently added tests. Read cross-suite coverage as needed; avoid reopening settled C1/C2/C3 decisions.

### C3.5 — Workbench state, selection, analysis lifecycle, persistence (39 original files / 428 original declarations)
- `Tests/SpinLabAppTests/DecodedPlotImageCacheTests.swift`
- `Tests/SpinLabAppTests/PackRestoreNumericDisplayCacheTests.swift`
- `Tests/SpinLabAppTests/SamplePlotsOverviewTests.swift`
- `Tests/SpinLabAppTests/Stage4BAHEManifestTitleCharacterizationTests.swift`
- `Tests/SpinLabAppTests/Stage4BIVManifestTitleCharacterizationTests.swift`
- `Tests/SpinLabAppTests/V310WorkbenchFoundationTests.swift`
- `Tests/SpinLabAppTests/V324ChartIdentityOverwriteTests.swift`
- `Tests/SpinLabAppTests/V330WorkbenchShellContractTests.swift`
- `Tests/SpinLabAppTests/V342WorkbenchResultsReadModelTests.swift`
- `Tests/SpinLabAppTests/V343DeleteWorkbenchResultTests.swift`
- `Tests/SpinLabAppTests/V4111SaveActiveChartToLibraryUseCaseTests.swift`
- `Tests/SpinLabAppTests/V4117AnalysisPackVaultTests.swift`
- `Tests/SpinLabAppTests/V4118RelatedChartsTests.swift`
- `Tests/SpinLabAppTests/V41217MeasurementPlotIndexTests.swift`
- `Tests/SpinLabAppTests/V5114PackRestoreNoTraceCommitTests.swift`
- `Tests/SpinLabAppTests/V515WorkbenchRegistryReadOnlyTests.swift`
- `Tests/SpinLabAppTests/V531SeriesRenderModePersistenceTests.swift`
- `Tests/SpinLabAppTests/V535TabRenderStatePackTests.swift`
- `Tests/SpinLabAppTests/V537AHESearchSnapshotConsumptionTests.swift`
- `Tests/SpinLabAppTests/V537AnalysisLifecycleBoundaryTests.swift`
- `Tests/SpinLabAppTests/V537PackRestoreModuleBoundaryTests.swift`
- `Tests/SpinLabAppTests/V537ThreeOmegaSearchSnapshotConsumptionTests.swift`
- `Tests/SpinLabAppTests/V537WorkbenchSearchMirrorTests.swift`
- `Tests/SpinLabAppTests/V537WorkbenchSelectedHitsSnapshotTests.swift`
- `Tests/SpinLabAppTests/V537WorkbenchSelectionShellTests.swift`
- `Tests/SpinLabAppTests/V537XYSearchSnapshotConsumptionTests.swift`
- `Tests/SpinLabAppTests/V538ChartAssetAuditTests.swift`
- `Tests/SpinLabAppTests/V538WorkbenchInteractionSnapshotFlushTests.swift`
- `Tests/SpinLabAppTests/V538WorkbenchReadinessConsumptionTests.swift`
- `Tests/SpinLabAppTests/V538WorkbenchReadinessProjectionTests.swift`
- `Tests/SpinLabAppTests/V539WorkbenchPersistenceContractClosureTests.swift`
- `Tests/SpinLabAppTests/V556PhaseA7PackRestoreLabelDefaultTests.swift`
- `Tests/SpinLabAppTests/V557TabRenderManagerSnapshotMappingTests.swift`
- `Tests/SpinLabAppTests/V6APackCommonHelpersTests.swift`
- `Tests/SpinLabAppTests/V6BPackRestoreFailureReportingTests.swift`
- `Tests/SpinLabAppTests/V760PackRestoreProtectionTests.swift`
- `Tests/SpinLabAppTests/V85APackPersistenceGapTests.swift`
- `Tests/SpinLabAppTests/WorkbenchFlowPlannerTests.swift`
- `Tests/SpinLabAppTests/WorkbenchSingleSelectionModeTests.swift`

### C3.6 — remaining plotting, legends, series, labels and overlays (34 original files / 289 original declarations)
- `Tests/SpinLabAppTests/PlotSystemLegendDisplayStateRegressionTests.swift`
- `Tests/SpinLabAppTests/PlotSystemSeriesControlModelRegressionTests.swift`
- `Tests/SpinLabAppTests/SeriesVisualPlannerTests.swift`
- `Tests/SpinLabAppTests/ThreeOmegaScalingMathLabelTests.swift`
- `Tests/SpinLabAppTests/V322UnifiedPlotDefaultRenderTests.swift`
- `Tests/SpinLabAppTests/V323AHESeriesOrderTests.swift`
- `Tests/SpinLabAppTests/V5111AlignXYSeriesOrderUseCaseTests.swift`
- `Tests/SpinLabAppTests/V5117WorkbenchPlotDisplayVocabularyTests.swift`
- `Tests/SpinLabAppTests/V5118ThreeOmegaLabelMigrationRegressionTests.swift`
- `Tests/SpinLabAppTests/V531SeriesRenderModeTests.swift`
- `Tests/SpinLabAppTests/V534LegendDimensionResolverTests.swift`
- `Tests/SpinLabAppTests/V554XYRotationRunTraceAxisLabelTests.swift`
- `Tests/SpinLabAppTests/V556IVLabelMigrationRegressionTests.swift`
- `Tests/SpinLabAppTests/V556XYRotationLabelMigrationRegressionTests.swift`
- `Tests/SpinLabAppTests/V557AHESeriesMetadataBuilderTests.swift`
- `Tests/SpinLabAppTests/V557SeriesControlRefreshTransactionTests.swift`
- `Tests/SpinLabAppTests/V557ThreeOmegaRunTraceAxisLabelTests.swift`
- `Tests/SpinLabAppTests/V558AHEMagneticFieldDisplayMigrationTests.swift`
- `Tests/SpinLabAppTests/V558CompositeLegendTests.swift`
- `Tests/SpinLabAppTests/V558LegendResolverOwnershipTests.swift`
- `Tests/SpinLabAppTests/V563SeriesVisualPlannerSourceInspectionTests.swift`
- `Tests/SpinLabAppTests/V563ThreeOmegaFieldSweepSeriesOrderTests.swift`
- `Tests/SpinLabAppTests/V563ThreeOmegaRAHESeriesOrderTests.swift`
- `Tests/SpinLabAppTests/V563XYRxxSeriesOrderTests.swift`
- `Tests/SpinLabAppTests/V563XYRxySeriesOrderTests.swift`
- `Tests/SpinLabAppTests/V565HiddenSeriesStackingTests.swift`
- `Tests/SpinLabAppTests/V565IVSeriesOrderTests.swift`
- `Tests/SpinLabAppTests/V740AnalysisOverlayBaselineTests.swift`
- `Tests/SpinLabAppTests/V740AnalysisOverlayRuntimeTests.swift`
- `Tests/SpinLabAppTests/V78BPlotSystemBoundaryTests.swift`
- `Tests/SpinLabAppTests/V78EPlotSystemStructuralBoundaryTests.swift`
- `Tests/SpinLabAppTests/WorkbenchCopyPNGDirectCopyTests.swift`
- `Tests/SpinLabAppTests/WorkbenchPlotSeriesOverlayTests.swift`
- `Tests/SpinLabAppTests/WorkbenchSeriesOrderPanelChipDisplayTests.swift`

## Execution
- Use approximately 10–12 inexpensive read-only parallel screeners (e.g. Haiku), partitioned by related behavior and balanced by size. One integrator rechecks removal/merge candidates and implements coordinated changes. Reuse the prior ledger and accepted evidence; do not have the integrator reread every uncontroversial Keep case, conduct blind re-rating, demand per-test owner approval, or create a separate local approval gate. Internal task decomposition is not separate PR delivery.
- Delete obsolete, demonstrably duplicate, tautological and accepted low-value tests. Consolidate only when materially simpler; do not chase declaration counts by costly mechanical parameterization. Strengthen meaningful weak/false-pass tests when cheap using real existing production paths. Keep or document important uncertain cases. Preserve distinct negative and boundary cases, scientific correctness, units, provenance, data safety, compatibility, actual render output, selection/action wiring, tab/pack state, failure reporting and durable ownership/architecture. Do not assume different code paths are equivalent merely because names or assertions look similar. No product changes, new test infrastructure or governance.
- Preserve effective C1 restore coverage, #288 scientific regression tests, merged RT/measurement semantics, V564 chartStyleOverrides manifest-purity protection and required Controls Contract/B5 checks. Check current selectors and guard references before removal/rename; minimal necessary maintenance only.
- Targeted follow-ups from earlier batches, not a new broad review: V710 arrow reorder imitation — retire if equivalent production coverage exists, otherwise test actual production action where accessible; V41216ThreeOmegaPlotRendererTests weak nonempty fit-extension/legend assertions — improve where cheap; IV restore repeated fixtures — consolidate only if useful; check previously noted 3ω/Dual Axis fixed-axis and lineWidth override coverage where relevant, adding a discriminating direct assertion only if justified. Inspect the remaining Heatmap schema-version protection concern from #294 if the existing persistence fixtures do not already pin compatibility; do not introduce schema changes. Consider #284 Clear Selected at the real selection operation if cheap; report separately if UI wiring itself remains untested. These targeted exceptions may touch previously assigned files, but do not repeat their full audits. The four unused controls and tab persistence differences in #284 require separate product decisions; no product deletion or behavior change here. Record genuinely unresolved gaps with concrete evidence and reconsideration triggers in existing TASK_BOARD.
- Do not force an expensive rewrite or open another C3 cleanup PR for low-return leftovers. If a real material product defect is found, isolate evidence and request a separate scoped decision rather than altering product behavior under this brief. If any genuinely blocking issue requires splitting delivery, report why, not merely size. Otherwise one unified PR and ordinary whole-batch review. No arbitrary deletion quota.

## Verification and closeout
Apply current four-stage verification policy: register required Deliver checks up front; reuse trustworthy baseline evidence; diagnose directly without unnecessary full baselines or intermediate pushes; stabilize before exact-HEAD acceptance. For this multi-suite batch run full swift test (normally once on final committed HEAD), check_required_actions.sh and applicable controls/guard/script checks. Record intermittent failures, explicit skips, and actual limitations per current Testing Strategy; do not waive registered checks. Revalidate after material changes. No GUI acceptance for test-only changes merely by habit. Draft handoff may report CI pending truthfully where allowed; do not claim mergeable before required checks/review.

Report current group counts and combined net declaration/LOC deltas, retired/merged/rewritten/kept/deferred dispositions with compact concrete surviving coverage and protection relinquished, executed-case changes where available, actual elapsed time and approximate screening tokens where available. A declaration reduction is not proof of runtime/compile speedup. Reconcile all 73 original files (including already absent ones), report any deliberately deferred high-value concerns, and update the existing shared TASK_BOARD cleanup entry, preserving unrelated changes. If inaccessible, specify exact update for the local agent. Report DocFlow/tool failures if any, without expanding into tool fixes. Once this PR merges, close the planned C3 cleanup scope; normal test lifecycle policy remains in force. Do not claim all repository tests have been audited or all coverage gaps eliminated. No separate tracker. Test/docs-only plus necessary reference/selector maintenance, no-release. Draft until normal acceptance.
