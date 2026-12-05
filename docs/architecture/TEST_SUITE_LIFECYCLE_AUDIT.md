# 测试套件生命周期审计（2026-12-05）

范围与深度见 [任务说明](TEST_SUITE_LIFECYCLE_AUDIT_BRIEF.md)。审计固定在 `main` 的 `b9453c96`。这是一次带日期的审计结论与清理建议，不是债务台账；本 PR 不改测试、产品、CI 或验收规则。

## 结论
1. 套件整体在工作：固定版本的全量运行全部通过。问题集中在一批**不会因任何错误而失败、根本没被编译、或没人运行**的内容上。
2. 已证实的明显存量问题体量很小（见清理批次 B1、B2），清掉它们不会带来可见的提速。
3. 体量较大的是检查源码文字的测试（粗筛 208 个）。其中一部分是“旧名字不得复活”的一次性迁移约束，需要逐条判断，不能整批删除。
4. 增长多、清理少，较可能的原因是流程里有“要有测试证据”的要求，却没有“要回头看旧测试”的步骤（推断，证据有限，见下）。
5. CI 的 Rule Drift Guard 触发条件已经过时，规则数据变化不会触发它。

## 清点

451 个 Swift 文件，116,886 行（应用代码 111,300 行）。

| 模块（按文件引用最多的产品类型粗分） | 文件 | 行 | 测试声明 |
|---|---:|---:|---:|
| Workbench / 绘图 / 分析 | 179 | 50,037 | 2,188 |
| Library / Registry / 存储 | 79 | 25,772 | 781 |
| App / Domain / 其他界面 | 72 | 17,415 | 692 |
| Import / Inbox / Rules | 46 | 8,260 | 354 |
| Assets（V2 数据与图资产） | 21 | 6,554 | 221 |
| 其他（Publish、Shared 等） | 17 | 3,550 | 162 |
| AFM | 19 | 2,615 | 114 |
| SampleWorkTracker | 5 | 868 | 49 |
| 支撑文件及无测试文件 | 13 | 1,815 | 0 |

- 声明 4,561 个（其中 21 个参数化）。实际执行 4,552 个：Swift Testing 4,314（483 个套件）加 XCTest 238。差的 9 个在两个被条件编译关掉的文件里。参数化用例展开数没有单独统计。
- 451 个文件中 295 个以版本号、PR、阶段或任务号开头命名。
- `scripts/tests/` 另有 12 个 Python 测试文件和 3 个 `.mjs` 测试驱动；`scripts/` 有多个 shell 测试脚本。

### 本机运行基线
临时目录中的全新构建 `swift build --build-tests` 204 秒；`swift test --skip-build` 154 秒（框架计时 150 秒），全部通过，1 个按条件跳过。Swift 6.4.2。运行时本机有其他负载（含本审计自己的脚本测试），**不能与清理后的数字直接比较**；清理前后对比应在同一环境重新测两个版本。

### 本地与 CI 的差别
| 运行处 | 执行内容 |
|---|---|
| 本地收尾（按 Closeout Scope） | 全量 `swift test` |
| Controls Contract（CI） | 按名称筛选 12 个套件；PR 上再排除两个真实布局套件和真实树扫描套件；另跑脚本检查 |
| Rule Drift Guard（CI） | 仅当脚本列出的路径变化时跑 `V210`、`V213`、`V221RoutingExplanation`；该列表已过时（见 B） |
| 其他 CI | 脚本与静态检查，不跑 Swift 测试 |

CI 没有全量 `swift test`。12 个 Python 测试文件在 `.github`、`scripts/*.sh`、`AGENTS.md`、`TESTING_STRATEGY.md` 中没有找到自动调用者。手工用 `pytest` 运行：56 通过、3 跳过（在临时副本里找不到网页库的兄弟仓库）。直接 `python3 文件名` 会以 0 退出但一个测试也不执行。

### 依赖本机数据或环境变量的测试
| 行为 | 测试 |
|---|---|
| 缺文件时记录失败（换机器会红） | `AFMRealDataAcceptanceTests`、`AFMRobustPlaneRealDataComparisonTests`、`AFMRealFileSmokeTests`、`AFMEndToEndRealFileTests` |
| 缺条件时显示为跳过（推荐写法） | `AssetIngestAndReadTests` 中 `SPINLAB_REAL_IBW` 用例 |
| 缺条件时直接返回、显示为通过 | `V544ObsidianRealVaultValidationTests`、`V545RegistryGrowthRealPreviewTests`；`Phone{Note,OpsUnified,Result}Writeback` 的 live HTTP 用例；`Task7AutoPlotServiceTests.realIBWCopies`；`SamplePlotsOverviewTests` 的真实库与截图用例；`WorkflowGalleryQueryTests` 的 opt-in 用例 |

## 深审结果

分类：退役、改写、合并、保留、不确定（保留）。“已证实”指运行或直接查证过。

### A. 假通过与不运行

| 位置 | 发现 | 建议与所需证据 |
|---|---|---|
| `V541LibraryRegistryFallbackRemovalTests.bundleRegistryHasNoDeadFields` | **已证实**：测试包里找不到该资源，探针显示走提前返回，两条断言从未执行 | 改写：读到真实资源，读不到就失败 |
| `V545RegistryGrowthRealPreviewTests` | **已证实**：写死的 Registry 路径现在不存在，直接返回、显示通过 | 改写为显式跳过；路径是否更新由使用者决定 |
| 上表其余“直接返回”的环境类测试 | 默认环境下没有执行实质内容（按代码判断；`V544` 在本机有数据，实际执行了） | 改写为 `.enabled(if:)` |
| `V214RegistryRuleBookTests`（6）、`V224RegistrySubstrateRuleBookTests`（3） | **已证实**：整个文件在 `#if PORT_TESTS_TO_NEW_RULEBOOK_API` 内，该开关无处定义；2026-04-26（`618a991a`）起关闭；还引用当前不存在的 `filename_parse_rules.json` | 不确定：逐条对照现有 `RegistryLookupRuleBook`／`RegistrySubstrateRuleBook` 覆盖。有缺口的移植，已覆盖或行为已废弃的删除。尤其 `RegistryLookupRuleBook` 在其他测试里只出现于 1 个文件 |
| `HeatmapPluginControlsSlotTests` | **已证实**：套件已无任何测试，只剩注释和辅助函数；`b7f5bdd2` 删掉了内容、留下文件 | 退役整个文件 |
| `V515WorkbenchRegistryReadOnlyTests.noCRUDMethodsExist` | 注释声称能防止 CRUD 方法被加回，实际加回后照样编译通过 | 退役该声称；若约束仍需要，另写能失败的检查 |
| `V519ConditionStandardizationRecomputeTests.deadRuleEntryTypesHaveNoProductionReferences` | 只有 `#expect(Bool(true))` | 退役：删除类型后的残留引用由编译器发现 |
| `V330…registryResolvesAHEWorkflowID`、`V331…aheWorkspaceViewExists`、`V332…registryExists`、`V333…workbenchFeatureStoreExposesAHEWorkspace`、`V5114…applyServiceAcceptsRuleProviderSubstitute` | 无断言，只证明类型或属性能编译 | 退役候选：删前确认产品或其他测试仍引用同一符号。`INV-16c` 的 `ruleProvider:` 注入没有找到其他测试使用，按此条件应**保留** |
| `V541…normalizeNumericKeyHandlesNilRegistry` | 无断言，结果被丢弃 | 改写为断言返回值 |
| `V740…scalingTabSkipsOverlayRenderPath`、`V3d…`／`V3e…fixturesParseWithoutError` | 无显式断言，但崩溃或抛错会失败 | 保留 |
| `V5114SharedSingletonAbsenceTests` INV-16a | 保存不成功时直接返回。**探针显示当前保存成功**，所以现在断言有执行 | 改写：不成功即失败 |
| `V3cIVMeasurementMigrationTests`、`V3cZurichLVMLoaderTests`、`V420XYRotationTests`、`V81IVParserChannelMappingTests` 中的部分用例 | 夹具缺失时不记录失败就返回（同文件另一些用例会记录）。夹具当前存在 | 改写为 `#require` |
| 扫描辅助函数返回空即通过：`V5114ArchitectureImportDirectionTests.swiftFilesContaining`、`V3c`–`V3i` 七个迁移文件中的同类函数、`V330WorkbenchShellContractTests.allSwiftFiles`、`AppWorkspaceShellContractTests.allSwiftFiles` | 目录缺失或枚举失败时返回空，“不得出现”类断言会通过。当前目录都存在 | 改写：输入集合为空即失败 |
| `V541…metadataAliasBookReturnsEmptyWhenAbsent` | 名称说“缺失时为空”，实际加载内置规则并在 `if let` 里断言**非空** | 改写 |
| `V541…parserEmptyWhenNoRegistry` | 断言 `a != nil || b == nil`，几乎不可能失败，也没有检查“为空” | 改写 |

### B. 失效引用与失效脚本

| 位置 | 发现 | 建议 |
|---|---|---|
| `scripts/test_rule_drift_guard.sh` 的 `is_guard_target` | **已证实**三个路径不存在：`config/filename_rules.json`、`Import/Rules/ConditionRulesHandbookStore.swift`、`V225RulesConfigContractTests.swift`（`2d5655d9` 已删）。现行规则 JSON（`workflow`、`measuring_condition`、`sample_identification`、`library_import_rules`、`filename_tokenization`、`import_filters`）和 `RulesBootstrapper*.swift` 都不在触发列表；运行时哈希报告用的也是旧文件名 | 改写触发列表和哈希报告，**不能只删 `V225` 引用**。补哪些路径、跑哪些套件是 CI 选择变更，单独成批；验证：改一个现行规则 JSON 时确实运行 |
| `specs/06_WORKBENCH_CONTROLS_UI.md` 的 I2–I4 | 写着由 `ControlsContractASTTests` 验证；`Tests/`、`scripts/` 中没有这个套件（现有 `ControlsContractGuardTests` 与检查脚本） | 改写为实际的验证者；改前核对每条不变量由谁覆盖 |
| `docs/architecture/INDEX.md` | 指向不存在的 `V515RulesSyncStartupTests` | 删除引用 |
| `test_drawer_match_engine_consistency.sh`、`test_route_verdict_ownership.sh` | **已证实**无法运行：依赖的 `FileRoutingSemanticRules.swift` 不存在；无自动调用者 | 退役候选：删前把脚本里的断言对到现有 Swift 测试（`V221DrawerMatchEngineTests`、`V221RoutePresentationTests` 等，尚未逐条对照） |
| `test_library_cache_consistency.sh`、`test_library_sync_apply_consistency.sh` | **已证实**编译失败（找不到 `LibraryBatch` 等类型）；无自动调用者 | 同上（对照 `V220LibraryDiffEngineTests` 等，尚未逐条对照） |
| `test_interaction_memory_acceptance.sh` | 5 条静态检查中 4 条在当前源码上匹配不到；其运行部分未执行；无自动调用者 | 同上 |
| `test_app_build_state.sh` | 无自动调用者，手工运行通过 | 保留；在收尾规则中写明何时跑 |
| 未使用的私有辅助函数 9 个（7 个文件） | `HeatmapPluginControlsSlotTests.loadSource`、`PlotAxisLayoutTests.testNiceTicks`、`V5115RulesBootstrapper….seedV4MeasuringCondition`、`V515RulesBootstrapper….seedV6MeasuringCondition`、`V538SelectedHitsBridgeAuditTests.sourceSlice`、`V557PlotRangeResetTests.closureBodies`／`occurrences`、`V710….controlsPanelSource`／`compactTypographyRowSource` | 退役（编译即可验证） |
| `V78CPlotControlsSpecializationTests`、`V710PlotControlsMigrationTests` 的路径对照表 | 含指向已删除文件的分支或辅助路径 | 随上项删除；逐一确认没有用例读取 |

### C. 明显重复

| 位置 | 发现 | 建议 |
|---|---|---|
| `V3cIV…genericLoaderHasNoWorkflowDependency` 与 `V3dThreeOmega…genericLoaderHasNoThreeOmegaDependency` | 函数体逐字相同 | 合并为一个 |
| `V519ConditionStandardizationMigrationTests.stateVersionSevenDoesNotSkipMeasuringConditionVersionBelowSeven` | 名称说测状态门，实际只调转换函数、没有任何状态文件 | 退役：`V5115RulesBootstrapperCharacterizationTests.stateV7ButMeasuringV6TriggersReMigration` 走完整入口，保障更强 |
| `V519…measuringConditionV6MigratesToV7WithEmptyStandardization` | 只查字段存在 | 退役候选：`V5115…v6ToV7InjectsStandardizationAndTransformOnAllDefs` 覆盖更多定义和字段；删前做一次变异验证 |

只查了逐字相同的函数体和上述迁移组合。**语义重复没有系统查找。**

### D. 历史版本、迁移、特征化
- 数据迁移与旧格式读取测试（`V515Rules…Migration`、`V515SubstrateV4`、`V518`、`V519`、`V558`、`V570`、Pack 恢复）：保留。它们保护仍在代码中的迁移路径。
- `V5115RulesBootstrapperCharacterizationTests`：**不是** `V515RulesBootstrapperMigrationTests` 的重复；它覆盖用户自定义值保留和校验失败时原文件不变。保留。
- `V213InboxClosedLoopTests`：与 `V212`、`V221RoutingExplanation` 的用例名没有对应关系，且被 CI 引用。未证明重叠，保留。任务说明里的这两条线索不成立或未证实。
- `V3c`–`V3i` 七个解析器迁移文件：行为与数值一致性用例保留；其中“旧适配器文件必须保持删除”“不得出现旧类型名”一类归入 E。
- 其余 `V5115…Characterization`、`Stage4B…`、标签迁移回归：只看了清单，不确定（保留）。

#### E. 检查源码文字的测试
粗筛 208 个测试、57 个文件，其中 7 个文件全部如此。按断言形态：只有“不得包含”54，只有“必须包含”64，两者都有 58，其他或间接 32。

[逐项清单](TEST_SUITE_LIFECYCLE_AUDIT_SOURCE_TEXT.md) 给出每个测试的位置与分类：保留 89、改写 102、退役候选 3、不确定 14。分类来自逐条阅读断言行，没有逐条对照产品源码，也没有变异验证。

| 分类 | 例子 | 理由与删除/改写前需要的证据 |
|---|---|---|
| 保留 | `V5114ArchitectureImportDirectionTests`（只在本地全量中运行）、`V78BPlotSystemBoundaryTests`（在 Controls Contract 中）、`V3c`–`V3i` 的“加载器不得依赖工作流”、`V710…canvasLacksOnEdit*`（画布不承担编辑） | 约束的是现在仍成立的边界 |
| 改写 | `V538WorkbenchReadinessConsumptionTests`、`V78C` 中检查控件实现原文的用例 | 重构会误报、行为坏了可能仍通过；先有行为测试再删 |
| 改写（特例） | `V78C…rsmDoesNotExposeXYOnlyControls` | 仍有效的 RSM 边界，但 `stackOffset` 已被 Gap 取代（`04a3971b`），该断言现在恒通过；应改查现行名称 |
| 退役候选 | `V400…testWorkbenchChartRendererLatexBranchDoesNotFallbackToRawSource`、`V538InboxDetailInspectorTests.reservedPlaceholderTypeIsGone`、`AppWorkspaceShellContractTests.obsoleteAppKitSplitPrimitiveIsGone` | 只防一次性迁移中删掉的类型回来。删前确认类型确已废弃、没有现行合同引用 |
| 不确定 | `V330…noLegacyPerAreaWidthKeys`（禁止的是持久化键名）、`V563…DoesNotCallLegacyRawSweepOrder`（涉及科学曲线顺序）、`V78B…tabRenderStateSeriesOrderContractUsesVisualOrderWording`（断言注释措辞） | 保留，直到查清要保护什么 |

“被禁标识符在 `Sources/` 中已不存在”的 46 条断言（附录）**只是线索，不是删除清单**：其中混有仍有效的边界、持久化键和科学顺序约束。

## 为什么测试持续增加、很少清理

事实（截至固定版本，非合并提交，起点 2026-03-13）：

| | 新增行 | 删除行 | 删/增 | 新增 `.swift` 文件 | 删除文件 |
|---|---:|---:|---:|---:|---:|
| `Sources` | 192,850 | 80,931 | 42% | 727 | 75 |
| `Tests` | 133,202 | 16,078 | 12% | 475 | 24 |

- 触碰测试的 583 个提交中，测试净减少的只有 29 个。
- `AGENTS.md` 的 Testing 段和 `TESTING_STRATEGY.md` 规定如何分类失败、选择和运行测试；没有找到“功能或合同改变时要修订、删除旧测试”的要求。
- 29 个测试净减少的提交中，按标题看专门清理测试的有 3 个（`2d5655d9`、`72d6aa53`、`9385cb62`），其余多随产品删改或测试修复发生（只看了标题和行数）。大改造会连带删（`b7f5bdd2` 净减约 960 行），但也留下了空套件。
- 578 个触碰 `.swift` 测试文件的提交中，267 个新增了测试文件；新增过的 475 个文件里 311 个以版本、PR、阶段或任务号开头命名。
- 抽看的任务说明把自动测试写成验收项（如 `brief-3-single-writer.md` 要求“用自动测试证明”，`brief-11-p2a2-dataset-correction.md` 的 AC6）；没有逐份审阅全部任务说明与审查记录。
- 不会变红的东西长期无人发现：关闭的套件超过 7 个月，空套件、失效筛选、编译不过的脚本同样留存。

推断（有依据但无法由数据证明因果）：
1. 任务验收要求测试证据，新增是完成任务的自然动作；回看旧测试没有对应的步骤（依据只是上面的抽样）。
2. 按版本或任务号命名，可能使新任务倾向新建文件而不是扩展现有归属测试（只有命名分布，没有对照提交意图，证据弱）。
3. 清理信号只来自编译错误和红色测试。遇到编不过的旧套件，成本最低的做法是整段关掉（`618a991a`）。
4. 迁移时顺手加的“旧名字不得出现”断言没有退出条件，只会累积。

注意：删/增比不能直接当作清理不足的量化指标；测试本来就可能比产品代码改动少。

## 建议的低成本规则（后续 PR A）
写进 `TESTING_STRATEGY.md`，`AGENTS.md` 只放指针。不建台账、不设配额。

1. **改谁就看谁：** 修改或删除行为、类型时，在 `Tests/` 与 `scripts/` 搜索相关符号；同一 PR 内更新或删除被取代的测试。PR 描述用一句话说明处理结果（包括“无需改动”）。
2. **按行为归属放测试：** 优先扩展现有的归属文件；新文件按行为命名，不带版本、PR、任务号。旧文件不批量改名。
3. **不许静默通过：** 缺前置条件要么记录失败，要么用 `.enabled(if:)` 显示为跳过；不写裸 `return`；每个测试要有能失败的路径；扫描源码时输入集合或截取片段为空必须失败。
4. **不许搁置：** 不用 `#if` 或注释关闭套件，当次修复或删除。确实做不到时用可见的跳过（带原因），并在共享 TASK_BOARD 记录。
5. **源码文字断言是例外：** 只用于行为测试表达不了、且长期有效的边界；删除旧代码时默认不新增“旧名字不得复活”断言。
6. **引用要能失败：** 删、改、移动测试、脚本或产品文件时，同步 CI 筛选、触发路径和规范里的引用；脚本测试要写明谁在何时运行。

审查者按 1–5 检查本次改动涉及的部分即可，不做全库扫描。规则 6 若想机械化，最小做法是让 Drift Guard 在触发路径或引用的测试不存在时失败；这属于 CI 变更，放到清理批次里单独决定。

## 清理批次（后续 PR B 起）

| 批次 | 内容 | 风险 | 验证 |
|---|---|---|---|
| B1 | 空套件、恒真与无效声称、未使用辅助函数、逐字重复、文档里的失效引用 | 低 | 删除理由按任务说明分级；全量测试 |
| B2 | 假通过改写（`V541` 三处、环境类、夹具 `return`、`INV-16a`、空扫描） | 低到中：改写后可能暴露真实问题 | 在临时副本里让前置条件失效，确认失败或显示跳过 |
| B3 | `V214`／`V224` 移植或删除；5 个失效 shell 脚本 | 中：可能是真实覆盖缺口 | 逐条对照；重要行为做变异验证 |
| B4 | 源码文字测试按文件分批：先退役候选，再改写 | 中 | 每条对照产品源码说明约束是否仍有效；改写项做变异验证 |
| B5 | Rule Drift Guard 触发列表与哈希报告（改变 CI 选择） | 中 | 改现行规则文件时确认运行；故意引用不存在路径时确认失败 |

清理完成后，在同一环境对清理前后两个版本测一次文件数、行数、编译时间和运行时间。

## 需要使用者决定
- 12 个 Python 测试没有自动运行。是否在收尾规则中要求“改网页库、手机回写或导出时运行 `pytest scripts/tests`”（建议要求；这会改变验收规则）。
- 本机真实数据类测试（`V545` 路径已失效）还要不要保留这类本机验收。建议保留并改为显式跳过。

## 未审部分与局限
- 普通功能测试和科学计算测试未展开，默认保留。
- 假通过扫描只覆盖：无断言、测试体内裸返回、恒真断言、整文件条件编译，以及人工跟到的线索。**断言全部位于可能为空的循环或 `if` 内**的情况没有系统检查。
- 25 个测试文件用当前工作目录定位源码或资源，从仓库外运行会失败；未逐个处理。
- 没有做变异测试；没有修改固定版本的代码，探针只加在临时副本。
- `smoke_architecture_code_coverage.sh` 与 `.mjs` 驱动未单独审查。
- 模块划分和源码文字分类都是启发式结果，数量应视为近似。

## 附录：46 条“被禁标识符已不存在”断言（线索，非删除清单）

判定方法：断言字符串中的首个长标识符在 `Sources/**/*.swift` 全文中不出现。逐项分类见 [清单](TEST_SUITE_LIFECYCLE_AUDIT_SOURCE_TEXT.md)。

| 文件 | 测试 | 标识符 |
|---|---|---|
| `AppWorkspaceShellContractTests.swift` | `obsoleteAppKitSplitPrimitiveIsGone` | `AppOwnedWorkspaceSplitView` |
| `PR1LibraryNavigationTransactionTests.swift` | `noPrepareClosureApi` | `requestAreaChange` |
| `PR2LibraryManagementSearchTests.swift` | `pageSplitStructure` | `existingDrawerSampleSection`, `searchWorkspaceSection` |
| `PlotAxisLayoutTests.swift` | `sourceUsesSharedHelper` | `maxYTickLabelWidth` |
| `SelectedHitsLayoutTests.swift` | `noTrayDragOrPersistence` | `selectedHitsTrayWidth`, `trayWidthBase` |
| `V330WorkbenchShellContractTests.swift` | `noLegacyPerAreaWidthKeys` | `splitView` |
| `V330WorkbenchShellContractTests.swift` | `obsoleteSplitPrimitivesAreGone` | `AppColumnShell` |
| `V330WorkbenchShellContractTests.swift` | `pickerWidthDefaultsToIntrinsic` | `tabPickerWidth` |
| `V330WorkbenchShellContractTests.swift` | `workflowViewsDoNotOwnSplitGeometry` | `AppColumnShell` |
| `V400PlotRendererTests.swift` | `testWorkbenchChartRendererLatexBranchDoesNotFallbackToRawSource` | `LatexAxisLabel`, `LatexAxisLabelRenderer`, `LatexAxisLabelRendering`, `latexAxisLabelRenderer` |
| `V538CrossPaneStateOwnershipTests.swift` | `appContentTakesInboxViewModelDirectly` | `InboxWorkspaceHost` |
| `V538CrossPaneStateOwnershipTests.swift` | `workflowViewsUseLeftColumnDirectly` | `WorkflowWorkspaceProvider`, `WorkflowWorkspaceShell` |
| `V538InboxDetailInspectorTests.swift` | `detailContentRoutesToInboxDetailView` | `InboxInspectorReservedPanel` |
| `V563SeriesVisualPlannerSourceInspectionTests.swift` | `xyLabelOrderBridgeRemovedFromProductionSources` | `_plannerDerivedXYLabelSeries` |
| `V563WorkflowStateBoundaryTests.swift` | `threeOmegaStackedPayloadBuilderDoesNotCallLegacyRawSweepOrder` | `_legacyApplyRawSweepOrder` |
| `V710PlotControlsMigrationTests.swift` | `canvasLacksAxisLabelCallbacks` | `onEditXLabel`, `onEditYLabel` |
| `V710PlotControlsMigrationTests.swift` | `canvasLacksOnEditLegendLabel` | `onEditLegendLabel` |
| `V710PlotControlsMigrationTests.swift` | `canvasLacksOnEditTitle` | `onEditTitle` |
| `V710PlotControlsMigrationTests.swift` | `canvasLacksOnFontSizeChange` | `onFontSizeChange` |
| `V710PlotControlsMigrationTests.swift` | `canvasLacksOnStyleOverrideChange` | `onStyleOverrideChange` |
| `V78CPlotControlsSpecializationTests.swift` | `actionStripStaysInSharedResultShell` | `DualAxisPlotControlsPanel`, `HeatmapPlotControlsPanel` |
| `V78CPlotControlsSpecializationTests.swift` | `compactPlotStyleRowUsesDedicatedRangeTicksRow` | `WorkbenchAxisRangeControls` |
| `V78CPlotControlsSpecializationTests.swift` | `perWorkflowViewsDoNotDuplicateStandardFieldForwarding` | `seriesOrderPayload` |
| `V78CPlotControlsSpecializationTests.swift` | `plotAxisBoundFieldIsReusableNumericAtom` | `DualAxisPlotControlsPanel` |
| `V78CPlotControlsSpecializationTests.swift` | `rsmDoesNotExposeXYOnlyControls` | `stackOffset` |
| `V78CPlotControlsSpecializationTests.swift` | `rsmViewSelectorRemainsSpecific` | `HeatmapColorScaleControls`, `HeatmapPlotControlsPanel`, `SharedPlotFontSizeControls`, `SharedPlotTextControls` |
| `V78CPlotControlsSpecializationTests.swift` | `sharedFontSizePickerIsUtilityOnly` | `HeatmapPlotControlsPanel` |
| `V78CPlotControlsSpecializationTests.swift` | `sharedTextFieldRowIsUtilityOnly` | `WorkbenchPlotControlsPanel` |
| `V78EPlotSystemStructuralBoundaryTests.swift` | `shellDoesNotConstructWorkflowSpecificPlotControls` | `AHEPlotControlsPanel` |
| `V820HeatmapRenderPathTests.swift` | `heatmapRenderPathDoesNotUseTabRenderOutputPayloads` | `WorkbenchPlotExportService` |
| `WorkbenchCopyPNGDirectCopyTests.swift` | `testCopyPNGContextMenuHasNoExportCallback` | `copyPNGScales`, `onCopyPNG` |
