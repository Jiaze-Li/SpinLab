# C3.4 — scientific workflow test cleanup

Continue the bounded C3 cleanup after merged #294. Owner decision: finish the remaining C3 inventory in three PRs (C3.4–C3.6), using parallel inexpensive screening rather than more small delivery batches. Follow the current [Testing Strategy](TESTING_STRATEGY.md), [sampling audit](TEST_VALUE_SAMPLE_AUDIT.md), [C2 deletion rules](TEST_SUITE_CLEANUP_C2_BRIEF.md) and Deliver. This is implementation, not another standalone audit.

## Scope and remaining plan
Reconciled against the original [C3 inventory](test-value-audit/c3-files.tsv): 54 of 165 original files (855 of 1,990 original declarations) were assigned to C3.1–C3.3, including the already-retired V78CPlotRangeResetArchitectureTests. The 111 remaining original files contained 1,135 declarations. These are historical inventory counts, not current source or executed-test counts.

C3.4 covers 38 original files / 418 original declarations, focused on AHE, 3ω, XY and IV scientific analysis/ingestion. The remaining 73 files / 717 original declarations are reserved for C3.5 (Workbench state, selection, analysis lifecycle and persistence) and C3.6 (remaining plotting, series, legend and other Workbench tests). Recount on actual current main; avoid redoing C1/C2/C3.1–3.3 decisions. Do not enlarge scope merely because more tests have been added since the original audit.

- `Tests/SpinLabAppTests/AHEStackGapTests.swift`
- `Tests/SpinLabAppTests/AngularFitModuleTests.swift`
- `Tests/SpinLabAppTests/IVAngleDependenceIntegrationTests.swift`
- `Tests/SpinLabAppTests/IVAngleDependenceModuleTests.swift`
- `Tests/SpinLabAppTests/IVAngularFitIntegrationTests.swift`
- `Tests/SpinLabAppTests/IVAngularPlotToggleLogicTests.swift`
- `Tests/SpinLabAppTests/PowerLawFitModuleTests.swift`
- `Tests/SpinLabAppTests/Task12AHECandidateTests.swift`
- `Tests/SpinLabAppTests/Task12AHEStoreCandidateTests.swift`
- `Tests/SpinLabAppTests/ThreeOmegaDeviceAngleParserTests.swift`
- `Tests/SpinLabAppTests/ThreeOmegaRAHEMethodTabCoverageTests.swift`
- `Tests/SpinLabAppTests/ThreeOmegaRAHEVsDeviceManifestTests.swift`
- `Tests/SpinLabAppTests/ThreeOmegaRAHEVsDeviceRendererTests.swift`
- `Tests/SpinLabAppTests/ThreeOmegaUniformGapOffsetTests.swift`
- `Tests/SpinLabAppTests/V321AHEIngestionAxisDetectionTests.swift`
- `Tests/SpinLabAppTests/V331AHEWorkspaceViewExtractionTests.swift`
- `Tests/SpinLabAppTests/V333AHEWorkspaceStoreIsolationTests.swift`
- `Tests/SpinLabAppTests/V3cIVMeasurementMigrationTests.swift`
- `Tests/SpinLabAppTests/V3dThreeOmegaMeasurementMigrationTests.swift`
- `Tests/SpinLabAppTests/V3eXYRotationMeasurementMigrationTests.swift`
- `Tests/SpinLabAppTests/V3hXYRotationDATMigrationTests.swift`
- `Tests/SpinLabAppTests/V400ThreeOmegaTests.swift`
- `Tests/SpinLabAppTests/V4112ThreeOmegaV3MethodTests.swift`
- `Tests/SpinLabAppTests/V4116ThreeOmegaRAHETests.swift`
- `Tests/SpinLabAppTests/V41216ThreeOmegaPlotRendererTests.swift`
- `Tests/SpinLabAppTests/V41216ThreeOmegaScalingUseCaseTests.swift`
- `Tests/SpinLabAppTests/V413AHEMultiSeriesExtractionTests.swift`
- `Tests/SpinLabAppTests/V413ThreeOmegaFitUseCaseTests.swift`
- `Tests/SpinLabAppTests/V420XYRotationTests.swift`
- `Tests/SpinLabAppTests/V5111ExtractAHEMetricsUseCaseTests.swift`
- `Tests/SpinLabAppTests/V5114AHEMetricSourceTests.swift`
- `Tests/SpinLabAppTests/V5115ThreeOmegaWorkspaceStoreCharacterizationTests.swift`
- `Tests/SpinLabAppTests/V556AHELabelKeyBoundaryRegressionTests.swift`
- `Tests/SpinLabAppTests/V557IVPowerLawFitIntegrationTests.swift`
- `Tests/SpinLabAppTests/V564ThreeOmegaMagneticFieldStorageUnitTests.swift`
- `Tests/SpinLabAppTests/V566AHEOrdinaryHallCorrectionTests.swift`
- `Tests/SpinLabAppTests/V568AHEIdentityRoutingAdversarialTests.swift`
- `Tests/SpinLabAppTests/V81IVParserChannelMappingTests.swift`

Read related coverage outside this group where useful. In particular, #288's new scientific regression tests and #280's RT/measurement semantics work are valuable existing coverage, not cleanup targets. Verify current main and concurrent PR overlap; no separate broad RT, AFM, Assets or Library audit.

## Implementation
- Use roughly 6–8 parallel read-only inexpensive screeners (e.g. Haiku), partitioned by workflow and behavior; split large groups as useful. One integrator checks removal/merge candidates against actual current contracts and surviving coverage, then applies edits. Do not make the integrator re-read every uncontroversial Keep item, repeat blind rating, seek individual approvals or create a separate candidate approval gate. Review the actual candidate as a single batch under normal Deliver/PRBot rules.
- Retire obsolete, truly duplicate, compile-enforced/tautological and accepted low-value tests. Merge only when the result is materially simpler; parameterized case count is not the same as declaration count. Avoid low-return mechanical merges. Strengthen an existing meaningful false-pass or weak assertion when inexpensive; otherwise keep or record the gap with its evidence. Use targeted negative checks for important uncertain replacement coverage, not per-item compulsory mutations.
- Scientific protection takes priority: actual physics formulas/fits, units and conversion, field/angle sign and orientation, measurement-channel mapping, source parsing and failure reporting, fit boundaries and degeneracies, data provenance and persistence, separate raw/display/derived semantics, and default/override precedence. Distinct data or numerical edge cases are not duplicates merely because setup or assertion syntax matches. Preserve #288's 3ω manifest and XY shift behavior; preserve accepted ownership of physics metrics outside shared save infrastructure. No guessed scientific contract or weakened assertion.
- Where relevant to these files, check the previously noted 3ω fixed axis range versus global defaults coverage gap; add a small direct assertion if justified and cheap, otherwise keep the existing board entry. The shared/Dual Axis range and lineWidth rendering coverage and V710 arrow-order imitation can be handled with the relevant later groups, not an expansion of this task. The #284 remaining product follow-ups are separate; do not close them based on test cleanup alone.
- No product changes or new infrastructure. If a real product defect or material scientific ambiguity is found, capture reproducible evidence and propose the smallest separate decision; do not silently change scientific behavior. Preserve meaningful architecture constraints and test isolation. Check test selectors, CI paths and references when deleting/renaming suites, keeping existing Controls Contract and B5 fail-closed protections.

## Verification and closeout
Apply the current four-stage verification plan. Register required Deliver checks up front, reuse sound baseline evidence, use direct focused diagnostics and avoid intermediate pushes by default. Stabilize before running the registered checks on exact final committed HEAD, including full swift test (normally once for this multi-suite task), check_required_actions.sh and relevant guard/script checks. Follow current failure recording and MainActorPolling guidance. Do not waive required checks or hide failures/skips; revalidate relevant changes. Draft handoff may truthfully report pending CI where allowed. No GUI acceptance for test-only changes merely by habit.

Report refreshed scope inventory, net declarations/LOC, meaningful retire/merge/rewrite/keep/defer dispositions grouped by behavior and concrete surviving coverage, executed-case changes where available, intentionally relinquished guarantees and material gaps, actual elapsed time and approximate screening token cost if available. No deletion quota or unmeasured speedup claim. Record completed group in existing shared TASK_BOARD and preserve unrelated local changes; if board is inaccessible, specify exact update in handoff. No separate tracker. Leave C3.5/C3.6 inventory disjoint from C3.4. Test/docs-only plus necessary reference/selector maintenance, no-release. Draft until normal acceptance.
