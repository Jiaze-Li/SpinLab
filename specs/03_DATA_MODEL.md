# SpinLab 数据模型

Status: active. 本仓库 Sample 中心数据模型的唯一权威：对象、编号、关系、K1–K13 安全规则与存储边界。任何任务涉及这些概念时先读本页；不在单个任务里重新讨论，要改先改本页并在同一 PR 说明。

- 本页描述已批准的目标模型，不等于当前 Swift 都已实现。改动旧记录或兼容逻辑前，先核对实际 Swift 模型与 [Library 架构](../docs/architecture/library/INDEX.md)；不得把现有格式悄悄重新解释为目标模型。
- 现有 Inbox sidecar 字段、标签规范化与入库输出见 [OUTPUT_CONTRACTS.md](../docs/architecture/inbox/OUTPUT_CONTRACTS.md)；导入确认与归档安全约束见 [01_PRODUCT_RULES.md](01_PRODUCT_RULES.md)。实现与目标不一致时，在任务中写明差异，只实施约定范围。

## 有哪几种东西

| 类型 | 含义 | 编号前缀 |
|---|---|---|
| Sample | 样品 | `smp_` |
| Result Definition | Library 全局定义的科研结果格子：名称、单位、用户指定的限定条件（如 `300 K`、`30° device`） | `rdef_` |
| Sample Result | 一个 Sample 在某 Result Definition 下被用户确认的当前数值；手填与 Workbench 写入是相同的数值槽位 | 由 Sample 记录 + `definitionID` 定位 |
| Source | 原始仪器文件；每份已登记 Source 有且只有一个 Sample 科研归属 | `src_` |
| Dataset | 从一份 Source 忠实标准化出的独立数据集；每个 Dataset 恰有一个 Source | `dst_` |
| Analysis output（后续） | Workbench 的计算候选/独立保存的分析成果（含 `Hc`、`R_AHE`、`alpha`、`beta` 等）；用户确认后才可写入 Sample Result | 独立计算成果沿用预留 `res_`（目标，尚未实现） |
| Plot | 图，连同画图用到的曲线数值；依赖一个或多个 Dataset，涉及的 Sample 由来源链推导 | `plt_` |
| Snapshot | 用户主动保存的一份定格 | `snp_` |
| Attachment | 照片、笔记 | `att_` |
| 链接 | 记录 Source 的唯一 Sample 归属或资产之间的有效依赖；不重复登记可推导的 Sample 关联 | 无 |

## Batch 与 Sample 是什么（实验室约定）

这一节定义词的含义，是本仓库对 Batch / Sample / Substrate 的唯一权威说法；其他文档不得另写定义，只引用这里。

- **Batch = 同批样品的组织单位。** 通常由初次共同生长建立，如 `PN122`、`SRO xxx`；保留 Batch ID 与 Sample 归属，后续生长不会自动新建 Batch。**生长本身是 Growth**（见 [Growth 数据契约](https://github.com/Jiaze-Li/SpinLab/blob/b9a6d8f40a267768e9e1a87fcdfc7efb201ccc66/docs/architecture/spinlab/execution/design-growth-data-contract.md) §3）：一次实际发生的生长操作，拥有稳定 ID、类型、发生日期、顺序、规范参数与参与的 Sample UID 集合，参数只保存一次；一个 Sample 的 Layer 由其实际参与的 Growth 按顺序推导。本条替换旧“Batch = 一次 PLD 生长”的说法。**现状（阶段 B，2026-11-30）**：Growth 的存储与提交边界、桌面 New Sample/Add Layer/Edit、分层 Detail、手机 New Sample/Add Layer/Edit（经待收队列）、Registry 预填及 Search/Compare/Workbench/Web 消费者已接入（V2 Library）；真实库迁移（阶段 C）尚未实现；未采用 Growth 记录的 Batch 在迁移前仍按下文旧 Batch 级生长条件读取（V1 不变）。
- **Substrate 信息有三项：** 处理方式（`o` 原始未处理、`b` 烘烤过〈backed〉、`HF` 酸洗过）、衬底种类（如 `STO`）、取向（如 `001`、`110`）。没有写处理方式，等同于 `o`；写不写对用户没区别。
- **Sample = 同一个 Batch 内、Substrate 信息相同的衬底，算一个样品。** 定位一个样品需要 `Batch + Substrate`，只靠 Batch 不够，因为一炉里有很多衬底。Sample 是物理层面的"不可区分类"，不是物质层面的一片：同炉里两片相同的衬底，现实中不同，但在现有实验条件下无法区分，记录里算一个 Sample。
- **器件（Device）= 在一个 Sample 上光刻出来的结构**（Hall bar、crossbar 等）。器件属于 Sample，不是独立实体，没有自己的编号前缀；同一 Sample 上可以有多个器件，用电流方向相对衬底晶向的角度标识（如 `0deg`、`30deg`），必要时加编号；只有编号、角度未知的器件（如 `device2`）也是合法器件，照常分析，角度以后再补。V1 中一个 Sample 下混有多个器件的测量文件是正常的，不拆 Sample，迁移也不拆。器件角度是器件属性；测量时样品台的转角（如 CSV 的 `target_angle_deg`）是测量条件，两者不混。
- **Batch 不需要另外造不含意义的 UID**，以用户的 Batch ID 表示一次 PLD 生长的归属。Growth Parameters（生长温度、氧压、激光能量等已确认的共同生长条件）科研权威在 Batch；Sample 只通过 `batchId` 使用，不能独立修改同一生长事实。V1 的 `LibraryBatch.numericTags` 与 `LibrarySample.numericTags` 可能重复记载相同 Registry 值，这是兼容实现，**不等于两个权威**。Numeric Tag 只是旧字段容器，非所有 Numeric Tag 都是 Growth Parameter；字段归属参照 `LibraryFieldOwnershipRuleBook`，未知保持未知。任务 10 收敛新路径及读写权威；任务 11 迁移真实重复值，发现冲突须报告而非自动选边。

**这是人的约定，不是机器要强制的规则。** 创建样品是人做的事，人知道哪些衬底算一个样品。程序不判断两条记录是不是"同一个样品"，不做查重、不拦截、不合并、不补全处理方式（见 K2、K3）。只有出现真正需要这个判断的功能时才加，且应只作提示。同理，补全处理方式、合并旧库里按旧规则拆开的重复样品，都要等有具体功能需要时再做；合并会改动真实数据，还需用户决定并先备份。通用原则：机器做的事必须有具体用处，没有就不做。

同炉、同衬底的两片无法区分，这是有意的设计，不是缺陷。现行身份以 `smp_` 编号为准。

## 统一数据治理原则

**输入可以多样，科研语义必须统一；严格约束格式与物理含义，宽松处理实验条件与科研判断，只做有实际价值的结构化。** 标准化的目标是降低数据熵、提高科研效率和下游复用性，而不是穷尽记录、制造更多分类或建立统一的超级模块。

- Growth：桌面、手机 HTML、Excel 等来源通过共同的字段定义、类型、单位、归属与写入契约形成正式生长记录。具体 Growth 模型见 [Growth 数据契约](https://github.com/Jiaze-Li/SpinLab/blob/b9a6d8f40a267768e9e1a87fcdfc7efb201ccc66/docs/architecture/spinlab/execution/design-growth-data-contract.md)。已实现：Tag Dictionary、V2 `batch.json.growths` 存储与统一提交边界（`LibraryStore+Growth`）、Desktop/HTML 表单、Rules Book Growth Type、Registry 预填（V2 中 Registry 只预填 New Sample，不直接创建样品、不写 Growth）、手机待收（确认/放弃）及 Search/Compare/Workbench/Web 消费者。目标：真实库的 Growth 迁移（随任务 11）。
- Measurement：原始 Source 不改写；独立标准化入口只负责忠实解析、结构及有依据的单位表达，未知保留未知。Workbench 和自动化消费标准 Dataset；平滑、背景扣除、拟合等属于独立分析步骤（K7、K12）。 表格 Dataset 的存储格式见 [07_MEASUREMENT_TABLE_FORMAT.md](07_MEASUREMENT_TABLE_FORMAT.md)。
- Result：人工录入与 Workbench 输出遵守共同的指标含义、规范单位与确认写入契约。实验条件、拟合范围及分析配置可作参考或留在科研过程记录中，不强制成为 Result 身份、不自动生成新 Definition。一个 Sample 在一个 Definition 下仍只有一个人工确认的当前值（K8–K10）。物理量及模型不同必须区分，单位可在已知兼容时规范换算；代表性与可比性由人判断。后续标准指标的具体接入见 [brief-4 补充原则](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/spinlab/execution/brief-4-parameters.md#后续标准-result-接入原则2026-11-30)。
- 同一科研事实只保留一份正式权威；Notebook、Workbench、Compare、Web、AI 等通过共同查询/投影消费，不各自定义或重复维护权威。来源适配、标准化、校验、正式写入及分析各自负责，共用真正可复用的底层能力，不要求不同业务使用相同存储形态。
- 不确定的来源信息保留原文或明确未知，必要时请求人工确认；不编造数值、单位、物理量和归属。人工确认不能绕过身份、类型、单位兼容、数据安全与写入保护。

以上为已确认的跨业务原则，具体实现随真实消费者逐步落地；本页不授权实施 Result 重构、变更科学算法或迁移真实 Library。现有 Result Definition Catalog、Sample 当前值与 Source/Dataset/Plot 权威保持不变。

## 规则

每条前面的编号供任务合同引用。

- **K1 编号永不变。** 编号在创建时生成（手写随机；手机提交由提交单号确定性换算，重复拉取不重复创建），之后不因改名、换批次、移动文件、重启、重试而变化。
- **K2 编号不含含义。** 编号不由名字、批次、衬底、路径或文件内容推算，也不拼接其他对象的编号。
- **K3 建几个就是几个。** 用户明确新建两次，就是两个样品，即使名字、批次、衬底完全相同。程序不判断两个样品在现实中是不是同一片。
- **K4 同一次操作不重复生效。** 同一次点击因卡顿、重试、重复触发被提交多次，只产生一个结果。
- **K5 科研归属与依赖分开。** Measurement 是一次针对单个 Sample 的测量，本阶段不新增独立 Measurement 实体。一个 Sample 可拥有多个 Source，每个已登记 Source 恰有一个 Sample 归属；一个 Source 可产出零个、一个或多个独立 Dataset（零个即 Source-only：合法原始文件已保存但尚无标准 Dataset，不冒充可分析数据，见“测量上下文与 Source-only”；现行 `ingestAsset` 仍要求至少一个 Dataset，由 Task 11 WP1 放开），每个 Dataset 恰有一个 Source。Dataset 的 Sample 由 Source 推导。一个 Plot 可引用一个或多个 Dataset（同一样品不同条件或不同样品）；Plot 涉及的 Sample 经 Dataset → Source → Sample 推导，不额外保存 Sample—Dataset 或 Sample—Plot 归属行。SQLite 是这些直接关系的唯一权威。共享的是对数据的使用权和引用，不是一次测量的科研归属；同一个 Source 不得被两个 Sample 共同拥有。底层依赖允许多对多，但须验证各关系的类型与基数。
- **K6 取消引用不等于删除。** 解除允许独立管理的引用只改变该引用，不删除素材或影响其他引用；唯一的 Source—Sample 科研归属不是任意可共享/取消的普通引用。不得通过 Share/Unlink 使 Source 或其 Dataset 出现多重或空的有效科研归属。归属更正如有实际需要另行提供明确的人工操作（目前未提供）。
- **K7 原始文件不改写。** Source 的内容登记后不被修改。标准化只做格式、结构、有依据的单位换算，以及为补齐工作流必需列所做的、没有任何可选参数的确定性换算（如 3ω 由锁相电压 ÷ 电阻得到激励电流）；同一工作流内各来源格式的标准文件带同一套必需列。一个 Source 内不同固定测试条件/独立信号可形成多个 Dataset；连续扫描轴不机械拆分，同一器件的多个读数通道也不拆分（测不同器件的通道是独立信号，如下述 RT）。Workbench 与自动化只消费标准 Dataset，不分别解析原始文件。凡需要做选择的处理（平滑、扣背景、拟合、选区间、选模型）属于分析，产出是分析候选、Result 或 Plot。RT 文件的每个通道测的是一个独立器件，属于独立信号：同一 Source 的每个有数据的已确认通道各形成一个单通道标准 Dataset，并记录该通道自己的器件（`wafer` 表示不做器件、直接在整片上测）。没有数据的通道不生成 Dataset 并提示。同一 Source 有两个及以上有数据的通道时，任一通道的器件不明则整个 Source 保持 Source-only 并说明原因，不按通道号猜。
- **K8 Sample Result 只有当前值。** Library 级 Result Definition 先规定用户需要哪些科研数值、单位和可选限定文字（`@300 K`、`@30° device` 等），Sample 中按 `definitionID` 保存一份被确认的当前值；手填与 Workbench 只是两种写入入口。修改经用户一次明确确认后覆盖旧值；未确认不生效，不保留日常值历史。Definition 未填写时只是空槽位，不制造零值。Workbench 写入的 Result 带完整来源记录（参与计算的每一个 Dataset 的 Sample UID、Dataset ID 和 revision，写入前逐一核对），手填的值没有。来源可以属于别的 Sample（例如借用姐妹样品的 RT）：用户选择的输入不被拒绝，只提示，并按它自己的 Sample 记入来源；写入前核对的是每条来源记录与 Library 一致（该 Dataset 确实属于记录的 Sample）且 revision 未变，并且至少一个来源属于目标 Sample；V1 旧库的输入没有 Dataset 身份，因此也不带来源。
- **K9 人工最终决定。** Workbench 计算输出不能自动改 Sample Result；用户明确指定目标 Definition、看到提示并确认后才可写入。用户可人工填写或覆盖同一槽位。Definition 的限定文字不是每次测量的来源证明，系统可提示不匹配，但不替人作最终科研判断。已有 Source、Dataset、Plot、Sidecar 不被反向改写。
- **K10 仅 Live 计算成果随输入失效。** 对声明了依赖的 Live 分析产物（包括相应 Plot/派生计算 Result），Dataset、有效输入、计算方法等变化须标记过期并按正式提交边界保护；**用户确认保存的 Sample Result 是独立当前值，不自动清空、不自动重算、不因上游测量文件改变而静默覆盖。** 将来建立明确的持续依赖关系时必须另立消费者合同。
- **K11 快照不跟着变。** Snapshot 保存当时的输出和所用的输入值，之后不随任何修改而变。
- **K12 不知道就留空。** 归属、单位、通道含义不明确时保持"未知"，不按文件名、通道号或最相近的名字猜。
- **K13 损坏不等于不存在。** 文件读不出来、索引缺失时报错并停止，不当作空库继续写。

**两层 Result 的物理组织（已实现）：** Library 保存一份共用 Result Definition Catalog（`_spinlab/result_definitions.json`）；各 Sample 的正式 `sample.json` 新增可选的 `results` 当前值映射。一个 Definition 可以在许多 Sample 显示，但只有填值的 Sample 才有记录。Definition 稳定身份不由显示名/限定文字计算；已被使用的定义不能无提示改变科学含义或被删除。Result Definition 的限定文字不要求携带完整 Measurement Condition、Sidecar 或 Analysis Configuration。测量的真实固定条件与扫描轴仍由 Source/Dataset 的 Sidecar 体系保存；分析配置在 Workbench/已保存分析产物中管理。当前数值不在 SQLite、`numericTags`、`measurement_data.json` 中再存一套；Storage v2 与资产库不得为其新增第二权威。

**Dataset 同 ID 更正的安全底线（已实现）：** 只允许同一 Source 的同一信号做忠实解析或有依据的解释更正；更正启动时记下该 Dataset 的当前内容标记，正式提交前再次核对。若期间已被其他操作更新，则拒绝过期提交并报告冲突，不让晚完成的旧任务覆盖新确认的内容。同一操作的重复提交不生效两次；更新成功后按 K10 使下游结果过期。单写者保证提交串行，但不能代替过期校验。不要求建立历史版本库或跨进程协调日志。表格 Dataset 的科研更正（Jack 决定，2026-12-04；已实现）：选错的通道或源列经用户明确确认后可在同一 Sample、独立信号组数不变时更正为另一通道或源列；不得更换 Sample、拆分或合并信号。按通道生成的 RT Dataset 逐个更正，只能改它自己的通道（不能改成同一 Source 另一 Dataset 占用的通道）和器件；整个文件共用的工作流与条件不经单个 Dataset 更正。

**Live / Snapshot 提交的安全底线（每个 Live/Snapshot 消费者都须满足）：** 此段只针对存在真实依赖的 Live 计算产物，不对 Sample 当前 Result 格子强制自动失效。后台计算只产生候选输出；把已有 Live 分析 Result/Plot 发布为 `current` 时，须在**同一不可交错的正式提交边界**内核对全部直接及传递依赖的当前标记、方法/配置/归属和该 Live 对象自身的定义/状态标记，并完成输出发布与状态更新。输入变更及其下游失效必须与发布共享这一串行提交次序；不能先检查再放开保护、随后另行标记 `current`。若标记或绑定已变，拒绝旧输出、保持过期状态；即便值从 A→B→A 也不能把旧任务重新判为有效。用户主动保存 Snapshot 时，同样须在不可交错的提交确认点核实所固定的 Live 输出、完整依赖及归属，并且只在必要的不可变内容可读、固定成功后宣告 `saved`；有并发变动则拒绝/重试，不产生伪有效快照。可用单写者内的串行临界区/本地事务满足，具体存储与恢复策略由各消费者设计；不要求跨进程 CAS 或新日志系统。

## 存在哪里

### 当前 V1（仍然有效的实际路径）

- 样品的正式记录仍在现有 Batch 抽屉下：`batches/.../<batch>/samples/<sampleKey>/sample.json`；原始测量文件与 `measurement_sets.json` 等也按旧位置处理。这里的 `...` 包括已有的批次前缀目录兼容布局。
- 现有根目录 `samples/<sampleKey>/_spinlab/`、`samples/<sampleKey>/charts/` 保存分析索引与产物；多样品图仍可能位于 `_spinlab/multi-sample/charts/`。**这不是第二个 Sample 实体**，只是旧的产物目录。
- 现有旧库不搬家、不批量改写。仅保留已授权的旧 Sample UID 原位补发例外（先预演、备份、校验）；不动原始文件、测量和旧图。
- Result Definition Catalog 保存在 Library 下单一 JSON 配置（`_spinlab/result_definitions.json`），Sample 当前 Result 数值保存在该 Sample 的 `sample.json`；旧库数据不搬家。Source/Dataset 等资产与关联登记在 SQLite，不复制 Result Definition/当前值；大文件仍存文件系统。

### Storage v2 目标（V2 路由与资产存储已实现；真实旧库迁移未实现，见任务 11）

```text
Library/
├── records/                            # V2 新增顶层；避开 V1 已知路径冲突（不等于旧版安全）
│   ├── batches/<batchID>/batch.json    # Batch 共享信息
│   └── samples/<sampleUID>/sample.json # 唯一 Sample 正式记录
├── storage/<assetID>/...              # 有文件内容的 Source/Dataset/Plot/Attachment 等
└── _spinlab/library.sqlite            # Asset 登记、关系、位置与校验
```

> V2 记录树放在新的顶层 `records/` 下，不复用 V1 已占用的 `batches/` 与 `samples/` 名字，避免已知路径冲突。**这不能保证旧版 App 安全**：旧版打开 Library 可能创建 `index/`、`batches/` 并重建索引。按用户的单人、所有电脑受控升级约定，**不支持旧版 SpinLab 对 V2 Library 降级写入**，不建设旧版互操作/防写兼容层，也不以旧版写入 V2 为验收；必须保证当前新版继续正确读写既有 V1 Library，并对 V2 版式异常、重复正式记录与混合状态 fail-closed。详细路线见 [`brief-10`](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/spinlab/execution/brief-10-storage-v2.md)。

- **科研组织不变**：UI 按 Batch → Sample 展示。Batch 仍是一次 PLD 生长的分组信息，`sample.json` 的 `batchId` 表示其归属；`records/` 下磁盘不再以 Batch 目录嵌套 Sample。保留 `batch.json` 不意味着引入新的独立 Batch 机器身份。
- **权威只有一处**：一个 Sample 只有一个可写的正式 `sample.json`；Batch 下有哪些 Sample 由归属查询得出，不把 `batch.json.sampleKeys` 当成第二套独立权威。Growth Parameters 在 V2 的 `records/batches/<batchID>/batch.json` 持有唯一科研权威；同一生长数值不在 Sample 中独立维护。**已采用 Growth 契约的 Batch**（带 `growthSchemaVersion`）其权威是 `batch.json.growths`（顺序为生长先后的唯一依据），旧 Batch 级 `numericTags`/`numericDisplay` 对这类 Batch 关闭写入；`growths` 只能经共享提交边界修改，Batch 的其它写入保留该段及未知字段。尚未采用的 Batch 暂维持旧权威，直到阶段 C 迁移。任务 10 须盘点并改造 Registry 解析/同步、Sample 新建/编辑、展示/索引与 `numericTags` 读写点，保留 V1 兼容；任务 11 才准对真实旧库逐项校验冲突和迁移，不借目录切换擅自改数据。Result Definition Catalog/各 Sample Result Value 则各有唯一权威，任务 10/11 保留其身份、数值和未填写状态，不在 SQLite 复制当前值。
- **资产不属于某个文件夹**：Source、Dataset、Plot 等通过稳定 Asset ID 定位；按 K5 由 SQLite 集中管理唯一 Source—Sample 归属、Dataset—Source 来源和 Plot—Dataset 依赖。Sample 下的数据和图由查询推导，不在 `sample.json`、`assets.json` 或另一份关系表复制权威。取消普通引用不删除素材；删除 Sample 必须保护其他有效依赖（见下）。
- **路径不是身份**：移动、改名或更正 Batch 归属不改变 Sample/Asset ID。小型 Result 等没有独立文件时不必为其创建空的 `storage/` 子目录；此树表达目标边界，不规定所有对象都必须有物理文件。
- **器件尺寸（已实现：Sample 记录、写入服务、Sample 详情里的表格录入；默认值继承的读取已由任务 11 P5b 的 3ω 分析侧实现；改动后依赖它的 Plot 标为过期，已写入的 α/β 不变）**：Sample 记录里保存一组器件默认尺寸（`Lxx`、`Lxy` 单位 μm，`d` 单位 nm）和一张器件表，每个器件一行：角度（°）与编号构成器件标识，至少有一个（角度未知时留空，不猜），`Lxx`、`Lxy`、`d` 可选，填了就覆盖默认值。没填的值在计算时读取默认值（继承，不复制），改默认值后所有未单独修改的器件跟着变；显示时区分「默认」和「单独改过」。尺寸是分析输入，不存成 Result Definition；Workbench 读取并修改的是同一份数据，不另存副本。缺值时如实提示去补，不猜。
- **测量上下文中的器件（已实现：文件名解析、器件键规范化、按器件取尺寸均由任务 11 P5b 完成）**：每个 Source 入库时在测量上下文里记下所测的器件（与温度、电流同级的条件，现由文件名或文件夹名读出角度），不新增实体。分析按 Source 的器件找到 Sample 器件表中的对应行；按器件区分的科研结果（如 3ω 的 α/β）复用 K8 的 Result Definition 限定文字（如 `@30° device`）。
- **测量上下文与 Source-only（已实现）**：同一文件含多个样品的通道时，**每个目标 Sample 各登记一个完整 Source，并记录该 Source 的有效通道**，不跨样品共享所有权或去重（K5 不变）。用户在 Inbox 确认的工作流、通道及物理角色、条件及其来源（规则/人工/回退）、测量时间，由随 Source 同一提交点落盘的唯一权威记录；它属于“这次入库确认了什么”，不写进 Dataset 本体，也不凭通道号猜含义（K12）。没有适配器或标准化失败的合法原始文件可以在明确状态下 **Source-only**：保存 Source、归属、上下文和完整性，不冒充 Dataset。详见 [`design-11`](https://github.com/Jiaze-Li/SpinLab/blob/b9a6d8f40a267768e9e1a87fcdfc7efb201ccc66/docs/architecture/spinlab/execution/design-11-v2-migration-readiness.md) §4。
- **安全转换**：V1/V2 使用明确、可验证的布局版本和统一路径解析；不能靠“发现某文件夹存在”猜测写入位置，不能对同一 Sample 在两处并行写入。缺失、损坏、冲突或迁移中断一律 fail-closed，不把未知当空库。**当前新版读写 V1 旧库**的兼容必须保持；生产旧库的备份、迁移、验证、切换与恢复须另行设计并授权（任务 11）。迁移前提：全部 Sample 都有合法且唯一的 `sampleUID`；仅历史样品需要校验旧 Key 映射（`legacySampleKey`，手工/手机创建的样品本来没有旧 key，可为空）。迁移后历史样品的目录名由旧 key 变为 `smp_` 编号，对照与补发 `smp_` 编号时的备份须保留到迁移验收完成。

### 彻底删除（V2 规则；V1 现行行为不变）

- **V1 现状**：废纸篓里的样品被彻底删除时，删除其 Batch 抽屉下的样品目录及根目录 `samples/<key>/` 产物目录；不碰 `_spinlab/multi-sample/charts/`。现行行为保持不变、不回退；跨样品引用的安全尚未完整验证（V1 没有共享资产关系，目前只确认本地库内单样品图未被多样品 manifest 同时列出）。
- **V2 只规定安全不变量，不冻结实现顺序：**
  1. 以本次待删除的完整 Sample 集合计算共同引用闭包：从其 Source 及 Dataset 向下找到相关产物并考虑保留对象所依赖的上游。只删除确认在本次范围内、没有其他有效引用的已登记资产；包括其他 Dataset、分析产物、Plot、Snapshot 的引用保护，不能仅按直接 Sample 关联数判定。
  2. 被范围外 Sample 或其他有效对象引用的资产一律保留（K5–K7）；不按目录整体删除，不删未登记文件，不顺手清理无关孤儿。若某 Sample 已永久删除而其 Source/Dataset 因保留产物仍需存在，保留唯一原属 Sample UID 并明确区分历史归属与活跃样品；历史归属不作为额外活跃引用，也不冒充可选 Sample。借用已有操作记录/关系状态实现，不增建第二套样品实体或归属表。
  3. 确认弹窗如实显示“将删除 N 个文件，另有 M 个仍被使用，会保留”。
  4. 任何中断后不得留下无法解释的状态，不当作空库继续（K13）。
- **必须具备并验证（已实现）**：完整的引用保护、删除提交和中断恢复机制（含崩溃注入测试）。此处不预设具体的先后步骤与标记方式。
- **多样品图（现状与处理）**：V1 的 `_spinlab/multi-sample/charts/` 每张图的 manifest 记录原始数据的绝对路径，删除其中一个样品后图保留、路径失效。V2 按 K5 通过 Plot—Dataset 依赖推导涉及的 Sample，不持久化直接 Sample—Plot 归属。删除其中一部分样品时，保留跨样品 Plot 和仍需要的输入资产；Live 标记输入/归属变化需要更新，Snapshot 固定内容保持不变。全部相关 Sample 均在删除范围内时，只有不存在其他有效保留引用的产物才可清理。任务 5C 只以依赖夹具和删除合同验证此边界；任务 6 才实现真实 Plot 发布与查询。V1 不改变。

## 使用上的前提

- 同一个 Library 同一时间只有一个 SpinLab 进程可写；第二个实例只读打开。
- 用户不绕过 SpinLab 手动改 Library 里的文件。
- 所有使用同一 Library 的电脑只运行当前兼容版本；Library 升级到 V2 后不使用旧版 App 修改它，不要求旧版降级写入兼容。不同于此，新版对 V1 旧库的兼容必须保留。
- 所有开发和测试都在单独的测试 Library 里进行，不碰真实数据。

## 现在不做

- 删除批次：保持禁用（不做批次级一键清空）。删除样品已实现：先进废纸篓，可恢复，在废纸篓里可永久删除。
- 旧数据迁移（旧样品文件夹、测量与出图记录不移动；未来须经任务 11 单独设计与授权）。旧样品补发 `smp_` 编号是唯一例外（已实现）：应用内先预演、确认后备份再原位补写，不改文件夹。
- 手机同步（另一个已实现的例外：手机样品拾取，UID 由提交 id 确定性生成、重复拉取不重复建样品；其余手机同步仍等后续）、批次改编号、独立的 Measurement 类型：等第一个真正需要它的功能出现时再定。器件按上文「器件」定义处理，不建独立类型。
