# 源码文字测试逐项清单（审计附录，2026-12-05，`b9453c96`）

[审计报告](TEST_SUITE_LIFECYCLE_AUDIT.md) 的附录。路径相对 `Tests/SpinLabAppTests/`。清单来自模式匹配（读取 `Sources/` 文本并做字符串断言），可能有漏有误。分类依据是逐条阅读断言行，**没有逐条对照产品源码，也没有做变异验证**；它决定下一步先看什么，不构成删除批准。

| 分类 | 含义 | 数量 |
|---|---|---:|
| 保留 | 守护仍存在的归属或依赖边界，或禁止某种实现重新出现 | 89 |
| 改写 | 用实现文字代替行为检查；有行为测试替代前保留 | 102 |
| 退役候选 | 只禁止已删除的名字；删除前确认没有仍有效的约束 | 3 |
| 不确定 | 约束是否仍有效无法从断言判断；保留 | 22 |

## `AFM/AFMFigureFormatTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 188 | `selectedTrayGated` | 改写 |

## `AppWorkspaceShellContractTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 36 | `obsoleteAppKitSplitPrimitiveIsGone` | 退役候选 |
| 49 | `noNestedHostingViewForPanes` | 保留 |
| 59 | `shellOwnsGeometryDirectly` | 改写 |
| 69 | `dragPreviewIsPureUntilDragEnd` | 改写 |
| 86 | `paneContentUsesRealEnvironment` | 改写 |

## `Assets/WP1SourceIngestTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 317 | `structure` | 保留 |

## `CartesianAxisBoundsConsolidationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 242 | `noDuplicatePaddingFormulaRemains` | 保留 |

## `ControlsWorkflowAdapterTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 121 | `clearPlotStaysInResultShell` | 保留 |
| 134 | `minimumFontRule` | 保留 |

## `EnvelopeBackgroundSlopeTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 169 | `bothWorkflowsShareOneImplementation` | 保留 |

## `LibraryHoverPreviewAndDividerCursorTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 68 | `noPushPop` | 改写 |

## `MathMarkupRendererTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 37 | `rendererSourceContainsNoNegativeKernOverlapLogic` | 改写 |

## `NativeSampleUITests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 244 | `verifyUIEntryPointsAndIdentifiers` | 改写 |

## `PR1LibraryNavigationTransactionTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 91 | `legacyPageSharedAcrossRoutes` | 改写 |
| 439 | `noPrepareClosureApi` | 不确定 |

## `PR1LibraryWorkspaceLifecycleTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 197 | `singleDialogAndSheetPresenters` | 改写 |
| 221 | `primaryViewOwnsNoGlobalDuties` | 改写 |
| 238 | `rootHostsLibraryWorkspace` | 改写 |

## `PR2LibraryManagementSearchTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 94 | `pageSplitStructure` | 改写 |
| 324 | `searchPageStructure` | 改写 |

## `PR3SampleWorkspaceSelectorTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 104 | `primaryOwnsPlotsDetailDoesNot` | 改写 |
| 117 | `selectorUsesTransaction` | 改写 |

## `Phase2bLibrarySidecarGatewayTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 163 | `noDirectSidecarDecodeOutsideLibrary` | 保留 |

## `PlotAxisLayoutTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 703 | `axisSpacingLogicStaysOutOfRSM` | 保留 |
| 720 | `sourceUsesSharedHelper` | 保留 |

## `PlotTickConfigurationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 85 | `controlUsesPlotTickConfigurationValidRange` | 改写 |
| 112 | `controlHasNoHeatmapSpecificNaming` | 改写 |
| 208 | `plotTickConfigurationExistsInSharedModule` | 改写 |
| 217 | `heatmapTabRenderStateUsesPlotTickConfiguration` | 改写 |
| 227 | `workbenchChartStyleMapsToPlotTickConfiguration` | 改写 |
| 237 | `rsmWorkspaceStoreUsesPlotTickConfigurationClamp` | 改写 |
| 247 | `heatmapAndXYRenderersAreNotMerged` | 改写 |

## `PublishFeatureStoreTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 199 | `noSourcePathInferenceAndFingerprint` | 保留 |
| 240 | `libraryHasNoPublish` | 保留 |

## `RuleBookSSOTRepairTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 112 | `extensionMatchingIsCaseInsensitiveAndGeneric` | 保留 |

## `SamplePlotsOverviewTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 1863 | `testViewAllSheetHandlesFullSizeRequest` | 改写 |
| 1877 | `testMeasurementPreviewReloadsOnReferenceChange` | 改写 |

## `SelectedHitsLayoutTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 52 | `noTrayDragOrPersistence` | 不确定 |

## `SelectionSemanticsConvergenceGuardTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 155 | `shippedAnalyzePathUsesSelectedHitsSnapshot` | 改写 |
| 161 | `runAnalysisSelectedHitsSnapshotIsNonOptional` | 改写 |
| 201 | `rsmHasSingleStoreLevelCachedSearchResultsDeclaration` | 改写 |
| 279 | `threeOmegaRTPickerUnchanged` | 改写 |

## `UnifiedSampleCreationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 353 | `creationAuthorityGuard` | 保留 |

## `V213InboxClosedLoopTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 49 | `manualSamplePreviewUpdatesDrawerMatchBeforeSave` | 不确定 |
| 138 | `batchRecomputeRouteRefreshesHints` | 不确定 |
| 237 | `manualChannelOverridePreviewUpdatesDrawerMatchBeforeSave` | 不确定 |
| 319 | `channelSampleTokenDrivesVerdict` | 不确定 |
| 362 | `channelLevelQueueUsesDisplayedSampleFallback` | 不确定 |

## `V330WorkbenchShellContractTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 69 | `rootSplitViewRoutesThroughWorkspaceShell` | 改写 |
| 76 | `exactlyOneWorkspaceShellCallSite` | 保留 |
| 90 | `obsoleteSplitPrimitivesAreGone` | 不确定 |
| 101 | `noLegacyPerAreaWidthKeys` | 不确定 |
| 113 | `workbenchRoutesThroughRegistry` | 改写 |
| 123 | `workflowViewsDoNotOwnSplitGeometry` | 改写 |
| 133 | `pickerWidthDefaultsToIntrinsic` | 改写 |

## `V3cIVMeasurementMigrationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 103 | `rawFileIOOnlyInSharedLoader` | 保留 |
| 113 | `noDuplicateTableauScanForIV` | 保留 |
| 134 | `genericLoaderHasNoWorkflowDependency` | 保留 |
| 147 | `ivWorkflowMayDependOnLoadedMeasurement` | 改写 |

## `V3dThreeOmegaMeasurementMigrationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 213 | `rawFileIOOnlyInSharedLoaderForThreeOmega` | 保留 |
| 223 | `noDuplicateTableauScanForThreeOmega` | 保留 |
| 236 | `genericLoaderHasNoThreeOmegaDependency` | 保留 |
| 249 | `threeOmegaWorkflowDependsOnLoadedMeasurement` | 改写 |
| 258 | `iRmsDerivationNotInLoader` | 保留 |

## `V3eXYRotationMeasurementMigrationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 237 | `rawFileIOOnlyInSharedLoaderForXYRotation` | 保留 |
| 247 | `noDuplicateTableauScanForXYRotation` | 保留 |
| 260 | `genericLoaderHasNoXYRotationDependency` | 保留 |
| 276 | `xyRotationWorkflowDependsOnLoadedMeasurement` | 改写 |
| 285 | `iRmsDerivationNotInLoader` | 保留 |
| 294 | `rxyDerivationNotInLoader` | 保留 |

## `V3fPPMSDATLoaderMigrationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 245 | `rawFileIOOnlyInSharedLoader` | 保留 |
| 259 | `loaderOwnsHeaderDetection` | 保留 |
| 283 | `loaderHasNoWorkflowDependency` | 保留 |
| 297 | `loaderPerformsNoUnitConversion` | 保留 |
| 308 | `aheWorkflowMayDependOnLoadedMeasurement` | 改写 |

## `V3gRTPPMSDATLoaderMigrationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 22 | `rawFileIOOnlyInSharedLoaderForRT` | 保留 |
| 32 | `noDuplicateHeaderScanForRT` | 保留 |
| 51 | `loaderHasNoRTWorkflowDependency` | 保留 |
| 67 | `useCaseDoesNoRawIO` | 保留 |
| 76 | `rtWorkflowMayDependOnLoader` | 改写 |

## `V3hXYRotationDATMigrationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 221 | `phiOffsetOwnershipUnchanged` | 改写 |
| 251 | `noAHEDataParserDependency` | 不确定 |
| 269 | `noPPMSParsedFileDependency` | 不确定 |
| 287 | `rawFileIOOnlyInSharedLoaderForXYRotation` | 保留 |
| 297 | `noDuplicateHeaderScanForXYRotation` | 保留 |
| 310 | `loaderHasNoXYRotationDependency` | 保留 |
| 322 | `exactlyOnePPMSDATGrammarParser` | 保留 |

## `V3iRSMTextLoaderMigrationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 171 | `rawFileIOOnlyInSharedLoader` | 保留 |
| 186 | `loaderOwnsHeaderDetection` | 保留 |
| 201 | `onlyOneActiveGrammarParser` | 保留 |
| 235 | `viewInterpretationLivesInClassifier` | 保留 |

## `V400PlotRendererTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 173 | `testWorkbenchChartRendererLatexBranchDoesNotFallbackToRawSource` | 退役候选 |

## `V5114ArchitectureImportDirectionTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 219 | `magneticFieldUnitDefinedOnceInDomain` | 保留 |
| 235 | `magneticFieldConverterDefinedOnceInDomain` | 保留 |

## `V5115SpinLabAppStateCharacterizationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 207 | `scenePhaseHandlerUsesSynchronousFlush` | 改写 |

## `V5116RecomputeBannerFalsePositiveTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 12 | `staleCount_zero_when_parsed_fields_equivalent` | 不确定 |
| 69 | `staleCount_positive_when_actionable_diff` | 不确定 |
| 127 | `staleCount_zero_when_only_manual_overrides` | 不确定 |

## `V538CrossPaneStateOwnershipTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 33 | `inboxWorkspaceHostIsGone` | 改写 |
| 40 | `rootOwnsSharedInboxViewModel` | 改写 |
| 47 | `appContentTakesInboxViewModelDirectly` | 改写 |
| 67 | `rootOwnsSharedLibraryState` | 改写 |
| 75 | `appContentTakesLibraryStateDirectly` | 改写 |
| 85 | `libraryWorkspaceStateIsObservableClass` | 改写 |
| 92 | `primaryAndDetailBindSameState` | 改写 |
| 100 | `detailDisclosureStateIsShared` | 改写 |
| 116 | `workflowWorkspaceProviderIsGone` | 改写 |
| 124 | `workflowWorkspaceLoadPackPlacementIsGone` | 改写 |
| 131 | `workflowViewsUseLeftColumnDirectly` | 改写 |

## `V538InboxDetailInspectorTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 25 | `detailContentRoutesToInboxDetailView` | 改写 |
| 35 | `reservedPlaceholderTypeIsGone` | 退役候选 |
| 57 | `detailViewBranchesOnSelection` | 改写 |
| 68 | `detailAndPrimaryShareSelectionIdentity` | 改写 |
| 81 | `inspectorPanelUsesExistingAPIsOnly` | 改写 |
| 91 | `selectedPendingImportIsProjection` | 改写 |

## `V538SelectedHitsBridgeAuditTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 31 | `workflowShellAnalyzeActionCallsSelectedHitsSnapshotFacade` | 改写 |
| 39 | `selectedHitsSnapshotReadsFromSelectionRuntime` | 改写 |

## `V538WorkbenchReadinessConsumptionTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 15 | `actionBarConsumesReadinessProjection` | 改写 |
| 27 | `resultAreaConsumesReadinessProjectionSafely` | 改写 |

## `V556DualAxisMathMarkupRenderingTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 40 | `dualAxisChartRendererRoutesMathLabelsThroughMathMarkupRenderer` | 保留 |
| 129 | `singleAxisMathLabelRenderingStillWorks` | 保留 |

## `V557GateBControlPrimitiveConsolidationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 39 | `plotAxisBoundFieldSupportsFlexibleWidth` | 改写 |

## `V557PlotRangeResetTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 174 | `sharedControlIsSoleImplementation` | 保留 |
| 190 | `resetControlNotInsideNumericLeaf` | 保留 |

## `V557StandardXYSharedTypographyTitleTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 23 | `sharedCommonOwnsTitle` | 改写 |
| 56 | `resetRangesSharedWiring` | 改写 |

## `V558LegendResolverOwnershipTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 31 | `noDirectLabelAssignmentOutsideOwners` | 保留 |
| 78 | `layoutAndRendererDoNotInferLegendSemantics` | 保留 |
| 95 | `threeOmegaDoesNotHardcodeLegendDimension` | 保留 |

## `V563SeriesVisualPlannerSourceInspectionTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 61 | `xyLabelOrderBridgeRemovedFromProductionSources` | 保留 |

## `V563WorkflowStateBoundaryTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 460 | `dualAxisRenderPathDoesNotCopyCartesianPayloadFields` | 不确定 |
| 949 | `threeOmegaStackedPayloadBuilderDoesNotCallLegacyRawSweepOrder` | 不确定 |

## `V6APackCommonHelpersTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 279 | `noManualSortExpressionRemains` | 保留 |

## `V6BPackRestoreFailureReportingTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 296 | `loadPackPopoverHasNoWorkflowSpecificBranching` | 保留 |

## `V710PlotControlsMigrationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 784 | `canvasLacksOnEditTitle` | 保留 |
| 791 | `canvasLacksAxisLabelCallbacks` | 保留 |
| 800 | `canvasLacksOnEditLegendLabel` | 保留 |
| 807 | `canvasLacksOnFontSizeChange` | 保留 |
| 814 | `canvasLacksOnStyleOverrideChange` | 保留 |
| 821 | `canvasRetainsOnLegendDrag` | 改写 |
| 828 | `canvasRetainsPointDotToggle` | 改写 |
| 835 | `canvasRetainsCopyPNG` | 改写 |
| 934 | `seriesOrderPanelHasBothDragAndArrow` | 改写 |
| 950 | `renameIconUsesSquareAndPencil` | 改写 |
| 966 | `seriesOrderPanelHasDropIndicatorState` | 改写 |
| 1135 | `seriesOrderPanelNoCaption2` | 不确定 |
| 1144 | `seriesOrderPanelNoSmallSystemFont` | 不确定 |
| 1157 | `seriesOrderPanelNoGroupBoxTitle` | 不确定 |
| 1166 | `seriesOrderPanelNoCaption` | 不确定 |

## `V750SaveSemanticProtectionTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 803 | `renderThreeOmegaTabNoLongerPollutesManifest` | 保留 |

## `V78BPlotSystemBoundaryTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 168 | `clearPlotActionStripStaysInSharedResultShell` | 保留 |
| 351 | `tabRenderStateSeriesOrderContractUsesVisualOrderWording` | 不确定 |

## `V78CPlotControlsSpecializationTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 117 | `sharedTextFieldRowIsUtilityOnly` | 改写 |
| 132 | `sharedFontSizePickerIsUtilityOnly` | 改写 |
| 147 | `compactPlotStyleRowUsesWrappedMenuPickers` | 改写 |
| 160 | `compactPlotStyleRowUsesDedicatedRangeTicksRow` | 改写 |
| 178 | `workbenchAxisRangeControlsExposesSharedFieldRow` | 改写 |
| 186 | `axisRangeFieldRowUsesSharedLeaf` | 改写 |
| 204 | `compactAxisRangeRowCompactsIntoOneRow` | 改写 |
| 213 | `labelOverrideFieldReusesSharedTextRow` | 改写 |
| 221 | `controlRowIsSharedRowChromeOnly` | 改写 |
| 231 | `plotAxisBoundFieldIsReusableNumericAtom` | 改写 |
| 246 | `onlySharedLeafRemainsInProduction` | 不确定 |
| 272 | `seriesAppearanceControlsUseMenuPickers` | 改写 |
| 302 | `aheCustomPathBindsTitleTemplate` | 改写 |
| 310 | `aheCustomPathBindsGlobalPlotDefaults` | 改写 |
| 318 | `aheDoesNotExposeTabPicker` | 保留 |
| 335 | `xyFlushesInteractionSnapshot` | 改写 |
| 350 | `threeOmegaBindsActiveTab` | 改写 |
| 357 | `threeOmegaBindsGlobalPlotDefaults` | 改写 |
| 378 | `ivBindsActiveTab` | 改写 |
| 385 | `ivBindsGlobalPlotDefaults` | 改写 |
| 392 | `ivStoreUsesBuildPipelineInput` | 改写 |
| 409 | `ivStoreExposesStandardPlotBindingState` | 改写 |
| 444 | `fourStoresConformToSharedProtocol` | 保留 |
| 458 | `perWorkflowViewsDoNotDuplicateStandardFieldForwarding` | 保留 |
| 478 | `rsmDoesNotUseStandardPlotControls` | 保留 |
| 485 | `actionStripStaysInSharedResultShell` | 保留 |
| 495 | `rsmDoesNotHardcodeTextFieldWidths` | 改写 |
| 505 | `rsmColorScaleLabelIsPrimary` | 改写 |
| 514 | `rsmViewSelectorRemainsSpecific` | 改写 |
| 528 | `heatmapZRangeControlHidesCustomPreset` | 改写 |
| 659 | `rsmShowsViewCompatibilityWarning` | 改写 |
| 668 | `rsmDoesNotExposeXYOnlyControls` | 改写 |

## `V78CPlotRangeResetArchitectureTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 56 | `exactlyOneDefinition` | 保留 |
| 74 | `noSecondResetComponent` | 保留 |
| 99 | `sharedLeafDoesNotOwnReset` | 保留 |

## `V78EPlotSystemStructuralBoundaryTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 43 | `shellDoesNotConstructWorkflowSpecificPlotControls` | 保留 |
| 53 | `canvasDoesNotStorePreservationState` | 保留 |
| 66 | `canvasExposesCallbacks` | 改写 |
| 77 | `plottingStoreHasNoRunTrace` | 保留 |
| 104 | `runTraceProvidingIsSeparate` | 保留 |
| 116 | `workspaceProvidingComposesBoth` | 保留 |
| 128 | `cartesianXYPlottingStoreOwnsSharedState` | 保留 |
| 145 | `tabRenderStateOwnsPerTabFields` | 改写 |
| 158 | `tabRenderManagerOwnsSharedState` | 改写 |
| 170 | `plottingStoreIsInteractionOnly` | 保留 |
| 195 | `canvasDoesNotRedeclarePreservationFields` | 保留 |
| 210 | `renderPipelineIsOneWay` | 保留 |
| 222 | `chartRendererIsOneWay` | 保留 |
| 237 | `copyPNGBlockDoesNotCallMutationCallbacks` | 保留 |

## `V820HeatmapRenderPathTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 718 | `heatmapRendererRoutesMathLabelsThroughMathMarkupRenderer` | 保留 |
| 1308 | `heatmapRenderPathDoesNotUseTabRenderOutputPayloads` | 保留 |
| 1318 | `heatmapRenderPipelineOutputContainsOnlyImageAndLayout` | 保留 |

## `V820RSMWorkflowWiringTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 109 | `rsmWorkspaceStoreDoesNotOwnCartesianXYCompatibilityFields` | 保留 |

## `V824RSMSaveToLibraryTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 262 | `rsmManifestPayloadAlwaysNilSourceInspection` | 改写 |
| 293 | `rsmWorkspaceStoreHasNoXYSaveFields` | 保留 |
| 515 | `rsmPackStateRemainsClean` | 保留 |
| 528 | `rsmSaveProjectionIsClean` | 保留 |
| 543 | `saveModuleDoesNotInferRSMSemantics` | 保留 |
| 557 | `rsmPersistNeverCallsCommitRunTrace` | 保留 |

## `V825HeatmapTabRenderStatePersistenceTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 543 | `heatmapPlotLayoutUsesTickConfiguration` | 改写 |

## `WorkbenchCopyPNGDirectCopyTests.swift`

| 行 | 测试 | 分类 |
|---:|---|---|
| 30 | `testCopyPNGContextMenuHasNoExportCallback` | 改写 |
| 49 | `testCanvasConsumesSharedExportArtifactsEnvelope` | 改写 |
| 70 | `testCopyPDFButtonGuardedByPdfDataPresence` | 改写 |
