# SpinLab 总览

这是 SpinLab 文档的唯一入口：讲清 SpinLab 是什么、数据怎么流、每个界面干什么，再指向各主题的权威文档。本页不定义新规则；规则以 `specs/` 为准，两者不一致时以 `specs/` 为准。整体分几层、每层管什么，先看 [specs/02_STRUCTURE.md](../specs/02_STRUCTURE.md)。

## 1. SpinLab 是什么

一个 macOS 科研 app：收下测量文件，确认它属于哪个样品，归档进 Library，然后看图、分析、保存结果。中心对象是 **Sample**。

典型用法：在 PPMS 上测完一批样品的 3ω，把数据拿到 Mac，SpinLab 把每个文件放到对的样品和器件上，然后看整批和单个样品的图，算出 α、β 等结果。

## 2. 核心对象

细则和不变量（K1–K13）见 [specs/03_DATA_MODEL.md](../specs/03_DATA_MODEL.md)。

| 对象 | 例子 | 一句话 |
|---|---|---|
| Batch | PN120 | 一次生长 |
| Sample | PN120 - b STO(001) | Batch + 衬底（处理方式、材料、取向）；ID 永不改变 |
| Device | 0deg、30deg | Sample 上的器件 |
| Source | 一个原始文件 | 原样保存，永不改写 |
| Dataset | 标准化后的一张表 | 每个 Dataset 恰有一个 Source；一个 Source 可按测试条件切成多个（格式见 [specs/07](../specs/07_MEASUREMENT_TABLE_FORMAT.md)） |
| Plot | RAHE · 0deg | 存进 Library 的正式图 |
| Sample Result | α、β、Hc | 每个结果定义只有一个当前确认值 |

## 3. 数据怎么流

导入 → 确认 → 归档 → 看图 → 分析 → 保存（产品规则见 [specs/01_PRODUCT_RULES.md](../specs/01_PRODUCT_RULES.md)）。这对应六层：读取、确认和归档、计算、出图、调用方、保存，见 [specs/02_STRUCTURE.md](../specs/02_STRUCTURE.md)。

1. **测量**：PPMS（另一个仓库的 Windows 程序）每次运行写一个文件夹，里面有 CSV 和日志。
2. **导入**：把文件或文件夹拖进 Inbox。SpinLab 从文件名和文件夹名读出 Sample、Device、测量类型，取值顺序是 文件名 > 最近的文件夹 > 更远的文件夹（目前读到祖父文件夹为止，见 specs/01）。
3. **确认**：读出来的值只是建议，用户确认后才算数。读不出或有冲突时让用户选，不猜。
4. **归档**：确认后的文件作为 Source 存进 Library，再按测量类型标准化成 Dataset。
5. **看图和分析**：在 Library 看样品的数据和图，在 Workbench 分析；结果保存为 Plot 或 Sample Result。

### 适配器和映射

每种文件格式有一个**适配器**负责读文件：`.ibw`（AFM）、`.dat`（PPMS）、`.lvm`（锁相）、`.txt`（RSM）、`.csv`（通用分隔文本），见 `Sources/SpinLabApp/Library/Assets/MeasurementTableAdapters.swift`。每种仪器的列是什么意思，由 Rules Book 里的**映射**说明（例如 3ω 的 SR830 CSV），默认映射在 [docs/architecture/spinlab/rules/](architecture/spinlab/rules/README.md)。新仪器格式只加适配器和映射，不改标准表格格式。

## 4. 界面和用途

| 界面 | 回答什么问题 | 细节 |
|---|---|---|
| Inbox | 这些文件各属于哪个样品？哪些需要我确认？ | [Inbox 架构](architecture/inbox/INDEX.md) |
| Rules（独立窗口，从 Inbox 打开） | 文件名怎么拆、属于哪个工作流、单位和映射 | [Rules 架构](architecture/rules/INDEX.md) |
| Library | 这个 Batch / Sample 测了什么，有哪些图和结果？ | [Library 架构](architecture/library/INDEX.md) |
| Workbench | 用这些数据分析、出图、算结果 | [Workbench 架构](architecture/workbench/INDEX.md) |
| Publish | 把选定的数据发布到 Web Library | [Web Library](web_library.md) |

界面规则：[UI](../specs/04_UI_RULES.md)、[图](../specs/05_PLOT_RULES.md)、[Workbench 控件](../specs/06_WORKBENCH_CONTROLS_UI.md)。

## 5. 不变的原则

- 解析出的值只是建议，用户确认后才算数。
- 不知道就留空；读不出、有冲突或不确定时报出来或问用户，不悄悄猜。
- 原始文件不改写；ID 永不改变。
- 一件事只在一个地方做，一个事实只有一份权威记录（架构规则见 [architecture/INDEX.md](architecture/INDEX.md)）。
- 每种测量类型的计算和页面分开：计算写成一个独立的计算入口，Workbench 页面只调用它（见 [specs/02_STRUCTURE.md](../specs/02_STRUCTURE.md) 第 3 节）。

## 6. 自动化和改进方向

### 现在：先把分析做全

现阶段先把每种测量类型的分析在 Workbench 里做全，并按 [specs/02](../specs/02_STRUCTURE.md) 把计算拆成独立的计算入口。怎么自动调用，是 SpinLab 建好之后的使用管线，放到后期。

### 后期：自动出图和自动分析

自动化不是另一条出图管线，而是计算入口的另一个调用方：归档后，按用户在 Workbench 里保存的预设，调用手动分析用的同一个计算和出图，再用同一个入口把 Plot 存进 Library。依据：[D5 决策稿](architecture/spinlab/README.md) §0.1–0.2、§4（参考稿，不是规范）。AFM 已经这样做（`Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/Automation/AFMAutoPlotService.swift`）；其他类型等计算入口都做好后，再建一个所有类型共用的自动运行框架（[#452](https://github.com/Jiaze-Li/SpinLab/issues/452)）。

设想的用法：数据从实验室电脑拷到 Mac 后，不用发命令，SpinLab 的脚本自动处理、出图、发布，几分钟后就能在网页上看图，AI 的分析建议也写好了。固定的部分用脚本和明确规则，不交给 AI 自由发挥，这样结果不漂移、可复查、省 token；AI 只在这之上写建议。需要时仍能手动分析。

自动保存图不等于自动采用结果：α、β 等 Sample Result 仍由用户确认。

### 已定（目标，尚未实现）

- 样品和器件只从文件名和文件夹名读，CSV 里不另写。
- 3ω 的 SR830 CSV 映射要读 PPMS 的完整 CSV（`details/` 里的 `_full.csv`）；这是映射和导入的一个小改动。

### 界面方向（目标，未批准）

- 主路径以 Batch 为中心：导入一批 → 自动放到各样品 → 直接看整批的图；单个样品走 Sample 页。
- Inbox 对每个文件写明 Ready、需要确认或跳过，并写原因；归档后直接跳到这批的图。
- 分析从图进入，保存只有一个入口，写清存到哪里、替换什么。
- Library 路径、备份、Rules、发布等设置移出主路径。

## 7. 文档地图

| 主题 | 权威文档 | 说明 |
|---|---|---|
| 整体结构 | [specs/02_STRUCTURE.md](../specs/02_STRUCTURE.md) | 六层、每种测量类型的约定、哪些类型还不符合 |
| 产品规则 | [specs/01_PRODUCT_RULES.md](../specs/01_PRODUCT_RULES.md) | 导入、确认、归档的行为 |
| 数据模型 | [specs/03_DATA_MODEL.md](../specs/03_DATA_MODEL.md) | 新工作的目标模型，不代表都已实现 |
| UI、图、Workbench 控件 | [04](../specs/04_UI_RULES.md)、[05](../specs/05_PLOT_RULES.md)、[06](../specs/06_WORKBENCH_CONTROLS_UI.md) | 各有一个负责文档 |
| 标准表格格式 | [specs/07_MEASUREMENT_TABLE_FORMAT.md](../specs/07_MEASUREMENT_TABLE_FORMAT.md) | 所有表格类测量的 Dataset 格式 |
| 代码怎么组织 | [architecture/INDEX.md](architecture/INDEX.md) | 再进各区域：Inbox、Library、Rules、Workbench |
| Agent 工程规则 | [AGENTS.md](../AGENTS.md) | [CLAUDE.md](../CLAUDE.md) 只是指向它 |
| 任务顺序和进度 | [GitHub issues](https://github.com/Jiaze-Li/SpinLab/issues)，置顶 [roadmap #323](https://github.com/Jiaze-Li/SpinLab/issues/323) | 仓库文件里不记进度 |
| 进行中的任务 11 | [execution/](architecture/spinlab/execution/README.md) | 任务 11 关闭时删除 |
| Web 版本和导出 | [ecosystem.md](ecosystem.md)、[web_library.md](web_library.md) | |
| Jack 的开发习惯 | [philosophy.md](philosophy.md) | 理由，不是规则 |
| 历史与参考 | [历史设计索引](architecture/spinlab/README.md)、[experiment-data-contract.md](experiment-data-contract.md)、[library-architecture-audit.md](library-architecture-audit.md) | 只作参考，不约束当前实现 |

任务材料（brief、设计、审计、证据、交接）放在 PR 和 issue 里，不进仓库（见 [AGENTS.md](../AGENTS.md) › Documentation）。
