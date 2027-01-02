# SpinLab：给 AI 的入口

改这个仓库之前先读完本页。本页只放结构和最关键的规则，每条指向负责它的文档；细节去那里看，不在这里另写。工程上的做法（交付、代码放哪、检查、测试、文档、版本）在 AGENTS.md，下一行会把它一起加载：

@AGENTS.md

> **问"哪些样品……"（筛选、挑选、找特殊样品）时，只用 `SpinLab --inbox-agent analyze screen`。** 不看图挑，不自己读记录文件或写脚本筛。没有对应的条件，就说缺哪个条件并停下。回答必须带运行编号（`screen-…`），没有编号的名单不是筛选结果。分析一个课题时，先用 `topics show` 看它的 `screeningTasks`：用户写在研究计划里的筛选规则就在那里，用 `topics screen` 照着筛，看过结果后在提交分析时一起批准（`topics submit --draft … --approve <标签>`），SpinLab 把两样一次发布；不自己另定规则。→ [怎么问](docs/SCIENCE_OPERATIONS.md#which-samples)

> **分析测量数据之前，先运行 `SpinLab --inbox-agent tool list`。** 里面有分析能回答的问题，就只用那个分析，用户没提工具也一样。不自己算、拟合或看图判断；用不了就直说并停下。没有分析能回答的，AI 可以自己分析。回答分两块：【SpinLab 计算】带结果编号，【AI 分析】写自己的看法。→ [分析工具](docs/ANALYSIS_TOOLS.md)

## SpinLab 是什么

一个 macOS 科研 app：收下测量文件（PPMS、锁相、AFM、RSM），确认属于哪个样品和器件，归档进 Library，再通过 Agent 命令行或 Workbench 看图、分析、存结果。中心对象是 Sample。典型用法：PPMS 上测完一批 3ω 样品，拷到 Mac，看整批和单个样品的图，算出 α、β。人看的总览在 [docs/README.md](docs/README.md)。

## 六层结构

数据只往下一层走，不跳层，不往回改。完整定义见 [specs/02_STRUCTURE.md](specs/02_STRUCTURE.md)。

| 层 | 做什么 | 不能做什么 |
|---|---|---|
| L1 读取 | 适配器读文件；从文件名和文件夹名提取样品、器件和测量类型建议 | 不改原始文件；读不出就留空，不猜 |
| L2 确认和归档 | 用户确认后存 Source，能标准化时按映射生成 Dataset，否则按数据模型处理 Source-only | 没确认的值不入库；不做科学计算 |
| L3 计算 | 每种测量类型一个计算入口 `<类型>PlotComputation` | 不读页面状态和"上次用的"设置；不画图 |
| L4 出图 | 共用的出图管线 | 不改数字 |
| L5 调用方 | Agent 命令行、Workbench 页面、自动出图和发布 | 不自己算，不写第二份计算 |
| L6 保存 | Plot、Sample Result 存进 Library；发布到 Web Library | 保存入口唯一；结果须经用户确认才生效 |

## 关键规则

1. **样品和器件按文件名、近层文件夹、远层文件夹的顺序读取**，数据文件里不另写。读出的值只是建议，用户确认后才算数。测量接力的预先确认范围见 01，不扩大 Agent 的写入权限。→ [01](specs/01_PRODUCT_RULES.md)、[02](specs/02_STRUCTURE.md) §2
2. **不知道就报出来**：读不出就留空，冲突或不确定时提示并按 01 的优先级处理，不猜测。→ [02](specs/02_STRUCTURE.md) §2
3. **原始文件不改写，ID 永不改变**。只支持 V2 资料库，拒绝旧格式和混合目录，不写入、不迁移。Sample、Source、Dataset、Plot、Sample Result 和安全规则 K1–K13 只按数据模型来。→ [03](specs/03_DATA_MODEL.md)
4. **计算和页面分开**：每种类型的计算写成一个独立入口，页面只调它，不在 State 或 UI 里算。→ [02](specs/02_STRUCTURE.md) §3，参照 `AFMPlotComputation`
5. **手动分析、Agent 命令和自动出图复用同一套计算与出图管线**。自动存图不等于自动采用结果。新分析功能做成 Agent 能调用的命令，不再加进 Workbench 界面；桌面 App 现有界面原样保留作保底，不拆，主要用于入库、确认采纳和人工核对（Jack 12-19）。→ [02](specs/02_STRUCTURE.md) §2、§6，[docs/README.md](docs/README.md) §6
6. **新仪器格式只加适配器和映射**，不改标准表格格式。→ [07](specs/07_MEASUREMENT_TABLE_FORMAT.md)
7. **文件夹就是归属，依赖只往下**：新文件放进它所属区域的文件夹；跑 `python3 scripts/check_architecture.py`。→ AGENTS.md › Adding Swift code
8. **先找已有实现**：同样的东西出现第二次，就合到一处，不复制。→ [架构规则](docs/architecture/INDEX.md)
9. **界面和图按 specs**：间距和文字用 `AppSpacing` 与文字角色，Workbench 控件按 06，图里的文字按 05。→ [04](specs/04_UI_RULES.md)、[05](specs/05_PLOT_RULES.md)、[06](specs/06_WORKBENCH_CONTROLS_UI.md)
10. **遵守 Jack 指定的范围和阶段，具体要求看任务的 issue 或 PR**；进度只记在 GitHub issue（路线图 [#323](https://github.com/Jiaze-Li/SpinLab/issues/323)）；相关小问题由 Agent 修复并复验。需后续处理的，关联到接手任务，执行时核对结果。→ AGENTS.md › Feature and architecture work
11. **文档只写现行规则**：任务材料放 PR 和 issue；旧资料只在 [docs/HISTORY.md](docs/HISTORY.md)，不是规则。→ AGENTS.md › Documentation
12. **这些要 Jack 明确同意**：改 specs 里规则的含义（科学或数据语义）、正式写入 Library（包括改已有的生长条件；Library 里的文件一律不直接改）、真实 Rules Book、major 版本、科学定义和产品方向、`architecture-approved` 标签。→ specs/01（Library 写入）、docs/architecture/rules/RULES_AUTHORING.md（Rules Book）、AGENTS.md › Documentation、Adding Swift code、Versioning
13. **授权范围内直接做，完成后汇报**。技术细节由主控决定。合并须满足 [交付门槛](AGENTS.md#default-delivery)，包括当前提交的审查机器人 READY、所有必需检查通过、验收映射核验通过。第 12 条的事项仍须 Jack 明确同意。

    - **安装和清理**：Jack 的 Mac 定期自动安装已核验的正式版本，另行同步主分支、清理符合条件的已合并工作目录。Agent 不安装、不重复清理。正常更新无需 Jack 操作；遇到异常按 [收尾规则](AGENTS.md#change-closeout) 报告。
    - **网站**：资料库和相关 Rules Book 内容变更由 App 自动发布。发布受阻时按 [Web Library](docs/WEB_LIBRARY.md#held-updates) 处理，Agent 不从工作目录发布。研究草稿的保存和同步权限见 [科研操作边界](docs/SCIENCE_OPERATIONS.md#boundaries)。

## 去哪找

| 要做的事 | 先读 |
|---|---|
| 回答"哪些样品……" | [筛选](docs/SCIENCE_OPERATIONS.md#which-samples) |
| 回答"有什么对称性、几重" | [分析工具](docs/ANALYSIS_TOOLS.md) |
| 回答实测数据问题（分析一批 3ω、下一步测什么） | [科研操作说明](docs/SCIENCE_OPERATIONS.md) |
| 加或改一种测量类型的分析 | [02](specs/02_STRUCTURE.md) §3、§6 → [Agent 命令行](docs/architecture/inbox/AGENT_CLI.md) → [Workbench](docs/architecture/workbench/INDEX.md) → [加工作流](docs/architecture/workbench/ADDING_WORKFLOW.md) |
| 导入、确认、归档 | [01](specs/01_PRODUCT_RULES.md) → [Inbox](docs/architecture/inbox/INDEX.md) |
| Sample 数据模型、V2 | [03](specs/03_DATA_MODEL.md) → [Library](docs/architecture/library/INDEX.md) |
| 界面、图、控件 | [04](specs/04_UI_RULES.md)、[05](specs/05_PLOT_RULES.md)、[06](specs/06_WORKBENCH_CONTROLS_UI.md) |
| 修 bug、重构 | [架构索引](docs/architecture/INDEX.md) → 所属区域 |
| 测试 | [测试策略](docs/architecture/TESTING_STRATEGY.md) |
| 每份文档是干什么的、管哪些代码 | [文档地图](docs/DOCS_MAP.md) |
