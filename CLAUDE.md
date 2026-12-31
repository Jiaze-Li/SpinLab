# SpinLab：给 AI 的入口

改这个仓库之前先读完本页。本页只放结构和最关键的规则，每条指向负责它的文档；细节去那里看，不在这里另写。工程上的做法（交付、代码放哪、检查、测试、文档、版本）在 AGENTS.md，下一行会把它一起加载：

@AGENTS.md

## SpinLab 是什么

一个 macOS 科研 app：收下测量文件（PPMS、锁相、AFM、RSM），确认属于哪个样品和器件，归档进 Library，再在 Workbench 看图、分析、存结果。中心对象是 Sample。典型用法：PPMS 上测完一批 3ω 样品，拷到 Mac，看整批和单个样品的图，算出 α、β。人看的总览在 [docs/README.md](docs/README.md)。

## 六层结构

数据只往下一层走，不跳层，不往回改。完整定义见 [specs/02_STRUCTURE.md](specs/02_STRUCTURE.md)。

| 层 | 做什么 | 不能做什么 |
|---|---|---|
| L1 读取 | 适配器读文件；从文件名读出 Sample、Device、测量类型 | 不改原始文件；读不出就留空，不猜 |
| L2 确认和归档 | 用户确认后存 Source，按映射写成标准 Dataset | 没确认的值不入库；不做科学计算 |
| L3 计算 | 每种测量类型一个计算入口 `<类型>PlotComputation` | 不读页面状态和"上次用的"设置；不画图 |
| L4 出图 | 共用的出图管线 | 不改数字 |
| L5 调用方 | Workbench 页面；以后的自动化 | 不自己算，不写第二份计算 |
| L6 保存 | Plot、Sample Result 存进 Library；发布到 Web Library | 每种东西只有一个保存入口 |

## 关键规则

1. **样品和器件只从文件名读**（取不到再看文件夹名），数据文件里不另写。读出的值只是建议，用户确认后才算数。→ [01](specs/01_PRODUCT_RULES.md)、[02](specs/02_STRUCTURE.md) §2
2. **不知道就报出来**：读不出、有冲突或不确定时留空并提示，不悄悄猜。→ [02](specs/02_STRUCTURE.md) §2
3. **原始文件不改写，ID 永不改变**。Sample、Source、Dataset、Plot、Sample Result 和安全规则 K1–K13 只按数据模型来。→ [03](specs/03_DATA_MODEL.md)
4. **计算和页面分开**：每种类型的计算写成一个独立入口，页面只调它，不在 State 或 UI 里算。→ [02](specs/02_STRUCTURE.md) §3，参照 `AFMPlotComputation`
5. **先把分析做全，自动化后做**。自动出图复用 Workbench 的计算和出图，只是另一个调用方，不另建管线；自动存图不等于自动采用结果。新分析功能做成 Agent 能调用的命令，不再加进 Workbench 界面；桌面 App 现有界面原样保留作保底，不拆，主要用于入库、确认采纳和人工核对（Jack 12-19）。→ [02](specs/02_STRUCTURE.md) §2、§6，[docs/README.md](docs/README.md) §6
6. **新仪器格式只加适配器和映射**，不改标准表格格式。→ [07](specs/07_MEASUREMENT_TABLE_FORMAT.md)
7. **文件夹就是归属，依赖只往下**：新文件放进它所属区域的文件夹；跑 `python3 scripts/check_architecture.py`。→ AGENTS.md › Adding Swift code
8. **先找已有实现**：同样的东西出现第二次，就合到一处，不复制。→ [架构规则](docs/architecture/INDEX.md)
9. **界面和图按 specs**：间距和文字用 `AppSpacing` 与文字角色，Workbench 控件按 06，图里的文字按 05。→ [04](specs/04_UI_RULES.md)、[05](specs/05_PLOT_RULES.md)、[06](specs/06_WORKBENCH_CONTROLS_UI.md)
10. **范围以任务的 issue 或 PR 为准**；进度只记在 GitHub issue（路线图 [#323](https://github.com/Jiaze-Li/SpinLab/issues/323)）；相关小问题由 Agent 修复并复验。需后续处理的，关联到接手任务，执行时核对结果。→ AGENTS.md › Feature and architecture work
11. **文档只写现行规则**：任务材料放 PR 和 issue；旧资料只在 [docs/HISTORY.md](docs/HISTORY.md)，不是规则。→ AGENTS.md › Documentation
12. **这些要 Jack 明确同意**：改 specs 里规则的含义（科学或数据语义）、正式写入 Library（包括改已有的生长条件；Library 里的文件一律不直接改）、真实 Rules Book、major 版本、科学定义和产品方向、`architecture-approved` 标签。→ specs/01（Library 写入）、docs/architecture/rules/RULES_AUTHORING.md（Rules Book）、AGENTS.md › Documentation、Adding Swift code、Versioning
13. **这些不用问 Jack，做完告诉他**：在授权范围内按本项目合并门槛合并：审查机器人 READY、所有检查通过、有验收映射，见 AGENTS.md › Default delivery（Jack 12-13）；合并后 app 需要更新时，告诉他有新版本待装；安装只由他本人用自己的安装命令做，Agent 不安装（Jack 12-27）；Web Library 正常发布不用问，资料库或 Rules Book 改动后自动发布，只有被拦下的更新（已发布的内容会消失、导出、验证或网页检查失败、网页仓库冲突）等他（Jack 12-24）；能做的继续往后做，需要他时才停（Jack 12-12）；技术细节由主控决定（Jack 12-18）。正式写入 Library、真实 Rules Book、major 版本、科学定义和产品方向，仍按第 12 条问他。

## 去哪找

| 要做的事 | 先读 |
|---|---|
| 回答实测数据问题（分析一批 3ω、下一步测什么） | [科研操作说明](docs/SCIENCE_OPERATIONS.md) |
| 加或改一种测量类型的分析 | [02](specs/02_STRUCTURE.md) §3 → [Workbench](docs/architecture/workbench/INDEX.md) → [加工作流](docs/architecture/workbench/ADDING_WORKFLOW.md) |
| 导入、确认、归档 | [01](specs/01_PRODUCT_RULES.md) → [Inbox](docs/architecture/inbox/INDEX.md) |
| Sample 数据模型、V2 | [03](specs/03_DATA_MODEL.md) → [Library](docs/architecture/library/INDEX.md) |
| 界面、图、控件 | [04](specs/04_UI_RULES.md)、[05](specs/05_PLOT_RULES.md)、[06](specs/06_WORKBENCH_CONTROLS_UI.md) |
| 修 bug、重构 | [架构索引](docs/architecture/INDEX.md) → 所属区域 |
| 测试 | [测试策略](docs/architecture/TESTING_STRATEGY.md) |
| 每份文档是干什么的、管哪些代码 | [文档地图](docs/DOCS_MAP.md) |
