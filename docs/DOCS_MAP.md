# Documents and the Code They Describe

Every Markdown file in the repository is listed here once, with the job it does and the code it is tied to. `scripts/check_docs_map.py` (CI: Docs Guard) reads this page; the rules for using it are in [AGENTS.md › Documentation](../AGENTS.md#documentation).

- **Role** says what the document is for:
  - `entry`: where a reader starts; routes to other documents.
  - `rule`: constrains code; names the checks that hold code to it, or `Checkup` when only the periodic architecture checkup looks.
  - `principle`: guides decisions; describes no code.
  - `architecture`: explains how existing code works; names that code.
  - `physics`: the science the code implements; names that code and at least one test that pins the numbers.
  - `guide`: how to do a task (procedures, acceptance cases).
  - `reference`: background only, never a rule.
- **Code it describes**: files, or folders ending in `/`. A pull request that changes any of them either updates the document or says in its description why the document is still true, one line per document in the report region, outside the verification block:
  `Doc unchanged: docs/architecture/library/ARCHIVE_STORAGE.md - only renames a private helper`
- **Kept true by**: scripts run in CI, Swift test files named without `.swift` (run by the full test run) or `Checkup`.

Everything here is editable: to change what a document covers, its role or its checks, edit its row in the same pull request.

## Documents

| Document | Role | Code it describes | Kept true by |
|---|---|---|---|
| [CLAUDE.md](../CLAUDE.md) | entry | | |
| [AGENTS.md](../AGENTS.md) | entry | `.github/workflows/`, `scripts/architecture_checkup.py`, `scripts/delivery_evidence.py`, `scripts/required_tests.py`, `scripts/open_pr.py`, `scripts/check_required_actions.sh`, `scripts/build_desktop_app.sh` | `scripts/check_docs.py` |
| [README.md](../README.md) | entry | | |
| [docs/DOCS_MAP.md](DOCS_MAP.md) | entry | `scripts/check_docs_map.py` | `scripts/check_docs_map.py` |
| [docs/architecture/INDEX.md](architecture/INDEX.md) | rule | `scripts/architecture_rules.json`, `scripts/check_architecture.py` | `scripts/check_architecture.py`, `scripts/check_docs.py` |
| [docs/architecture/inbox/INDEX.md](architecture/inbox/INDEX.md) | entry | | |
| [docs/architecture/library/INDEX.md](architecture/library/INDEX.md) | entry | `scripts/check_library_failures_reported.py` | `scripts/check_library_failures_reported.py` |
| [docs/architecture/publish/INDEX.md](architecture/publish/INDEX.md) | entry | | |
| [docs/architecture/rules/INDEX.md](architecture/rules/INDEX.md) | entry | | |
| [docs/architecture/workbench/INDEX.md](architecture/workbench/INDEX.md) | entry | | |
| [specs/01_PRODUCT_RULES.md](../specs/01_PRODUCT_RULES.md) | rule | | Checkup |
| [specs/02_STRUCTURE.md](../specs/02_STRUCTURE.md) | rule | | `scripts/check_architecture.py`, Checkup |
| [specs/03_DATA_MODEL.md](../specs/03_DATA_MODEL.md) | rule | | `scripts/check_sample_edit_entry.py`, Checkup |
| [specs/04_UI_RULES.md](../specs/04_UI_RULES.md) | rule | | `scripts/check_ui_rules.sh` |
| [specs/05_PLOT_RULES.md](../specs/05_PLOT_RULES.md) | rule | `specs/assets/generate_plot_standards.py` | `scripts/check_plot_style.sh`, Checkup |
| [specs/06_WORKBENCH_CONTROLS_UI.md](../specs/06_WORKBENCH_CONTROLS_UI.md) | rule | | `scripts/check_controls_contract.sh` |
| [specs/07_MEASUREMENT_TABLE_FORMAT.md](../specs/07_MEASUREMENT_TABLE_FORMAT.md) | rule | `Sources/SpinLabApp/Library/Assets/MeasurementTableCodec.swift`, `Sources/SpinLabApp/Library/Assets/StandardizedTableDataset.swift` | `scripts/check_table_format_record.py` |
| [docs/PHONE_WRITEBACK_CONTRACT.md](PHONE_WRITEBACK_CONTRACT.md) | rule | `Sources/SpinLabApp/Library/Phone/`, `Sources/SpinLabApp/App/BackgroundPhoneIntake.swift`, `Sources/SpinLabApp/Publish/Logic/WebLibraryPublishRun.swift`, `scripts/background_intake.sh`, `Sources/SpinLabApp/Library/Logic/NewSampleFields.swift`, `Sources/SpinLabApp/config/new_sample_form_schema.json`, `Resources/WebLibraryTemplate/new-sample.js`, `Resources/WebLibraryTemplate/mobile-store.js`, `Resources/WebLibraryTemplate/research-plan.js`, `Resources/WebLibraryBackend/` | `scripts/tests/test_phone_writeback_contract.py` |
| [docs/README.md](README.md) | principle | | |
| [docs/ECOSYSTEM.md](ECOSYSTEM.md) | principle | | |
| [docs/architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md](architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md) | physics | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaLoopExtraction.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFitUseCase.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaFieldSweepResult.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingUseCase.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaScalingResult.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic/ThreeOmegaGeometry.swift`, `Sources/SpinLabApp/Workbench/Shell/Logic/EnvelopeBackgroundSlope.swift` | `ThreeOmegaRAHEHandComputedReferenceTests`, `EnvelopeBackgroundSlopeTests`, `V413ThreeOmegaFitUseCaseTests`, `V413ThreeOmegaHcExtractionTests`, `V41216ThreeOmegaScalingUseCaseTests`, `V4112ThreeOmegaV3MethodTests` |
| [docs/architecture/ISOLATED_LAUNCH.md](architecture/ISOLATED_LAUNCH.md) | architecture | `Sources/SpinLabCore/IsolatedLaunch.swift`, `Sources/SpinLabApp/App/LaunchArgumentGate.swift`, `Sources/SpinLabApp/App/IsolatedLaunch+SelfTest.swift`, `Sources/SpinLabApp/Library/Storage/IsolatedLaunch+LibrarySettings.swift` | |
| [docs/architecture/inbox/AGENT_CLI.md](architecture/inbox/AGENT_CLI.md) | architecture | `Sources/SpinLabApp/Inbox/Agent/`, `Sources/SpinLabApp/App/InboxAgentCommandLine.swift`, `Sources/SpinLabCore/StrictArguments.swift`, `Sources/SpinLabApp/App/InboxAgentCommandLine+Library.swift`, `Sources/SpinLabApp/App/InboxAgentCommandLine+Topics.swift`, `Sources/SpinLabApp/App/InboxAgentCommandLine+Recompute.swift`, `Sources/SpinLabApp/App/RawPlotCommand.swift`, `Sources/SpinLabApp/App/MeasurementRelay.swift`, `Sources/SpinLabApp/App/MeasurementRelay+Archive.swift`, `Sources/SpinLabApp/App/MeasurementRelayCommand.swift`, `Sources/SpinLabApp/Workbench/RawPlots/`, `Sources/SpinLabApp/Workbench/Screening/`, `Sources/SpinLabApp/App/InboxAgentCommandLine+Screen.swift`, `Sources/SpinLabApp/App/AnalysisToolCommand.swift`, `Sources/SpinLabApp/App/ResearchScreenCommand.swift`, `Sources/SpinLabApp/Library/Assets/StoredSourceTableReader.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaResearchRecompute.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaResearchRecompute+Evidence.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaResearchEvidence.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaBatchPlotRun.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaStandardFigureRun.swift`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaExtractionTable.swift` | `ThreeOmegaStandardFigureSetTests`, `ThreeOmegaLoopExtractionTests`, `ResearchRecomputeTests`, `RawPlotRulesTests`, `RawPlotRunTests`, `ScreeningConditionTests`, `ScreeningRunTests`, `ScreeningTaskTests`, `MeasurementRelayTests` |
| [docs/architecture/inbox/CONFIRM_AND_APPLY.md](architecture/inbox/CONFIRM_AND_APPLY.md) | architecture | `Sources/SpinLabApp/Inbox/State/`, `Sources/SpinLabApp/Inbox/UI/`, `Sources/SpinLabCore/AuditLogger.swift`, `Sources/SpinLabDomain/Capabilities/` | |
| [docs/architecture/inbox/ROUTING_PIPELINE.md](architecture/inbox/ROUTING_PIPELINE.md) | architecture | `Sources/SpinLabApp/Inbox/Logic/`, `Sources/SpinLabDomain/Routing/`, `Sources/SpinLabApp/Rules/Logic/FilenameRuleParser.swift`, `Sources/SpinLabApp/Rules/Logic/WorkflowInputRecognizer.swift` | |
| [docs/architecture/library/ARCHIVE_STORAGE.md](architecture/library/ARCHIVE_STORAGE.md) | architecture | `Sources/SpinLabApp/Library/Storage/`, `Sources/SpinLabApp/Library/Backup/`, `Sources/SpinLabApp/Library/Research/`, `Sources/SpinLabApp/Library/Domain/`, `Sources/SpinLabApp/Library/Growth/`, `Sources/SpinLabApp/Library/Assets/LibraryAssetService.swift`, `Sources/SpinLabApp/Library/Assets/LibraryAssetDatabase.swift`, `Sources/SpinLabDomain/Measurement/RuleRef.swift`, `Sources/SpinLabDomain/Measurement/MeasurementTimestamp.swift`, `Sources/SpinLabCore/LibraryJSON.swift`, `Sources/SpinLabCore/AtomicFileWriter.swift`, `Sources/SpinLabCore/LibraryWriteLease.swift` | `LibraryJSONTests` |
| [docs/architecture/library/ARTIFACTS_AND_PREVIEWS.md](architecture/library/ARTIFACTS_AND_PREVIEWS.md) | architecture | `Sources/SpinLabApp/Library/Assets/Plot/`, `Sources/SpinLabApp/Library/Assets/AFM/`, `Sources/SpinLabApp/Library/State/SampleGalleryState.swift`, `Sources/SpinLabApp/Library/UI/SamplePlotsOverviewSection.swift` | |
| [docs/architecture/library/BROWSE_AND_SELECTION.md](architecture/library/BROWSE_AND_SELECTION.md) | architecture | `Sources/SpinLabApp/Library/State/`, `Sources/SpinLabApp/Library/UI/`, `Sources/SpinLabApp/App/InteractionSnapshotCapture.swift`, `Sources/SpinLabApp/App/InteractionStateModels.swift`, `Sources/SpinLabApp/Shared/UI/MetadataViews.swift` | |
| [docs/architecture/library/SAMPLE_METADATA_EDITING.md](architecture/library/SAMPLE_METADATA_EDITING.md) | architecture | `Sources/SpinLabApp/Library/Logic/LibrarySampleEditService.swift`, `Sources/SpinLabApp/Library/Logic/SaveLibrarySampleEditsUseCase.swift`, `Sources/SpinLabApp/Library/Logic/LibraryFieldOwnership.swift` | `scripts/check_sample_edit_entry.py` |
| [docs/architecture/publish/RESEARCH_TOPIC_SYNC.md](architecture/publish/RESEARCH_TOPIC_SYNC.md) | architecture | `Sources/SpinLabApp/Publish/`, `scripts/publish_research_topics.py`, `scripts/verify_research_page.mjs`, `scripts/start_chrome.mjs`, `scripts/research_e2e.py`, `scripts/research_e2e_handoff.py` | `ResearchTopicSyncTests`, `ResearchTopicPublishTests` |
| [docs/architecture/rules/RULES_AUTHORING.md](architecture/rules/RULES_AUTHORING.md) | architecture | `Sources/SpinLabApp/Rules/`, `Sources/SpinLabApp/config/` | |
| [docs/architecture/workbench/MODULE_BOUNDARIES.md](architecture/workbench/MODULE_BOUNDARIES.md) | architecture | `Sources/SpinLabApp/Workbench/Modules/` | |
| [docs/architecture/workbench/PLOT_DISPLAY_SPEC.md](architecture/workbench/PLOT_DISPLAY_SPEC.md) | architecture | `Sources/SpinLabApp/Workbench/Plot/Display/`, `Sources/SpinLabDomain/PhysicalQuantity/` | |
| [docs/architecture/workbench/SHELL_BLOCKS.md](architecture/workbench/SHELL_BLOCKS.md) | architecture | `Sources/SpinLabApp/Workbench/Shell/` | |
| [docs/architecture/workbench/WORKFLOW_ASSEMBLY.md](architecture/workbench/WORKFLOW_ASSEMBLY.md) | architecture | `Sources/SpinLabDomain/Workflow/`, `Sources/SpinLabApp/Workbench/Shell/UI/WorkflowWorkspaceRegistry.swift`, `Sources/SpinLabApp/Rules/Logic/WorkflowDefinitionStore.swift` | |
| [docs/architecture/workbench/datasets/AFMDatasetContract.md](architecture/workbench/datasets/AFMDatasetContract.md) | architecture | `Sources/SpinLabApp/Library/Assets/AFM/` | |
| [docs/architecture/workbench/modules/MEASUREMENT_SEARCH.md](architecture/workbench/modules/MEASUREMENT_SEARCH.md) | architecture | `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchMainSearchRuntime.swift`, `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSelectionRuntime.swift`, `Sources/SpinLabApp/Workbench/Shell/Logic/SearchWorkflowMeasurementsUseCase.swift`, `Sources/SpinLabApp/Workbench/Shell/Logic/WorkbenchV2InputRegistry.swift`, `Sources/SpinLabDomain/WorkflowSearchModels.swift` | |
| [docs/architecture/workbench/modules/PACK_RESTORE.md](architecture/workbench/modules/PACK_RESTORE.md) | architecture | `Sources/SpinLabApp/Workbench/Shell/State/AnalysisVault.swift`, `Sources/SpinLabApp/Workbench/Shell/State/AnalysisPackProviding.swift`, `Sources/SpinLabDomain/AnalysisPack.swift`, `Sources/SpinLabApp/Workbench/Shell/State/FormalPlotSaving.swift` | |
| [docs/architecture/workbench/modules/PLOT_SYSTEM.md](architecture/workbench/modules/PLOT_SYSTEM.md) | architecture | `Sources/SpinLabApp/Workbench/Plot/` | |
| [docs/architecture/workbench/modules/SAMPLE_WORK_TRACKER.md](architecture/workbench/modules/SAMPLE_WORK_TRACKER.md) | architecture | `Sources/SpinLabDomain/SampleWorkTracker/`, `Sources/SpinLabApp/Workbench/Shell/Logic/BuildSampleWorkSummariesUseCase.swift`, `Sources/SpinLabApp/Workbench/Shell/State/WorkbenchSampleWorkTrackerRuntime.swift`, `Sources/SpinLabApp/Workbench/Shell/UI/WorkbenchMeasurementsPanel.swift` | |
| [docs/architecture/workbench/workflows/afm/ASSEMBLY.md](architecture/workbench/workflows/afm/ASSEMBLY.md) | architecture | `Sources/SpinLabApp/Workbench/Workflows/AFM/` | |
| [docs/architecture/workbench/workflows/ahe/ASSEMBLY.md](architecture/workbench/workflows/ahe/ASSEMBLY.md) | architecture | `Sources/SpinLabApp/Workbench/Workflows/AHE/` | |
| [docs/architecture/workbench/workflows/iv/ASSEMBLY.md](architecture/workbench/workflows/iv/ASSEMBLY.md) | architecture | `Sources/SpinLabApp/Workbench/Workflows/IV/` | |
| [docs/architecture/workbench/workflows/rsm/ASSEMBLY.md](architecture/workbench/workflows/rsm/ASSEMBLY.md) | architecture | `Sources/SpinLabApp/Workbench/Workflows/RSM/` | |
| [docs/architecture/workbench/workflows/three-omega/ASSEMBLY.md](architecture/workbench/workflows/three-omega/ASSEMBLY.md) | architecture | `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/` | |
| [docs/architecture/workbench/workflows/xy-rotation/ASSEMBLY.md](architecture/workbench/workflows/xy-rotation/ASSEMBLY.md) | architecture | `Sources/SpinLabApp/Workbench/Workflows/XYRotation/` | |
| [docs/WEB_LIBRARY.md](WEB_LIBRARY.md) | architecture | `Resources/WebLibraryTemplate/`, `scripts/export_static_library.py`, `scripts/web_library_export/`, `scripts/publish_web_library.sh`, `Sources/SpinLabApp/Publish/State/PublishFeatureStore.swift`, `Sources/SpinLabApp/Publish/Logic/WebLibraryPublishService.swift`, `Sources/SpinLabApp/Publish/Logic/WebLibraryPublishRun.swift`, `Sources/SpinLabApp/Publish/Logic/WebLibraryAutoPublisher.swift`, `Sources/SpinLabApp/Publish/Logic/WebLibraryChangeStamp.swift`, `Sources/SpinLabApp/Publish/Logic/WebPublishHoldNotifier.swift`, `scripts/check_web_library_changes.py` | `WebPublishHoldTests`, `scripts/tests/test_web_library_publish_guards.py` |
| [docs/SCIENCE_OPERATIONS.md](SCIENCE_OPERATIONS.md) | guide | `Sources/SpinLabApp/Inbox/Agent/`, `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaReadOnlyAnalysis.swift` | `scripts/check_agent_command_effects.py` |
| [docs/ANALYSIS_TOOLS.md](ANALYSIS_TOOLS.md) | guide | `Sources/SpinLabApp/Workbench/AnalysisTools/`, `Sources/SpinLabApp/App/AnalysisToolCommand.swift` | `AnalysisToolCommandTests`, `SymmetryExamTests` |
| [docs/architecture/TESTING_STRATEGY.md](architecture/TESTING_STRATEGY.md) | guide | `scripts/ci_mac.py`, `scripts/cloud_full_run.py`, `scripts/delivery_checks`, `scripts/run_full_tests.sh`, `scripts/run_tests_in_parallel.py`, `scripts/run_python_tests.py`, `scripts/swift_test_watchdog.py`, `scripts/test_failure_record.py`, `scripts/test_files.py`, `Tests/TestFilesBoundary/`, `.github/workflows/cloud-test.yml`, `.github/workflows/cloud-compile.yml`, `.github/workflows/python-suite.yml`, `scripts/tests/test_delivery_checks.py` | `scripts/check_test_waits.py`, `ResearchContractGoldenTests`, `scripts/tests/test_research_contract_fixture.py`, `scripts/tests/test_test_files.py` |
| [docs/architecture/workbench/ADDING_WORKFLOW.md](architecture/workbench/ADDING_WORKFLOW.md) | guide | `Sources/SpinLabApp/config/workflow.json` | `scripts/check_controls_contract.sh` |
| [docs/architecture/workbench/workflows/three-omega/CURATION_ACCEPTANCE.md](architecture/workbench/workflows/three-omega/CURATION_ACCEPTANCE.md) | guide | | |
| [docs/architecture/spinlab/rules/README.md](architecture/spinlab/rules/README.md) | guide | `docs/architecture/spinlab/rules/measurement_mappings.default.json`, `Sources/SpinLabApp/Library/Assets/MeasurementMappingConfiguration.swift` | `RTDefaultMappingTests` |
| [scripts/gui_validation/README.md](../scripts/gui_validation/README.md) | guide | `scripts/gui_validation/` | |
| [docs/HISTORY.md](HISTORY.md) | reference | | |

## Undescribed code

Source folders that no document describes yet, and why that is acceptable. A folder leaves this table when a document starts describing it.

| Folder | Why |
|---|---|
| `Sources/SpinLabApp/Workbench/Workflows/RT/` | RT has no assembly document yet; it follows the shared pattern in [SHELL_BLOCKS.md](architecture/workbench/SHELL_BLOCKS.md) and [specs/02](../specs/02_STRUCTURE.md) §3. |
| `Sources/SpinLabDomain/Measurement/` | File-reading types of layer L1; the layer contract is [specs/02](../specs/02_STRUCTURE.md) and the stored format is [specs/07](../specs/07_MEASUREMENT_TABLE_FORMAT.md). |
