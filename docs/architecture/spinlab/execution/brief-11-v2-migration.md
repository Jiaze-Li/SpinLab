# Task 11 — 旧 Library 受控迁移到 Storage V2

## 本次授权与阶段

2026-11-28 用户确认：下一步先开展 **Task 11A：迁移准备度与兼容性审计 / 设计**，开独立 Design Draft；完成必要的 V2 消费者适配后，才进入 Task 11B（迁移工具与副本验收），最后真实库迁移须单独明确授权。本文件为初始任务 brief，不是已审查的最终设计，也不授权实施、读取真实 Library 内容或执行迁移。

基线：main `03033959f402952f89f69834560bbf850da2bf2b`，#246 已合并（v6.12.0）。依据 [共同骨架](../../../../specs/03_DATA_MODEL.md)、[Task 10](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/spinlab/execution/brief-10-storage-v2.md)、[Task 5](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/spinlab/execution/brief-5-afm-standard-assets.md)、[Task 6](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/spinlab/execution/brief-6-afm-workbench.md)、[Task 7](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/spinlab/execution/brief-7-afm-automation.md)、[Task 12](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/spinlab/execution/brief-12-workbench-sample-results.md)、[Task 12 设计](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/spinlab/execution/design-12-workbench-sample-results.md)、[AGENTS](../../../../AGENTS.md) 和 [Roadmap](https://github.com/Jiaze-Li/SpinLab/blob/99e93e30/docs/V5_ROADMAP.md)。项目规则与 Deliver 职责保持分离。

## 2026-11-28 收口（审计验收与最终设计）

Audit A（真实库只读数据可再生性；脱敏汇总见 [`audit-11-real-library-summary.md`](audit-11-real-library-summary.md)，完整报告只在本机）与 Audit B（[`audit-11-cross-workflow-architecture.md`](audit-11-cross-workflow-architecture.md)）已验收；用户在 #247 评论中确认产品方向。最终路线与实施拆分见 [design-11](design-11-v2-migration-readiness.md) §0、§4：

- 唯一正式库，V1 仅作完整静态备份；不可替代科研信息无损保全，可重算旧 Plot/Pack/指标不建兼容层。
- 公共能力先行：测量上下文 + 每样品 Source 副本 + Source-only（WP1）→ 表格 Dataset 与 PPMS/LVM/RSM 适配器（WP2）→ 公共查询与列/通道定位（WP3）→ AHE 入库→分析（含 Workbench 来源缝首份实现）→正式 Plot/Result 闭环作为首个真实消费者（WP4）→ 其余工作流分批（WP5–WP7）；V2 一致备份（WP0）可并行。
- PR 交付按 [design-11 §4.3](design-11-v2-migration-readiness.md#43-pr-交付计划2026-11-28-用户确认) 的八 PR 目标（含 #248）组织，工作包仍是独立验收单元：WP1–4 一次设计、两批实施；WP5–6 与 WP7 直接适配；WP0/8 统一安全设计与实施；WP9 单独授权。原有验收、依赖、真实库每一步授权及 Task 11 未完成状态不变。
- 用户已确认项见 design-11 §5.1；Worker 采纳的技术决定见 §5.1b；仍待用户决定的事项只有 §5.2（P-2 至 P-4；P-1 已按 §5.1c 决定）。最终补充决策（§5.1c）：MR 仅保留数据分类并经 Source-only 保全原始文件、不保留专属 Workflow；旧 Measurement Set 为纯显示分组，不迁移，随静态备份保全；WP8 先验证 Batch/Sample 记录再登记 Source。

## 目标

在不损失已有科研数据、身份、语义及必要工作流的前提下，让真实旧 Library 最终可以安全切换到 V2。迁移不等于目录搬运，也不等于所有 Workflow 全部重构。11A 先用代码事实、已有验收证据与必要的隔离测试确定真实阻塞项，再决定迁移的最小可行范围、消费者适配顺序与迁移设计。

## 已知基线（待按源码核对）

- Task 10（#228/#229）完成布局版本、记录路径、Batch Growth 权威与 V1 兼容基础，未搬迁真实库；Task 5（#234）、6（#241）、7（#244）完成 AFM 标准 Source/Dataset、正式 Plot 及自动出图的 V2 路径。
- Task 12（[#246](https://github.com/Jiaze-Li/SpinLab/pull/246)）完成 AHE 数值显式赋值，PR 验收报告明确 V2 AHE 输入尚未迁移到标准数据，V2 赋值被禁用。这是已知兼容性缺口，不等于必须把全部 AHE/RT/3ω 功能一次性重写；其余路径的支持程度仍待审计。
- 正式任务 11 尚未完成；旧消费者兼容验证是实际迁移前置条件。RT/3ω 的新增 Result 赋值能力并非已有能力，不能仅因未做而默认列为迁移阻塞。
- PR/文档报告是已有证据，不冒充本轮运行验证；本次尚无真实 Library 清单或本机共享技术债看板证据。

## 11A：审计与设计交付

### A. 功能与路径兼容矩阵

对照当前 main 实际代码和合同，覆盖 V1 的两种 Batch 路径以及 V2 正式路径。每个消费者记录：用户行为、读写对象和权威、代码路径/符号及基线、V1 现状、V2 实际支持/明确拒绝/未知、迁移后影响、证据类型、最小修复建议。不能只因入口存在就判定可用。

至少核查：
- Library 创建/打开/搜索/筛选/编辑、Batch 与 Sample 归属、Growth、Result Definitions 和当前值、Registry/XLSX 同步与 Recompute、手机新建/笔记与 Publish/网页投影；
- Inbox 路由、Apply、原始文件、Sidecar、measurement_sets.json、measurement_data.json、测量/通道/条件及去重；AFM、AHE、RT、3ω、XY 和其他当前启用的 Workflow 按实际代码盘点，不假设都使用同一数据格式；
- Workbench 分析、图/历史 Analysis Pack 的保存、打开、恢复、导出、跨样品图、AHE Result 赋值；AFM 正式 Plot 与自动出图的切换/恢复；
- 废纸篓、恢复、永久删除、共享依赖、历史归属、备份、单写者租约、索引重建、错误/中断后的 fail-closed；所有直接拼 V1 路径、绝对路径、旧 key 的消费者。

分类建议：①必须迁移前解决（既有必要能力丢失、数据/归属/写入不安全）；②可以保留的明确兼容路径（有权威、读写与删除边界，满足 V2 版本合同，无双写或静默回退 V1 正式记录）；③不阻塞、后续按需适配（如尚不存在的新功能）。实际取舍以证据为基础，涉及用户可见退化或科研语义的选择须明确确认，不能用“明确拒绝”冒充功能兼容。无必要不新增统一框架。

### B. 数据清单、语义映射与冲突

设计完整预检/对账清单，覆盖活跃及废纸篓 Sample、合法唯一 sampleUID、历史 legacySampleKey 映射（手工/手机新建无旧 key 合法）、Batch 归属、旧 sampleKeys、Growth 重复/冲突、未知字段、Result Definition ID 与精确数值/单位/空值、Registry/提交与笔记、原始文件及其哈希、测量集/Sidecar、历史图/Pack/共享资产和外部/绝对路径引用、AFM 已有资产与关联（如实际存在）。区分可重建索引与正式数据、独立信号与多通道、明确旧数据映射与无法确定的来源。只报告无法解释的冲突、孤儿或未知，不猜测、不自动合并、删除、补零、覆盖、标准化科研内容或自动重算结果。

明确每类数据的迁移策略（保留/忠实转换/可验证重建/受控兼容/需人工决定）、输入输出身份映射及对账标准。保留原始字节和历史必要元数据，按 K5–K12 保持科研归属/依赖和唯一权威。无可信来源时，不虚构 Source/Dataset/Plot 关系；未登记文件不得被当作垃圾删除。

### C. 迁移与恢复设计（本阶段不写实现）

比较最小可行的副本构建与切换方案，并给出推荐及风险：源库保持完整、只读预检、备份及恢复验证、隔离副本预演、结构/语义对账、版本标记与单写者、切换前重新校验源状态、切换提交边界及中断恢复、切换后验收与可执行回退。明确旧 App 不可写 V2、新 App 仍须支持合法 V1；禁止半迁移/双写/静默路径回退。说明切换后已有新写入时的回退限制及避免数据丢失的策略，不默认覆盖新数据。复用已有保护机制，不提前创建通用迁移引擎、历史库或第二套数据库。

### D. 执行顺序与交付

1. 提交 `design-11-v2-migration-readiness.md`：源码证据、兼容矩阵、数据清单、阻塞项及最小独立任务、迁移/恢复方案、风险和验收计划，明确未验证及待用户决策。
2. 依据矩阵提出必要的消费者适配顺序及独立范围；可并行则不强制串行，不以完成所有未来 Workflow 为前提。11A 不实施这些修复。
3. 11B 在必要兼容验证及设计确认后另行授权，实施迁移工具、隔离副本与失败/恢复验收；真实库迁移仍为单独授权。涉及真实数据格式迁移的 major version 按 AGENTS 另行明确批准，不因本 design PR 自动授权。

## 11A 验收（设计级，不宣称迁移完成）

- AC1：所有当前相关消费者有可定位证据、兼容状态、用户影响及明确未验证项；#246 已知限制得到核实，没有把新功能缺失误当旧功能回归。
- AC2：完整数据清单与对账/冲突规则覆盖上述对象，保持 K1–K13 与单一数据权威；列出必须人工确认的科研语义，不擅自决定。
- AC3：迁移准备阻塞项、可保留兼容项、后续非阻塞项边界清楚；每个必要适配有最小范围、依赖与独立验收，不默认全面重构。
- AC4：11B 方案包括隔离预演、哈希/身份/语义/引用对账、实际工作流回归、切换/故障注入/回退及正式迁移放行条件；明确真实数据读取、复制及迁移的授权边界。
- AC5：设计结论按 Deliver 现行规则完成独立审查，未确认产品/科研选择显式保留；本 PR 只收口设计，不勾选 Roadmap Task 11，不宣称实现或运行验收通过。

## 不做

不改 Swift、算法、存储 schema、原始文件、正式 Library 或真实科研数据；不搬迁、不清理旧文件、不改 AppVersion、不新建重复任务看板、不自动合并。隔离合成夹具可用于证实疑点，真实数据及其副本须另行授权。文档只定义项目范围与验收，通用工作流程由 Deliver 管理。


> **阶段 B 说明（Growth 数据契约，2026-11-30）：** V2 中 Registry/Excel 只预填统一 New Sample 表单，不再直接创建样品、刷新样品或写 Growth/旧 Batch 生长数值；Search/Compare/Workbench/Web 读取标准 Growth 投影。真实库迁移、Growth 清洗与歧义对账仍属阶段 C（Task 11 WP8/WP9），未实现、未授权。
