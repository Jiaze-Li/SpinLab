# SpinLab — 样品、生长记录与统一入库合同 v0.1

**状态：Design 候审稿（产品方向已确认；技术设计待独立审查）**  
**日期：2026-11-30**  
**代码核查基线：** `Jiaze-Li/SpinLab` `main` / `4e1b789dab4557905b0d0b0a7267e8475b6370dc`  
**范围：** Batch、Sample、Growth、New Sample、Edit、Add Layer、Rules Book、相关数据消费和一次性历史迁移。  
**权限：** 本文不授权生产代码实施、真实库写入、正式迁移、重复样品合并或发布。文中 [C] 为用户已确认的产品决定，[D] 为建议的技术设计，[O] 为未决事项。

## 1. 为什么做这项建设

据本地 Agent 的 `spinlab_library_audit_report.md`（2026-11-30，§A–I），真实 V1 Library 有 260 个 Batch、363 个 Sample；磁盘记录、索引和 Web 导出的核心字段一致，但历史 Registry 与 Native 样品使用不同数据表达，当前表单 Schema 又有字段名称漂移。296 个 Sample 的历史 `厚度` 实为脉冲数；11 个 Sample 涉及可能丢失电阻单位量级的字段；报告按现有 Compare 逻辑判断 17/17 个 Native Sample 被排除。另发现疑似重复建档，报告正文的 6/7 Batch 口径需复核，不能据此直接合并。报告称 4529 个文件审计前后哈希、大小及 mtime 不变，本设计未独立读取真实库或复验该结论。

根本问题不是 JSON 格式错误，而是输入、科研语义、存储、显示没有稳定分离。目标不是建立更复杂的兼容层，而是建立一套可长期使用的数据契约并完成一次性迁移。

本设计是 [03_DATA_MODEL 的统一数据治理原则](../../../../specs/03_DATA_MODEL.md#统一数据治理原则2026-11-30-用户确认) 在 Growth 业务上的具体落地；Measurement 已通过 Source → Dataset 的独立入库与标准化合同落实同一思想，Result 的后续增量接入遵循 [brief-4 补充原则](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/spinlab/execution/brief-4-parameters.md#后续标准-result-接入原则2026-11-30)。不把三类业务合并为一个巨型写入模块，也不扩大本 PR 到 Result 重构。正式迁移仍只进行一次，保留已有 Result Definitions 与当前值。

## 2. 产品决定与不变量

| 编号 | 决定 | 状态 |
|---|---|---|
| C1 | Tag Dictionary 是独立于表单、UI、Excel 和文件格式的唯一科研字段字典。Tag ID、语义、类型、标准单位、归属由代码或受版本控制的 Schema 保护。 | [C] |
| C2 | Rules Book 中的 Growth Type 组合已有 Tag，管理表单字段、顺序、业务必填项、输入别名和经确认的默认规则；App 不允许随意增删或改写底层 Tag 定义。 | [C] |
| C3 | Desktop 与 HTML 是同一 SpinLab 产品的不同窗口，共用表单定义、提交语义和入库契约。UI 渲染可分别采用 SwiftUI 与 HTML。 | [C] |
| C4 | New Sample 记录首次生长；Add Layer 独立追加新的生长记录；Edit 更正已有记录。三者复用通用表单与写入逻辑。 | [C] |
| C5 | 一次生长可作用于一个或多个 Sample，选择参与样品后只记录一次参数；后续各 Sample 可以有不同的生长历史。 | [C] |
| C6 | 每次生长独立保留实际发生时间和顺序；不把所有历史测量默认解释为最终薄膜结构。 | [C] |
| C7 | 所有 Batch/Sample/Growth 正式写入经过统一标准化、校验和提交边界。无歧义转换自动完成；不确定信息原样保留、待确认；不猜测。 | [C] |
| C8 | 系统字段及界面英文；用户自由文本及历史原文可保留任意语言。 | [C] |
| C9 | 存量数据一次性安全迁移，避免长期维护旧格式；与 Storage V2 的正式切换协调。Inbox 与 Workbench 的科学计算和资产存储不做无关重构。 | [C] |
| C10 | Web 分组展开收起是独立 UI 缺陷，记录后置；Search/Compare/Export 因数据契约变化而需要的正确性适配仍属于本设计验收。 | [C] |
| C11 | 手机 HTML 支持 Add Layer 与 Edit（实验当下记录第二层，不必回电脑）；有意修订旧 Task 8“不编辑已有样品”的范围。 | [C] 2026-11-30 |
| C12 | Edit 可直接重新勾选 Growth 的参与样品，经确认后修正关联；不需要先作废/重建 Growth，也不建立修订历史。 | [C] 2026-11-30 |
| C13 | V1 过渡期不大面积禁用旧功能，也不为短暂过渡重构 V1；历史数据在正式迁移时统一清洗。 | [C] 2026-11-30 |
| C14 | 表头 → 字段的映射只保留一个权威来源，不接受两份规则长期并存；设计见 §5.1。 | [C] 2026-11-30 |
| C15 | Registry/Excel 不再直接创建 Sample 或写 Growth，只用于预填统一表单或对照，由用户确认后经统一提交边界入库（V2；V1 不变）；设计见 §6.1。 | [C] 2026-11-30 |

## 3. 科研对象与唯一权威

### 3.1 对原有模型的最小修订

旧 `specs/03_DATA_MODEL.md` §“Batch 与 Sample 是什么”把 Batch 定义为一次 PLD 生长，`design-10-storage-v2.md` §2.2 规定 Growth 参数以 Batch 上的单组字段为权威。这无法表示在同一 Batch 中选择部分样品追加不同工艺层。以下为本设计对该旧约束的**明确替换**，不是与旧模型并存的第二套定义：

| 对象 | 科研含义及权威 |
|---|---|
| Batch | 同批样品的组织单位，通常由初次共同生长建立；保留现有 Batch ID 与 Sample 归属。一次后续生长不会自动创建新 Batch。 |
| Sample | 有永久 Sample UID 的已登记样品；保留衬底、备注、自身 Result 等。新增 Layer 不改变 UID、旧引用或测量归属。 |
| Growth | 一次实际发生的生长操作，拥有唯一稳定 ID、生长类型、时间、顺序、标准参数及参与的 Sample UID 集合。参数仅保存一次。 |
| Growth Type | Rules Book 中可配置的生长类型，例如 PLD、Sputtering；引用已有 Tag，不定义其科研含义。 |
| Layer | 对某个 Sample 的一次 Growth 的界面表达。由该 Sample 实际参与的生长操作按顺序推导，不另存一份 Layer 参数。 |

[D] 建议把 Growth 集合保存在该 Batch 的既有权威 `records/batches/<batchID>/batch.json` 中。沿用 `records/samples/<sampleUID>/sample.json` 和 `Sample.batchId`。Batch 成员仍由 Sample 归属查询得出；Growth 的参与 UID 是独立的真实科研关系，**不是 Batch 成员表的重复副本**。不新增 Growth SQLite 表、独立 Layer 表、Batch UID 或跨 Batch 生长能力。物理 JSON 具体形状可由实施设计调整，但不可改变单一权威与关系不变量。

示意（非已冻结序列化 Schema）：

```json
{
  "id": "PN140",
  "growths": [
    {
      "id": "grw_example_1",
      "growthTypeId": "pld",
      "occurredOn": "2026-11-30",
      "sampleUIDs": ["smp_A", "smp_B", "smp_C"],
      "parameters": {"material": "SRO", "frontEnergy": 60, "growthPulseCount": 2000}
    },
    {
      "id": "grw_example_2",
      "growthTypeId": "sputtering",
      "occurredOn": "2026-11-30",
      "sampleUIDs": ["smp_A", "smp_B"],
      "parameters": {"material": "Co", "sputterPower": 40, "filmThickness": 7}
    }
  ]
}
```

样品 A/B 的结构为 STO → SRO → Co，样品 C 为 STO → SRO。`smp_A` 等仅为示意，不是实际 UID。

### 3.2 关系和时间的约束

- 每个 Growth 必须关联至少一个真实存在、属于该 Batch 且可操作的 Sample；以明确 UID 选择，不用名称、衬底或目录推断对象。
- Growth 记录自身的稳定 ID；`batch.json.growths` 数组顺序是同一 Batch 内生长先后的**唯一顺序权威**（追加只在末尾；历史插层不属于普通操作）。`occurredOn` 仅表示发生日期/时间证据与显示，不用来重排数组；Edit 改日期不改顺序。每个 Sample 的 Layer 序号由其实际参与的操作过滤后派生。不会因为另一个 Sample 新增长层而改变其薄膜结构。
- 实验发生日期/时间与系统记录时间分开。时间精度不足时保留日期级（`YYYY-MM-DD`）或未知（null），不编造时分秒；同日先后由数组顺序表达。追加不隐式重排历史。
- Edit 修改共享参数前显示受影响 Sample；普通更正不新建 Growth、不改变身份。追加与更正使用不同操作语义。[C12] 参与样品可在 Edit 中直接重新勾选；保存前显示新增/移除的 Sample 及其影响并要求确认，不是普通字段编辑的隐含副作用。移除后该 Sample 的层序由其实际参与的操作重新派生；不得使已有 Measurement/Result 归属改变（本轮仍不自动判断测量对应哪层结构）。改变参与样品的 Edit 结果须至少保留一个存活参与样品；只改参数的 Edit 无此要求（全部参与者已删除的 Growth 仍可更正参数）。历史插层、删除/合并 Growth 仍不属普通编辑，需单独定义并审查。
- 保留现有 Sample 身份、Trash 与 Source/Result/Plot 关联契约。Add Layer 不重分配测量。现有删除/恢复路径必须保护 Growth 关联；未适配的危险操作 fail-closed，不扩大既有删除权限。
- **删除与恢复（[D]，实施设计须落实）**：Trash 中的 Sample 仍保留在 `sampleUIDs`，显示但不可作为 Add Layer/Edit 的目标；恢复后不自动加入其间新增的 Growth，缺失的层由用户明确补记。永久删除 Sample 时，其 UID 在 `sampleUIDs` 中保留为墓碑引用（Detail/Web 显示为“已删除样品”占位，不尝试解析），或在无法保证时 fail-closed 拒绝。所有参与者均已删除的 Growth 仍可显示并保留，创建期“至少一个”约束不追溯。Add Layer 选错样品由 Edit 重新勾选更正（C12）。
- 已有 Batch 中补建 Sample 不默认加入所有历史 Growth；需明确它实际参与的生长。不能仅凭 Batch+Substrate 合并两个已有 UID。
- 本轮只保存生长时间及顺序，提供未来测量时态判定所需事实；不重写 Measurement 模型，也不在时间不确定时自动判断测量对应哪层结构。

## 4. Tag Dictionary：稳定的科研定义

[D] 由受版本控制、随 App 发布的一个权威字典提供每项 Tag 的稳定英文 ID、英文 Label、含义、值类型、标准单位、适用对象、必要约束；允许配置展示但不得改变存储语义。可以是一个 Schema 文件或代码定义，不要求额外数据库。ID 不由 Label 计算。`numericDisplay`、排序、格式化文本均为派生信息，不能再次成为独立科研权威。

### 4.1 首批 PLD 字段

下表的科研含义与确认的历史映射已确定；英文 ID/Label 的具体拼写、范围校验细节是 [D]，在设计审查通过时冻结。生长参数归属 Growth，而非独立 Sample 复制值。

| Tag ID | English Label | Type | Canonical Unit |
|---|---|---|---|
| `growthDate` | Growth Date | Date（发生时间容器的一部分） | — |
| `lab` | Lab | Enum / controlled string | — |
| `material` | Material | Enum / controlled string | — |
| `growthTemperature` | Growth Temperature | Double | °C |
| `oxygenPressure` | Oxygen Pressure | Double | mTorr |
| `sampleHeight` | Sample Height | Double | mm |
| `frontEnergy` | Front Energy | Double | mJ |
| `laserOutputEnergy` | Laser Output Energy | Double | mJ |
| `laserVoltage` | Laser Voltage | Double | kV |
| `attenuator` | Attenuator | Boolean | — |
| `prePulseCount` | Pre-ablation Pulses | Integer | pulses |
| `prePulseFrequency` | Pre-ablation Frequency | Double | Hz |
| `growthPulseCount` | Growth Pulses | Integer | pulses |
| `growthPulseFrequency` | Growth Pulse Frequency | Double | Hz |
| `rheedGrid`, `rheedFocus`, `rheedX1`, `rheedY1`, `rheedX2`, `rheedY2` | RHEED Grid / Focus / X1 / Y1 / X2 / Y2 | Double | 依设备约定；未确认不编造单位 |

`growthDate` 与操作发生时间必须使用同一权威，不能各存一份日期。材料、Lab 等选项仍可由 Rules Book 增补，不把每个材料名称硬编码成独立 Tag；删除选项不应让历史有效值消失。

### 4.2 Sputtering / 其他工艺

[D] 首批支持 `material`、`lab`、`growthTemperature` 等真正共义字段，新增 `sputterPower`（W）、`workingPressure`（mTorr）、`depositionTime`（s）、`filmThickness`（nm）。Working Pressure 不等于 Oxygen Pressure；Film Thickness 不等于 Growth Pulses。MBE 以后可组合已有字段；例如 Beam Equivalent Pressure 这类独立概念需要受控新增定义。

旧 Sputtering 的 buffer/capping layer、多层配方、前退火、被借用的 R-H/M-H/EDS/AFM 列，应按来源语境解释。只有材料、参数、层次及参与样品都有明确证据时才转成 Growth；否则保留完整原文及待确认原因，不默认认定旧文本描述了某一次独立生长。非沉积工艺暂时自由记录，不提前建设通用工艺编排系统。

### 4.3 类型及未知状态

- 数值必须有限，整数不得截断小数，单位转换必须有物理量语境。不能以提取首个数字替代完整解析。
- 布尔值明确区分 true/false/unknown；未知可以是缺失或明确未知状态，必须具有固定语义，不冒充 false/0。非法值与未知不同。
- 只有用户明确确认的实验惯例可以补默认值；保留原始记录、解析/默认来源及规则版本。显式值优先；错误或冲突值不能用默认值掩盖。
- 自由文本、原始历史值可保留；未知字段不得成为任意新结构化 Tag。科研对象身份、必要关系和受影响不变量不合法时不得入库；可选字段不明时允许其它合法数据入库并标注待确认。

## 5. Rules Book 与统一动态表单

[D] 在现有 Rules Book 中增加或整合一个英文 `Growth Type` 管理区域。配置仅引用字典中的 Tag ID：

- PLD / Sputtering 等稳定类型身份及显示名称、可用 Tag、显示分组、顺序、业务必填与合法默认值。
- Registry 列名、来源/Sheet/工艺语境、输入文本别名映射；映射目标必须是有效 Tag，禁止多义无提示覆盖、任意创建 Tag 或改变标准单位。
- 复用已有 Lab、Material、Substrate 选项；从 Registry Import 中移出属于生长类型的职责时进行一次配置迁移，不复制两份选项。
- 增删 Profile 字段不改历史数据；已有记录的合法性不因最新表单新增必填项而被追溯否定。保存前验证配置，未知 ID、类型不符的默认值、破坏必要关系的配置拒绝生效。

Form Definition = Tag Dictionary + Growth Type 配置 + 当前操作上下文。`New Sample`、`Edit`、`Add Layer` 共用它；字段控件按 Date/Boolean/Enum/Integer/Double/String 生成，而非按 PLD 字段逐项 switch。

| 操作 | 界面与语义 |
|---|---|
| New Sample | 批次、衬底（可多块）、Growth Type 与首次生长参数；一次提交按明确意图创建 Sample 并登记首次 Growth。 |
| Add Layer | 在已有 Batch/Growth 区域独立按钮，选择一个或多个 Sample，选择 Growth Type，显示动态字段；追加一次 Growth。 |
| Edit | 在对应 Growth 记录上操作，显示实际已记录字段及参与样品；修改共享参数提示影响范围，不把 Add Layer 混为更正。 |
| View | 以实际存储的字段和 Growth 关系展示，即使当前 Growth Type 配置已移除该字段，也不得隐藏历史事实。 |

Desktop 与 HTML 共用发布的表单定义和字段提交契约，分别渲染。手机提交进入现有待收机制，桌面仍为 Library 正式写入者。建议请求包含稳定操作 ID、操作类型、目标 UID/Growth ID、表单/规则版本及原始输入；桌面重新标准化校验，并核对目标仍存在、属于该 Batch 且可操作，并做简单的过期检查（见下）；这不是多写者协调。新建 Growth 的 ID 由操作 ID 确定性派生（与现有由提交 ID 派生 Sample UID 的幂等方式一致），重放无需查找即可识别。重发不能重复建样或增长层，未知配置/冲突保留待处理，不把手机“已提交”当作正式入库成功。**手机 Add Layer/Edit 为 [C11]**，扩展现有队列并同时核对云端 pending 数据结构；不另建第二个科研数据库。**过期检查（[D]）**：Edit 请求携带其所基于的目标 Growth 的内容指纹（对规范化参数、已存储的 `sampleUIDs` 原样集合与顺序位置求哈希，不保存历史；Trash/恢复不修改 `sampleUIDs`，故不改变指纹，永久删除写入墓碑会改变指纹，此时显示为过期属可接受）；桌面提交时重算，不一致即说明桌面已较新，该请求保留为待处理并显示“基于旧版本”，不覆盖；用户可查看差异后基于当前值重新确认或丢弃。Add Layer 是追加，无需指纹，只检查目标 Sample 有效。桌面 Edit 同样经共享提交重新读取该 Growth，过期的编辑窗口以同一状态被拒绝。检查是同进程内的一次比较，不引入修订号链、合并算法或多写者协调。手机 New Sample 的幂等与待收保持原合同。旧 pending 提交在切换前有明确消费/转换/保留策略，不静默丢弃。

### 5.1 规则只保留一个权威来源（C14；设计 v0.2 [D]）

用户方向：最终只保留**一个**说了算的规则来源，不接受“两份规则长期并存、靠保持一致来避免出错”。目标是收敛成唯一权威，不是把两份对齐。

**代码核实的现状：**

- 表头 → 字段的映射现在存在于 `library_import_rules.json` 的 `registry.numericKeyAliases`，内置默认在 `Sources/SpinLabApp/config/library_import_rules.json`（键为 `生长温度`、`氧压`、`能量` 等中文名，另含 `电阻`、`磁场` 等非生长量），用户副本在 Rules Book 目录，可在 Rules 面板编辑，由 `LibraryRegistryParser` 读取。
- 启动时 `RulesBootstrapper+LibraryRegistrySeed.seedLibraryImportRulesIfNeeded` 在用户文件缺失或有空字段时备份并用内置值补齐缺失字段（`fillMissing`）；`fillMissing`（`LegacyRegistryImportRulesDefaults`）按**整个字段**判断：字段为空才整体取内置值。因此只要用户文件的 `numericKeyAliases` 非空，内置后来新增的键就永远不会进入用户文件；同时内置默认被复制成用户文件的一部分，“默认”与“用户修改”无法区分。这是两份规则漂移的机制。
- 别名有两处读取：`LibraryRegistryParser` 实例持有的副本（:26）与静态 `Self.ruleProvider`（:290）。`RegistryGrowthEnergyMapper`、`RegistryGrowthPulseMapper` 不接收规则，有各自独立的语义解析。
- 同一规则文件里还有其他映射：`metadataLookupAliases`（`ExtensionPoints` 读取）与 `sampleHeaderAliases`/`batchHeaderAliases`/`substrateHeaderAliases`（结构性表头，非 Tag）；`labOptions`/`growthMaterialOptions` 除桌面外，`scripts/web_library_export/builders.py` 与 `scripts/tests/test_new_sample_form.py` 也直接读用户文件。Web 导出 `builders.py` 还以中文键消费 `numericTags`。
- 本地真实库观察（未复验，仅提示，不作验收依据）：用户 Rules Book 把“预打”“生长次数”类表头归为 `厚度`，与 §1 的“296 个 `厚度` 实为脉冲数”同根。

**设计：**

1. **三层，职责不重叠。** (a) Tag Dictionary（代码，受版本控制）持有 Tag 身份、类型、标准单位，以及**内置默认表头别名**，随 App 发布更新；(b) Rules Book 的 Growth Type 配置只保存用户的**增量**（额外别名、字段显示/顺序/必填/默认），不保存内置默认的副本；(c) 生效别名表在读取时计算 = 内置默认 ⊕ 用户增量，任何地方都不把它落盘成第三份。
2. **取代而非并存。** `numericKeyAliases` 不再作为独立权威：Tag 相关的映射改为以 Tag ID 为目标；`RulesBootstrapper` 不再向用户文件写入任何 Tag/别名默认值（只保留用户拥有的选项，如 Lab、Material，首次创建时的种子）；Registry 解析、旧 Energy/Pulse mapper 都读同一个生效别名表，mapper 的语义解析作为 Tag 的归一化规则复用，不另建 regex。
3. **范围界定：** Tag 别名权威只覆盖“表头 → Tag”。结构性表头别名和 `metadataLookupAliases` 不是 Tag，仍由 Rules Book 单一持有；新合同下 `RulesBootstrapper` 对这些字段也只在 Rules Book 首次创建时给一次种子，之后不再按“空字段”反复补写（避免用户删空后被悄悄回填）；Lab/Material 选项仍是用户拥有的选项，但 Web 导出等所有读取者须通过同一读取入口，不各自直读文件。Web/Python 消费端的数值键须随之改用 Tag ID（见 §8、AC8/AC11），否则旧中文键在消费端继续成为第二权威。
4. **冲突在保存与加载时拒绝**：同一表头映射到两个不同 Tag、别名指向未知 Tag、改变标准单位，均不生效并明确提示（沿用现有 Rules 面板的保存校验位置）。
5. **非生长键**（如 `电阻`、`磁场`）不进入 Growth 别名表；它们属于 Result/测量语境，迁移时原样保留为历史规则证据，不丢失、不冒充 Growth Tag。
6. **一次性迁移用户 Rules Book**：先备份；用户的每条旧别名逐条分为“与内置默认相同（丢弃）/ 用户增量（保留）/ 与 Tag 语义矛盾（已确认：PLD 语境下历史 `厚度` 就是生长脉冲数 `growthPulseCount`；但把“预打”类表头也归到 `厚度` 会把预打次数 `prePulseCount` 混进生长脉冲，这类矛盾项进入待确认，不自动沿用）/ 非生长键”，输出对账清单，经确认后写入；不静默改写用户配置。
7. **V1 不变（C13），且按谁来区分。** Rules Book 是应用级、Library 是按根目录的，而 `RulesBootstrapper` 在应用启动、尚未打开任何 Library 时运行。因此规则文件自带独立的版本号（当前文件 `version: 1`；新机制用新版本；仍为 `version: 1` 的用户文件在 WP9 迁移后升级到新版本），启动器只按**规则文件版本**决定行为，不去读 Library。规则文件的一次性迁移（点 6）只在 WP9 正式切换时执行；隔离 V2 试验期间使用规则文件副本/临时 Rules Book，不改动用户当前使用的 V1 规则文件，避免两种模式共用一份文件。切换前 V1 与现行种子行为不变。
8. 现有固定当前行为的测试（`V541*`、`V515*`、`NewSampleFieldsTests`、`BatchGrowthAuthorityTests` 等）须在实施中随合同改写，实施 brief 逐项列出。

## 6. 统一入库边界

```
Desktop / HTML / Excel / Sync / Edit / Migration
                 ↓  各来源适配器：保留原文、来源、意图
             Canonical normalization
                 ↓  标准 Tag、类型、单位、默认来源
              Domain validation
                 ↓  身份、归属、冲突、操作/修订校验
            Shared formal commit
                 ↓  复用现有单写者、写租约和安全事务
              Library authoritative records
                 ↓  派生查询 / Detail / Search / Compare / Web
```

[C] 统一的是正式 Batch/Sample/Growth 数据的契约和不可绕过的提交边界，不把 Inbox 文件解析和 Workbench 科研算法塞进同一个巨型函数。

[D] 普通业务写入仅能提交已校验的领域变更；底层 Store 对直接调用也必须执行必要校验或仅接受受控提交上下文。不能仅靠 UI 验证或 `JSONEncoder`。保留 existing write lease / single writer 的安全能力；不新建全局事务框架。写入前基于当前权威记录核验，冲突拒绝；身份、关联、Growth 与必要提交回执必须同提交或可确定恢复。失败不得留下半个样品或半条生长记录。

需要封闭/盘点的现有生产路径（目录在 `Sources/SpinLabApp/` 下，实施前以当前代码重新枚举）：`Library/Logic/NewSampleFields`、`Library/Logic/NativeSampleCreationService`、`Library/Phone/PhoneSamplePickup`（手机待收，UID 由提交 ID 派生）、`RegistrySampleCreator`、`Library/Logic/LibraryRegistryParser`、`Library/Registry/RegistryGrowthMutationService` 与 `Library/State/LibraryFeatureStore+RegistryGrowthImport`（Registry xlsx 写回）、`Library/Logic/LibraryXLSXSyncService`、`LibrarySyncService`、`Library/State/LibraryMutationService`（数值刷新、`createDrawersFromPreview`/`createDrawersForSelection`）、`EditBatchGrowthSheetView`、`LibrarySampleEditService`、`Library/Storage/LibraryStore+Drawers`（含 `reconcileBatchSampleKeys`）、历史迁移/UID 回填，以及其它直接重写 Batch/Sample JSON 的路径（Result、Notes、Trash 等）。Result/Notes/Trash 的既有职责不改，但修改其字段不得覆盖、删除或重新解释 Growth/身份等无关事实；保存 Result 仍由既有权威服务负责。

**整对象覆盖风险**：现有 `LibraryStore+Drawers.updateBatch` 把调用方内存中的 `LibraryBatch` 整体写盘，`EditBatchGrowthSheetView`、`LibraryMutationService`、`LibrarySyncService` 都可能持有过期副本，显式 CodingKeys 往返还会丢弃未知字段。因此 `growths` 只能经共享提交边界写入（提交时重新读取磁盘权威）；`updateBatch` 须保留磁盘上的 `growths` 或不再作为通用写入口。这只是同进程内过期副本保护，不是多写者冲突处理。

不允许 `draft.registrySample` / `registryBatch` 原样覆盖标准字段，不允许 Registry 更新绕过校验直接注入原始表头；原始 Excel 仅是输入/历史证据。旧 `RegistryGrowthEnergyMapper`、`RegistryGrowthPulseMapper` 已有经过历史验证的语义解析，优先复用其能力并收敛至共同规则，不另造三套 regex。需要修正的缺陷包括频率拆分、衰减镜明确状态、单位量级、含糊字符串和重复别名冲突。

### 6.1 Registry 登记与 Desktop / HTML 新建并存的冲突（C15；设计 v0.2 [D]）

现已有 Desktop New Sample 与 HTML New Sample 两个登记入口（C3/C4）；Excel Registry 同步还能“登记”样品，两条路会重复。

本地观察到的实例（只读探测，未写入真实库，未复验）：PN122 先在 SpinLab 中用 New Sample 建好（2 个 Sample，`origin=native`，`smp_` 身份，无 `legacySampleKey`），Excel 实验记录中也写有 PN122（STO 001 与 STO 110）。Registry 同步无法把两者认成同一对象，于是提出 2 个“新增”Sample 并要把该 Batch 的 `sampleKeys` 改为四个；确认应用会产生重复样品。

**推荐设计（V2；V1 不变，C13 无需修订）：**

1. **正式创建 Sample/Growth 只有一个入口**：统一的 New Sample / Add Layer / Edit（Desktop 与 HTML），共用 §6 的提交边界。Registry/Excel 不再直接创建 Sample 或写 Growth 参数，原始 Excel 仅作输入与历史证据（与 §6 一致）。
2. **Registry 变为“预填与核对”，不是第二个登记入口**：读取 Excel 行后，只生成对统一表单的预填（同一标准化与校验）或只读对照；用户在表单中确认后才经同一提交边界入库。这保留了 Excel 中后补新行的使用场景，又不保留第二条写入路径。
3. **预填时先识别已存在对象**：同一 Batch 内按衬底等明确信息找到疑似已有 Sample 时，只作为**提示**（“可能已存在：Edit / Add Layer”），默认不新建；这不是 §3.2 所禁止的“凭 Batch+Substrate 合并 UID”，因为不自动合并、不改变既有 UID，且任何匹配都不能跳过用户明确的“新建 / 编辑”选择（不引入重复样品合并，保持 Task 11 范围）。
4. **已有 Registry 来源 Sample 的刷新与删除**：现有 `RegistrySampleCreator`、`createDrawersFromPreview/ForSelection`、`LibrarySyncService.applyAll` 也会更新甚至删除 Registry 来源 Sample 的非生长元数据。V2 中这类写入同样只能经 §6 提交边界，且不得触及 Growth；非生长元数据是否仍由 Excel 刷新、`legacySampleKey` 身份如何保持，是实施前须明确的 [O]（默认：保留既有身份与元数据，不删除、不借刷新改写 Growth）。
5. **Sample 层不再保留生长数值**：生长数值只存在于 Growth；Registry 对比不再逐字段比较 Sample 层数值，从根上消除“老样品全部判为已改动”这一类（该 V1 对比缺陷已另开小 PR 单独修正，不属本设计 PR）。迁移时旧 `sample.numericTags` 等 Sample 层数值先与 Growth 对账再清除，不静默丢弃；Compare/Search/Web 的消费路径同步改读 Growth（§8）。
6. **产品影响（Jack 已确认）**：V2 中“在 Excel 里加一行就自动出现样品”变为“Excel 行预填表单、确认后入库”。不采用“完全下线 Registry”（会丢掉 Excel 补录行的预填便利），也不采用自动识别合并（原方案 B，属重复样品合并，未批准）。
7. **V1 过渡**：切换前 Registry 同步按现状保留（C13）；重复风险靠既有冲突提示与用户操作，不在 V1 增加新入口限制。

任一方案都要确保：不静默产生重复 Sample，不自动合并，用户原始 Excel 与已有 Registry 来源样品不受损。

## 7. 一次性历史映射与数据保护

### 7.1 已确认的 PLD 科研规则

| 输入（在已确认 PLD/Registry 语境内） | 转换结果 |
|---|---|
| 靶机距 / 衬底高度 / 样品高度 | `sampleHeight`，mm |
| 能量 / 镜前能量（历史裸主能量） | `frontEnergy`，mJ |
| 镜前60mJ，激光252mJ (22.1kV) | 分拆 `frontEnergy=60`、`laserOutputEnergy=252`、`laserVoltage=22.1` |
| 厚度 / 2000 ps（旧 PLD 脉冲计数列） | `growthPulseCount=2000`，不得解释为 nm 或 picosecond |
| 1000 (2Hz) / 2000 (5Hz) | 预打/生长次数及对应频率四个独立字段 |
| 未记频率 | 预打、生长频率各默认 2 Hz（仅明确适用的 PLD 规则，记录默认来源；显式频率优先） |
| 未提衰减镜 | 已确认 PLD 历史惯例：`attenuator=false`；明确提到则按原文判断，不把否定当肯定 |
| 100mT / 100 mt / 0.1 Torr（氧压） | `oxygenPressure=100` mTorr；磁场 mT 不适用此转换 |
| 面上30k欧（明确电阻语境） | 30000 Ω，并保留“面上”限定；不能只取数字 30。具体归属不由生长字段字典猜测。 |

上述 2 Hz 与“未提衰减镜=false”是用户确认的 PLD 历史惯例；是否同样作为新输入的表单默认，由 Rules Book Growth Type 的默认规则显式配置，不随迁移规则隐式生效。“面上30k欧”属 Result/电阻语境，不属 Growth 字段，仅作历史文本不得误吞的反例，不作 Growth 验收；氧压语境外的裸 `mT` 保留原文并标待确认。

同一个概念的多个来源若转换后相等可合并表达；若不等必须列出冲突及证据。缺年份日期、能源复合文本中的多余数值、PLD 以外的别名、原生旧 `frequency` 究竟适用于哪一阶段、混合 Sheet 的生长/操作者等尚需按证据判定。频率默认不能覆盖显式旧记录，不能把单一旧值无依据复制为两个独立的显式测量值。原始记录与已有人工修改不能被旧 Excel 静默覆盖。

### 7.2 迁移策略

与 Task 11 WP8/WP9 合并安排真实数据的**一次正式转换**：V1 → 已使用新 Growth 合同的 V2 副本。不要先在真实 V1 全量清洗、再重新迁移，也不要维持两个可写的正式库。沿用原计划的冻结写入、备份、哨兵、对账、切换和回退保护。

1. 基于最新真实库生成只读全量计划，枚举所有 Batch/Sample/UID、字段和来源；核实真实 Registry 与 Rules Book、索引、Web 快照、pending 提交。没有重新读取原始数据的权限时不得宣称已生成实际迁移计划。
2. 每个旧记录/字段及关联有明确去向：自动无损转换、用户确认转换、原文保留待确认、已验证的派生信息可重建。记录冲突和转换来源，保留不能再生的原始科研信息。
3. Growth 在 Sample UID 建立之后、Source 迁移之前创建。历史 Batch 的首次共同生长可在成员/参数一致且有证据时重建一条 Growth；证据不足时保留原文并标待确认，该 Batch 暂无结构化 Growth 属合法状态，不阻塞其余数据、不编造；同名参数在 Batch/Sample 的不同值、不同日期、Native/Registry 碰撞不得按固定优先级静默选边。PN122 的日期等须对账确认。
4. 疑似重复建档的 6/7 Batch、11 Sample 报告口径先复核。相同衬底不证明同一物理对象；当前 Task 11 原设计明确不包含重复样品合并。本稿不授权归并，默认保留所有 UID 与关联。确有物理同一性时单独提出合并计划、资产引用映射、人工批准及验证；未批准不得删除记录。
5. 先在合成夹具验证完整迁移，再经授权在真实库副本预演。正式迁移须覆盖原定 Task 11 的 Sample 身份、Source 原始字节/文件名/mtime、条件、Result、手工值、Trash、规则等不可替代事实；旧 Plot/Pack 等按已有已确认取舍处理，不借本任务改变。核对源文件哈希、对象数量（批准差异单列）、UID 和引用、参数单位和来源；索引与 Web 由权威重建。
6. 真实正式切换另行授权。源 V1 作为静态完整安全备份；切换后新库不得由旧版 App 或旧写入路径修改；出现失败依现有迁移回退合同执行，不能将旧备份直接覆盖已有新写入。新库采用明确且可验证的记录 Schema 版本；布局 V2 不自动意味着 Growth 合同已经升级。

[C13] 过渡期：V1 在切换前保持完整读写（design-11 §2.5 不变），不禁用 Registry Apply/数值刷新等旧入口，也不为过渡期重构 V1；已知污染由正式迁移时统一清洗，迁移预检须报告冲突。Growth 能力先在隔离 V2 验证，未通过全部放行条件前不得升级真实库。不引入长期双写格式。

## 8. 统一数据消费、英文 UI 与非目标

Library Detail、Search、Compare、Workbench 的生长参数搜索、Web Export 使用同一套规范 Tag、单位与 Growth → Sample 关系。详情显示实际各层生长记录，按层/时间组织，不将多层同名 Tag 合并成一个不明确的“当前值”。Web 应发布同一权威的可查询投影；不能靠每个页面自行维护旧中文字段别名来弥补数据契约。Search 应明确匹配到哪一 Growth；Compare 必须明确所比较的生长类型/层或用户选择的范围，不把多个不同工艺值默认为等价；缺失条件不能静默排除并误报覆盖范围。具体 Compare 多层交互设计另行确定；最小验收是单层 Native/Registry/手机样品可按同一字段比较，多层不发生错误比较。

统一英文 Label（例如 Growth Temperature、Front Energy），不要把 ID 或历史中文 Key 直接当 UI 名称。用户输入的自由备注、原文及待确认信息原样可见。无需引入全新的本地化系统。

非目标：重写 Inbox/Workbench 的科学算法、改变 Source 单归属与 Dataset/Plot/Result 合同、建设跨设备直接写入/同步系统、引入通用流程引擎、为每种材料新建独立模型、扩展删除/合并权限、修复所有 Web UI 问题。已记录 Web `app.js` 搜索时强制展开分组（`searching || state.openGroups.has(prefix)`）的问题，后置独立处理。

## 9. 与现有 V2 计划的衔接及交付

### 9.1 必须更新的现行权威文件

| 现有文件 | 需要的修订 |
|---|---|
| `specs/03_DATA_MODEL.md` | 修订 Batch 定义（含“Batch = 一次 PLD 生长”及两处 Growth 唯一权威条款）、生长归属、Growth 关系和 V2 权威位置；保留 UID、单写者、资产依赖等不受影响的不变量。避免新旧定义同时有效。 |
| `.../execution/brief-10-storage-v2.md`（“生长参数只在 Batch 上修改”）、`README.md`（“Batch 持有共用生长条件”）、`brief-11-v2-migration.md` | 同步改为 Batch 内 Growth 单权威，避免新旧定义同时有效。 |
| `.../execution/design-10-storage-v2.md` §2.2、10B | 从“Batch 单组生长字段 + NewSampleFormSchema 为物理定义”改为“独立 Tag Dictionary + Batch 内 Growth 单权威 + 参与 UID”。10B 已合并的实现不等于新合同已实现。 |
| `.../execution/brief-8-phone-new-sample.md` / `design-8-phone-new-sample.md` | 保留桌面正式写入、幂等、待收；明确本次设计有意扩展旧 Task 8 的“不编辑已有样品”边界，增加手机 Add Layer/Edit 请求能力（C11）及过期检查。 |
| `.../execution/design-11-v2-migration-readiness.md` §3–§7 / WP8、WP9 | 将 Growth 清洗、参与关系、默认来源、歧义对账、旧 pending、消费者适配列为正式迁移前置条件。保留真实迁移独立授权。 |
| [G0 identity contract v1.4](https://github.com/Jiaze-Li/SpinLab/blob/ca2c7dbe/docs/architecture/library/contracts/spinlab-g0-identity-association-v1.4.md)（已移出工作区） | 作为历史候审/身份保护参考，不直接改写冻结历史。明确继续保留 UID、明确创建意图、保守对账及旧引用保护；不借新增 Growth 重启整个身份重构。 |

注：表中 brief/design-8、brief/design-10 已移出工作区（PR #311），对应约束以 `specs/03_DATA_MODEL.md` 和本稿为准。

**过渡规则：** 在对应实施 PR 合并前，上述现有文档仍为现行权威，本稿只是候审设计；每个实施 PR 必须在同一 PR 改写其涉及的行（含 design-11 P4/P5 “未知 JSON 字段字节保留”与 Growth 写入的关系）。实际任务板及最新未合并 PR 在执行前重新核对，不依据本稿推断其状态。以当前权威文档和已确认任务计划为准，更新既有文档而非长期再维护一份并行总架构。

### 9.2 建议交付顺序

| 阶段 | 范围 / 验收边界 |
|---|---|
| Design | 独立审核本稿；冻结 Tag 定义与旧合同修订点，确认 V1 过渡措施。只改必要设计文档。 |
| A：基础 | Tag Dictionary、Growth 模型、统一归一化/校验与提交边界；利用隔离库证明 Native/Registry/直接 Store 等同义输入输出一致，并封住非规范写入。 |
| B：首个完整消费者 | Rules Book Growth Type、Desktop/HTML New Sample、Edit/Add Layer、英文 Detail、Search/Compare 与 Web 投影；按真实消费需求复用，不为 UI 额外建第二套语义。若改动过大可按完整可验收能力分开交付。 |
| C：迁移 | 在 Task 11 WP8 内增加 Growth 迁移预检、冲突报告、合成夹具和恢复证明；WP9 经授权副本预演、人工核实、正式切换。 |
| D：收口 | 确认只有一个当前权威、清理已不需要的旧字段/消费者兼容分支，完成原有 Task 11 放行后再恢复后置工作；单独登记 PN 展开收起 UI 缺陷。 |

现有 WP1–WP7 测量/Workbench 公共基础可按依赖继续，避免无关改动；不得在缺少新 Growth 合同、消费者适配、WP0/WP8 等原有迁移条件时切换真实 Library。考虑 PR Bot 的审查容量，交付按完整可验收功能划分，不将整个项目打进一个超大 PR；也不机械为每个小模块创建 PR。具体 PR 数、基线、并行范围由执行时任务板和独立审查决定。

### 9.3 阶段 A 实施入口（#251 已合并，2026-11-30）

**本决策来自 Jack：** 从已合并的 #251 直接进入实施；本 PR 先交付阶段 A（基础），不重新开启总体设计。基线 main `2397564b`，继承 #250、#252 和 C1–C15；具体实现由执行者按现有代码核查决定。仅在隔离合成 Library 中实施、验证，不迁移或修改真实 Library。

- **Tag Dictionary 与规则权威**：稳定 Tag ID、英文名称、科研含义、类型、规范单位、归属与经确认的 PLD 规则；建立单一有效别名读取与规范化/校验能力，复用已有 Energy/Pulse 语义解析。遵守 §5.1 的内置默认与用户增量职责、冲突拒绝及规则文件版本边界；不在本阶段升级真实用户 Rules Book。Sputtering 只落实已定义的必要字段，不猜测未确认实验室语义。
- **Growth 模型与存储**：在现有 Batch 权威内表达有序 Growth、稳定 ID、参与 Sample UID、类型、发生时间和规范参数；Sample UID 与 Source/Result/Plot 归属保持不变。一个生长操作只保存一次参数，追加与更正区分；重启后读回一致。明确 V2 新记录 schema 的识别及过渡保护；未适配的旧 V2 写入口不得绕过契约或覆盖新字段，不能把尚未接好的 UI/Registry 消费者宣称为已完成；V1 日常使用保持不变。
- **共同提交边界**：建立可由 New Sample、Add Layer、Edit、Registry 预填确认、手机待收、后续迁移共享的归一化、领域校验、幂等及可靠提交能力；先核查现有正式写入口和整对象覆盖风险，复用单写者与恢复机制。提交时读取当前权威，防止过期 Batch 副本或无关 Notes/Result/Trash 写入抹掉 Growth。Registry 在 V2 不得独立登记/刷新 Growth；未接入的消费者须明确拒绝相应新模型写入，待阶段 B 接通。
- **补充验收约束（上一轮验收意见）**：Edit 的过期校验覆盖所有可编辑字段（含实际发生日期、Growth Type、规范参数与参与样品），同一次请求重复提交不重复生效。Add Layer 延迟到达时若目标已有后续 Growth，不得把同步到达顺序静默视作真实生长顺序；阶段 A 提供必要的目标顺序核对/拒绝语义，阶段 B 实现明确的提示确认交互。不得引入多写者协调或复杂修订历史。
- **验收**：阶段 A 覆盖 AC1/AC2 的标准化和提交底层夹具、AC4/AC5 的关系及幂等/过期/失败恢复部分、AC6、AC10 的持久化/删除恢复保护、AC11 的规则权威底层与绕过拒绝；使用合成夹具测试正反例和重启读回。AC3、AC4/AC5 的完整 Desktop/HTML 交互、AC8 消费者、AC11 的 Registry 预填与 Web 等接入留阶段 B；AC7/AC9 及真实规则迁移留阶段 C。不得用本阶段测试替代后续完整验收。保持 V1、Source/Dataset、AHE、AFM、Result 等既有行为回归；按 AGENTS 和 Deliver 完成实际检查、构建及适用验收。
- **交付边界**：每个实施 PR 同步修订其实际改变的现行权威合同（§9.1）；不提前宣称后续功能完成，不勾选 Task 11，不增加第二套 Tag/Result 权威。阶段 B 的完整 Rules Book、动态表单、手机/Registry 及 Search/Compare/Web 消费者另行接入；若基础与某个最小消费者不可分，限于证明共享能力且说明范围。禁止真实 Library/真实规则文件的迁移、重复样品合并、Result 大重构与无关 UI 修复。保持 Draft 直至验收；版本及正式发布按 AGENTS，major 另行明确授权。

### 9.4 阶段 B 实施入口（#253 已合并，2026-11-30；实施 PR #254）

**本决策来自 Jack：** 阶段 A 已合并，从 main `ac25cd60` 继续实施阶段 B（首个完整消费者），不重新进行总体设计。复用 #253 已实现的 Tag Dictionary、Growth 记录、规则解析、统一归一化和提交边界；实际代码与合同不一致时按 C1–C15 修正。仅使用隔离合成 Library 与临时 Rules Book、测试手机待收环境；禁止写入真实库、升级真实规则、发布真实 Web 快照或执行正式迁移。

**实施顺序（同一交付内的依赖顺序，不是新增设计关卡）：**

1. **补齐创建闭环与 Rules Book。** 复用 Growth 提交边界，补齐阶段 A 明确留到 B 的 New Sample 与首次 Growth 的原子/可确定恢复提交，失败或重试不能留下半建样品、半条 Growth 或重复 UID；选择已有 Batch 时明确本次新建/实际参与的 Growth，不自动加入所有历史 Growth、不复制共享参数。Rules Book 支持 Growth Type 对已有 Tag 的组合、顺序、必填、合法默认及别名增量；有效配置只有一份语义权威，保存/加载/应用共用校验，版本 1 与 V1 正常使用不受影响。保留用户自定义选项和历史字段；不改真实用户规则文件。核查版本 2 规则读写及发布路径，禁止旧工具覆盖新字段或回填内置别名。
2. **桌面完整闭环。** New Sample、Add Layer、Edit 复用由 Tag Dictionary + Growth Type 驱动的动态表单及统一提交契约；PLD/Sputtering 按已定义字段呈现，支持多衬底/多 Sample 选择。Add Layer 为独立追加操作；Edit 能修正参数和参与 UID，确认影响范围，拒绝失效或过期请求。Detail 显示实际层次、英文标签/单位、历史及待确认原文；Sample 身份、测量、Result、Plot 不随新增/更正层而重分配。未确认具体科学语义不猜测；不新增 Layer 表或重复数据权威。
3. **手机与 Excel 入口。** HTML 使用同一发布表单定义与提交字段，不复制一套 Tag/规则语义；New Sample/Add Layer/Edit 均经现有 pending → 桌面正式提交，明确已提交、待收、已入库及待确认状态。旧 pending 不丢失；请求重复/离线重发、编辑基线冲突、后来 Growth 导致顺序不确定必须可见且可确认/放弃，不以到达顺序代替真实生长顺序。Registry 在 V2 只预填或核对统一表单，明确用户选择后才创建/更正；PN122 型疑似重复提示已有 Sample，保留 UID、历史映射及原始 Excel，不自动合并或删除，不经 Registry 独立写 Growth。V1 Registry 同步行为保持。
4. **消费侧收敛。** Library Detail、Search、Compare、Workbench 生长参数搜索与 Web/Python 导出使用同一权威 Growth → Sample 查询/投影、稳定 Tag ID 和英文 Label，不在不同消费者重新实现别名或单位解析；按 Growth Type/层或明确选择的范围匹配，多层同名 Tag 不扁平化成任意值。单层各入口等义数据可比较，缺失/歧义可见；保留未采用 Growth 契约的旧 Batch 的必要过渡读取直至阶段 C，不能使其旧字段成为已采用 Growth 的第二权威。不得修改科研算法或扩大至 RT/3ω 等 Workflow V2 适配及 Result 重构。PN 展开收起的独立 UI 缺陷不在本 PR。

**验收与交付：** 兑现 AC1–AC6、AC8、AC10、AC11 中阶段 B 的完整消费链路和阶段 A 回归；为跨入口等义、PLD/Sputtering 切换、A/B/C 共长 SRO 后仅 A/B 加 Co、参与更正、日期/类型等字段过期、重发与顺序冲突、原子创建与故障恢复、PN122 型预填、防绕过、多层检索/比较、重启与 Web 投影准备可重复的独立夹具。真实 GUI 使用仓库规定的隔离合成库与最终交付 HEAD，桌面和 HTML 都要验证，不以底层单元测试冒充完整 UI 验收；全量回归、构建及相关检查按 AGENTS/Deliver 执行。手机外部部署与真实 Web 发布不在授权范围；如外部环境无法验证，明确证据边界，不能声称已部署。每个实施 PR 同步修订其实际涉及的 §9.1 权威合同（尤其 Task 8 手机 Edit/Add Layer、Registry 权威及消费者语义）。AC7/AC9、规则文件的一次性实际迁移及全库历史清洗留阶段 C / Task 11 WP8、WP9，不勾选 Task 11、不提前切换真实 Library。

按以上顺序实施，优先在一个 PR 交付完整能力，不为每个模块机械拆 PR；只有实际规模或可验证性确有必要时才按独立可验收的完整能力提出拆分，清楚标注剩余消费者，不开放不安全的半成品入口。具体实现细节由执行者按已批准合同决定，不重复向用户询问已经确认的科研规则。保持 Draft，完成后报告并验收；不得自行 Ready/merge。版本按 AGENTS，major 和真实迁移另行授权。

## 10. 验收矩阵（必须可重复验证）

| ID | 必须提供的证据 |
|---|---|
| AC1 | Desktop / HTML / Excel 表达同一个 PLD 生长事实时，标准字段、类型、单位和关系语义一致；身份与来源标记不要求字节相同。 |
| AC2 | mTorr 单位变体、能量三分量、不同预打/生长频率、历史脉冲厚度、缺省衰减镜的正反例；未知/歧义原文保留，非有限值、非法整数、冲突别名不能悄悄通过。 |
| AC3 | Rules Book 选择 PLD/Sputtering 动态生成对应表单；修改配置不重写或隐藏历史值；系统 Label 英文，用户原文保留。无第二套 PLD 字段 switch 作为语义权威。 |
| AC4 | 创建 A/B/C 三个 Sample 共用 SRO Growth，再只向 A/B 追加 Co：只新增一次 Growth，C 不受影响；重启、Web 与桌面一致；共享参数 Edit 正确提示影响范围。 |
| AC5 | 手机离线/重发/重复拉取、目标已失效、基于旧版本的手机 Edit（不得覆盖较新的桌面修改，保留待处理）、错误 UID、已删除/非本 Batch 目标、失败注入：不能重复生长、重复应用同一请求或目标已失效或留下部分提交；明确状态，不丢用户原始输入。 |
| AC6 | 底层直接写入和 Registry 刷新不能绕过契约；Notes/Result/Trash 等已存在入口不抹掉新字段或不相关科学事实。索引/Export 不是独立可写权威。 |
| AC7 | 旧 V1 合成多来源数据迁移到新 V2，字段对账、时间精度、原文/默认来源、UID 与 Source 关联完整；重复候选不自动合并。存在未裁决冲突时明确阻塞相应提交/放行。 |
| AC8 | 单层同语义样品可正确搜索与比较；多层数据不会被错误扁平化、单位误读或静默排除；显示配置不影响科研数据。测量/分析原有回归不退化。 |
| AC9 | 真实库预演和正式迁移分别授权；备份/恢复、原始文件与必要人工事实的逐项证据，迁移前后完整性可核对。未执行真实验证必须明确披露，不用合成测试替代。 |
| AC10 | 过期 `LibraryBatch` 副本整体保存不清除或覆盖 `growths`；未知 JSON 字段往返行为明确；Sample 的 Trash/恢复/永久删除不留下悬空 Growth 引用；同日多条 Growth 重启后顺序不变；请求中重复 UID 被拒绝或去重并明确提示；Edit 重选参与样品的确认、层序重算与测量归属不变。实施 brief 须为每个子场景命名独立夹具。 |
| AC11 | 只有一个规则来源：生效别名表由 Tag Dictionary 内置默认与用户增量在读取时计算，不落盘第三份；`RulesBootstrapper` 不再写入 Tag/别名默认，且结构性字段不再按空字段反复补写；规则文件版本决定启动器行为；同表头映射到两个 Tag 被拒绝；用户 Rules Book 迁移有备份与逐条对账（含 `厚度` ← 预打次数这类矛盾项进入待确认）。Registry 行只能预填统一表单，不能直接创建 Sample 或写 Growth；PN122 型场景（Native 已存在、Excel 又有同 Batch 同衬底）预填时提示 Edit/Add Layer 而非新建，不产生重复 Sample；Sample 层不再保留生长数值。夹具为合成数据。Web/Python 导出与 Compare/Search 使用 Tag ID，不再以中文旧键作独立权威。 |

## 11. 尚待处理的问题（不重复询问已确认事项）

- [O] 历史异常中的具体日期冲突、重复 Sample 物理同一性、Sputtering 借用表头和未知层序：依据全量预览逐项给出可确认证据；不预先猜测，不必阻塞基础设计。
- [O] 旧单个频率字段适用范围、带两种能量数值的非典型历史文本、衰减镜片数等超出 Boolean 的原文保留，须按具体记录判定。已确认的 2 Hz/无衰减镜默认不重新讨论。
- [O] §5.1 内置默认别名的具体初始内容与迁移对账细节在实施设计中确定。
- [O] 实际切换时机；Sputtering 可用字段的实验室具体语义；多层 Compare 的选择交互。实施时按真实使用需要确定，避免提前建设通用平台。

## 12. 证据索引与设计限制

- 本地审计报告：`spinlab_library_audit_report.md`，§A–I（用户提供，2026-11-30）；真实数量及风险为报告结论，未独立复验。
- [03_DATA_MODEL](https://github.com/Jiaze-Li/SpinLab/blob/4e1b789dab4557905b0d0b0a7267e8475b6370dc/docs/architecture/spinlab/execution/SKELETON.md) §Batch 与 Sample、Storage V2、K5。
- [design-10-storage-v2.md](https://github.com/Jiaze-Li/SpinLab/blob/4e1b789dab4557905b0d0b0a7267e8475b6370dc/docs/architecture/spinlab/execution/design-10-storage-v2.md#L55-L65) §2.2。
- [design-11-v2-migration-readiness.md](https://github.com/Jiaze-Li/SpinLab/blob/4e1b789dab4557905b0d0b0a7267e8475b6370dc/docs/architecture/spinlab/execution/design-11-v2-migration-readiness.md) §0、§4、WP8/WP9。
- [brief-8-phone-new-sample.md](https://github.com/Jiaze-Li/SpinLab/blob/4e1b789dab4557905b0d0b0a7267e8475b6370dc/docs/architecture/spinlab/execution/brief-8-phone-new-sample.md#L10-L52) 原手机提交合同。
- 代码证据：`Library/Logic/NewSampleFields.swift`（固定字段、频率默认），`Library/Logic/NewSampleFormSchema.swift`（表单定义），`Library/Logic/NativeSampleCreationService.swift`（§250–295 Registry 分支），`Library/Logic/LibraryRegistryParser.swift`（§267–386 数值提取及单位），`Library/Storage/LibraryStore+Drawers.swift`（§538–573 持久化），`Library/Registry/RegistryGrowthEnergyMapper.swift` 与 `RegistryGrowthPulseMapper.swift`（可复用语义映射），`Library/UI/LibraryViewComputationService.swift`（§30–83 字段展示），`Resources/WebLibraryTemplate/app.js`、`compare.js`、`scripts/web_library_export/builders.py`（Web 消费）。

本稿是基于用户决策及 GitHub 固定基线的静态架构研究；建议的 `batch.json.growths`、ID 形态、Tag 拼写、交付分组均未实施。没有运行 GUI、没有改变真实 Library、没有提交 GitHub PR。§5.1 与 §6.1 的实例来自一次对本地真实 Library 和 Rules Book 的只读核对（未写入、未复验），其余部分未读取真实库。独立 Design 审查应核对当前生产调用链、已有安全约束和具体迁移证据，而非把本文当成通过验收的实现。
