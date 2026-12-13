# 历史资料

本页只列已移出工作区的旧资料，每份给一个固定版本的链接。链接都指向提交 `255d2bf`（`main` 上删除这些文件之前的最后一个提交），那个版本里每份文件都还在。它们不是现行规则，新工作不用读；只在要查某条规则当初为什么这样定时才看。现行规则见 [CLAUDE.md](../CLAUDE.md) 和 `specs/`。

旧资料不放回仓库：任务材料（brief、设计、审计、证据、交接）放在 PR 和 issue 里，旧版本在 Git 历史里（见 [AGENTS.md](../AGENTS.md) › Documentation）。代码注释里写"(docs/HISTORY.md)"的，就是指本页的某一份。

## 审计记录

| 文档 | 内容 | 现行规则在哪 |
|---|---|---|
| [Library architecture audit](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/library-architecture-audit.md) | Registry/Obsidian 时期的 Library 审计；§13.6/F1 讲字段归属 | [03 数据模型](../specs/03_DATA_MODEL.md)、`LibraryFieldOwnershipRuleBook` |
| [Experiment data contract](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/experiment-data-contract.md) | 早期数据契约（`sampleKey` 身份）；上面审计的基准 | [03 数据模型](../specs/03_DATA_MODEL.md)（现行身份是 `smp_` 编号） |
| [AHE_LABEL_KEY_AUDIT](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/AHE_LABEL_KEY_AUDIT.md) | AHE 坐标轴文字和数据键 `"Hc"`/`"R_AHE"` 的耦合 | [PLOT_DISPLAY_SPEC](architecture/workbench/PLOT_DISPLAY_SPEC.md) §7 |
| [MAGNETIC_FIELD_STORAGE_AUDIT](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/MAGNETIC_FIELD_STORAGE_AUDIT.md) | 磁场存储单位从 Oe 改成 Tesla 的过程 | [PLOT_DISPLAY_SPEC](architecture/workbench/PLOT_DISPLAY_SPEC.md) §3 |
| [UNIT_LABEL_AUDIT](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/UNIT_LABEL_AUDIT.md) | v5.5.5 时出图单位和标签的状态 | [PLOT_DISPLAY_SPEC](architecture/workbench/PLOT_DISPLAY_SPEC.md) |
| [WORKBENCH_LAYOUT_OWNERSHIP_AUDIT](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/WORKBENCH_LAYOUT_OWNERSHIP_AUDIT.md) | 分栏宽度丢失和 NSSplitView 崩溃的事故记录 | [SHELL_BLOCKS](architecture/workbench/SHELL_BLOCKS.md) |

## 早期科研决策稿

科研例子和领域推理，只作参考，不约束实现。

| 文档 | 内容 |
|---|---|
| [D2 数据接入 v0.1](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/spinlab/decisions/SpinLab_D2_数据接入决策稿_v0.1.md) | PPMS/LVM 通道和实验解释、未知信息与来源规则 |
| [D4 共享分析能力 v0.1](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/spinlab/decisions/SpinLab_D4_共享分析能力决策稿_v0.1.md) | AFM/AHE 的计算输入、方法、有效配置和 Workbench 边界 |
| [D5 自动化 v0.2](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/spinlab/decisions/SpinLab_D5_自动化与_Spin_Cat_决策稿_v0.2.md) | 自动化流程、候选和正式结果分开、Spin Cat |

更早的设计（D6-A/B、G0、G1-01、新数据库 v0.2）已不在工作区，也不是现行约束。

## 规则文件里移出的背景

[specs/ 精简前的版本](https://github.com/Jiaze-Li/SpinLab/tree/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/specs)：当时的版本号标注、迁移前后对照表和历史说明。

## 已完成的任务执行包

| 文档 | 内容 | 现行规则在哪 |
|---|---|---|
| [任务 11（V2 迁移，#322）执行包](https://github.com/Jiaze-Li/SpinLab/tree/b9a6d8f40a267768e9e1a87fcdfc7efb201ccc66/docs/architecture/spinlab/execution) | V2 迁移、Growth 数据契约、P2/P3/P5 设计与审计材料（固定指向删除前的 `b9a6d8f4`） | [03 数据模型](../specs/03_DATA_MODEL.md)、[07 标准表格格式](../specs/07_MEASUREMENT_TABLE_FORMAT.md) |
