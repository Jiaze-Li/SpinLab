# Task 11 P2 设计：公共测量语义与映射架构

- **状态**：设计由 PR #259 合并。2026-12-04 在 #260 补充实施分界（见 §0.1、§5.2、§8、§9）；不授权真实 Rules Book/Library 写入或迁移。
- **基线**：`main` `113418bd2edaed0d5ef65f8fb8ee987ff8d42480`（v6.15.1，#257 Parser 保真已合并；#255 Audit `2253b50c`）
- **继承合同**：[03_DATA_MODEL](../../../../specs/03_DATA_MODEL.md)、[执行包 README](README.md)、[Task 11 §4.4](design-11-v2-migration-readiness.md#44-wp5wp6测量语义审计与标准化架构收口2552026-12-03-sgt)、[WP1–WP4 合同](design-11-wp1-source-ingest.md)、[P1 Parser 合同](brief-11-parser-fidelity.md)、[P2 任务合同](brief-11-p2-measurement-semantics.md)、[测量语义 Audit](audit-11-measurement-semantics.md)

---

## 0. 决策分层与边界

| 类别 | 内容 | 说明 |
|---|---|---|
| **已确认产品与架构原则（不重选）** | Source 原字节不改、唯一 Sample 归属；Parser 只提取文件自身事实；Measurement Dictionary（规范）与 Mapping Book（实验映射）分离；必要信号缺失即转换失败；标准化可做没有可选参数的确定性换算来补齐必需列（如 3ω LVM 的激励电流 = V1ω_X / R_H，2026-12-10 Jack 决定），凡需要选择的（拟合、扣背景、选区间、选模型）属于分析；规则变化不静默重解释历史；消费者只读标准化语义 Dataset，不读来源格式；Q1/Q4/Q6d 已决事项 | 来自 `brief-11-p2-measurement-semantics.md` 与 `design-11 §4.4.1` |
| **建议的技术细节（L1/L2 可在实施时微调）** | `PhysicalQuantityID` 兼容与 `MeasurementColumnSemantics` 正交字段设计；`measurement_table_v1` `codecVersion = 2` 结构；`measurement_mappings.json` 完整有效 Profile（输入最小布局复用见 §0.3）；`requestHash` 绑定 `mappingHash` 与 `contextDigest`；`file` 虚拟通道的读取时派生；P2a/P2b 逻辑拆分 | 本文 D1–D4 给出具体可实施契约 |
| **科研/产品事项（2026-12-05 更新）** | RT 的 Q2a/Q2b/Q6a/Q7/Q8 已确认部分与证据核验任务见 §0.2；其他 Workflow：`Q3`（3ω）、`Q5`（IV）、`Q6b`（AHE）、`Q6c`（XY）、`Q9`、`Q10`、`Q11`（XY-LVM 顺序修复时机）、`Q12`（更正 UI 范围） | 已有明确用户约定不重复询问；客观可核实的事实由 Worker 核实，必要证据不足则不启用相应 Profile |

---

### 0.1 2026-12-04 实施范围决定（本决策来自 Jack）

真实 Library 仍处于 V1，近期不使用开发中的 Storage V2。接受 V2 已生成 Dataset 的科研信息补录能力在开发期暂时禁用，不建设专门的 Codec v1/v2 补录兼容分支。V1 Library 的日常行为不变；Storage V2 Source-only 仍可补录未知事实，已有 Dataset 的科研语义变更须受统一保护，明确提示暂不能更正，不允许静默失败。

P2a 分为两个独立实施交付：#260（首次标准化、语义存储/读取、正式 Plot、幂等及更正前锁定）→ P2a-2（独立显式安全更正与联合事务恢复）→ P2b（真实 RT 接入）。更正验收不取消，不以临时禁用作为最终产品能力；P2a-2 必须通过且具备相应可用修改入口后才能启用真实 Mapping。技术收口还包括明确谐波 unknown 与不适用、保留数据库 2→3→4 升级链、显式更正操作重放核对原请求。实施边界以 [#260 实施合同](brief-11-p2a-measurement-foundation.md) 为准。

### 0.2 2026-12-05 RT 科研约定与 P2b 启动（本决策来自 Jack）

#260 / #272 已合并（`be6a5cab` / `044c2a47`），P2a 已完成；启动 [P2b 实施合同](brief-11-p2b-rt-semantic-workflow.md)。能通过原始数据审计、采集程序、仪器文档可靠确定的事实由 Worker 核实、留证，不反复询问 Jack；真正无法客观确定且影响科研结论的事项才需要人工决定。

- **Q2a：** LVM `Temp` = K，`Position` = deg（用户确认）；Field 是 Oe 或 T，尚未确定，Worker 结合实际扫场范围及记录只读核实；不运行时猜测单位，不阻塞 RT。
- **Q2b：** 文件名 `Iac` 为峰值（peak），锁相 X/Y 为 RMS V（用户确认，#255 A2 781 个可判别文件的计算关系支持）。标准化保留振幅口径，仅分析时按需转换；不重新计算已存 R_H、不在 Standardizer 做 √2 换算。
- **Q6a：** RT 都为纵向 Rxx；DAT 目标 Sample 的 Bridge N Resistance 对应该样品 Rxx，以已确认有效通道为准。CN_ 别名是否适用于 RT 由 Worker 核实，不擅自增加。
- **Q7：** PPMS Excitation 的峰值/RMS/具体模式由 Worker 根据相应官方仪器文档、配置与原始文件核实；目标桥实际 Excitation 与文件名标称分开记录，实际激励采用该桥文件自身证据（#255 A2 已证明经常不一致）。未知口径不作已确认事实，不用于依赖口径的计算。
- **Q8：** RT-LVM 的 `1st R_H` 为 Rxx；未特别标注谐波的 RT 默认 1ω（用户实验约定，不是由解调器序号或数值大小推断）；明确矛盾证据时拒绝自动映射。DAT 同样须核对实际仪器测量模式，存在明确 DC/其他相反证据不标成 1ω。Worker 自行核查可靠真实 DAT/LVM 对照；未找到配对则如实记录，不能把不同物理条件下的实测数值一致作为强制验收。

- **Q8 实施中补充（2026-12-05，本决策来自 Jack）：** PPMS 手册表明默认驱动模式为直流换向（AC drive mode：施加直流激励、换向后平均），与“DAT 按 1ω 记录”冲突。Jack 决定：DAT 如实记为 `dc`（电流换向直流电阻），RT-LVM 记为 1ω，RT 工作台把两者作为线性纵向 Rxx 同图分析；数据记录保留二者区别。取证见 [P2b 证据记录](evidence-11-p2b-rt.md)。

上述规则不推广到 AHE/XY/3ω/IV；Field 及其他工作流未确认事实继续留在对应阶段。§6.1–6.2 保留历史合成推演（其中 .dc 等假设不是实际配置）；§6.3 旧待决表以本节及 P2b 合同为准。仅在 RT 真实 Profile 的必要科研证据与验收通过后开启 RT 的生产 V2 Mapping；不授权真实 Library/Rules Book 写入、迁移或正式切换。

### 0.3 2026-12-05 配置复用与实施顺序决定（本决策来自 Jack）

结合 #280 两轮只读评估（[仪器定义与实验 Mapping](https://github.com/Jiaze-Li/SpinLab/pull/280#issuecomment-7434614972)、[文件布局与 Workflow 路线](https://github.com/Jiaze-Li/SpinLab/pull/280#issuecomment-7434737820)）：保持 RT → AHE → XY → 3ω → IV 逐个科研 Workflow 的完整交付与渐进启用；不按文件扩展名批量预建实验 Mapping。配置组织与交付顺序是独立决策。已知 PPMS DAT 仪器布局共性足以在 #280 先实施最小共享定义，再完成 RT，不另开 PR、不推迟至 XY。

一份 Rules Book 内，PPMS 的已核实布局事实（列匹配、基础物理量/单位族、源单位、值来源、显式辅助列）可复用；实验定义负责 Rxx/Rxy、扫描轴、谐波、随测量模式变化的口径、通道归属与必要信号。仅允许单层显式引用，确定性展开为现有完整 `MeasurementMappingProfile` 后校验；旧扁平 Profile 保持可用，LVM 先用扁平配置。不得引入通用继承、覆盖、组合 DSL、第二 Dictionary 或两套 Standardizer。第 3 节原扁平合同仍是**有效 Profile 与下游消费合同**，输入配置允许按本节扩展。详细实施与验收见 [P2b §3 A0](brief-11-p2b-rt-semantic-workflow.md)。

快照与 hash 始终针对完整有效 Profile，而不是引用名；等价展开保持原 hash，实际共享定义变动反映到引用者 hash，按版本约定同步更新。历史 Dataset/快照不重新解释；#260/#272 的持久化、重放、更正和故障恢复合同不变。先用合成复用与实际 RT 验证，不将待决 AHE/XY 语义写入有效规则本，也不为分层提前启用其他 Workflow。

## 1. 现状代码基线（HEAD `113418bd` 核实）

| 模块 / 符号 | 现状事实 | 对 P2 的直接影响 |
|---|---|---|
| [PhysicalQuantityID.swift](../../../../Sources/SpinLabDomain/PhysicalQuantity/PhysicalQuantityID.swift#L14-L29) | 枚举已含 `externalMagneticField`、`temperature`、`current`、`voltage`、`deviceAngle`、`angleOffset`、`rxx`、`rxy`、`resistance1omega`、`resistance3omega` 等 14 项 | `rawValue` 已用于 Sidecar 与 `WorkbenchMetricRecord`，不可破坏；但同时混有基础量与“已含角色/谐波”的电阻枚举，必须定清唯一权威 |
| [PhysicalQuantityRegistry.swift](../../../../Sources/SpinLabDomain/PhysicalQuantity/PhysicalQuantityRegistry.swift#L7-L67) & [PhysicalQuantityUnitTag.swift](../../../../Sources/SpinLabDomain/PhysicalQuantity/PhysicalQuantityUnitTag.swift#L19-L25) | 仅 `magneticField`（`T`）、`temperature`（`K`）、`current`（`mA`）有类型化单位族与规范单位；电阻/电压/角度为 `.untyped` | 需补齐电阻（`ohm`）、电压（`volt`）、角度（`degree`）、频率（`hertz`）单位族与规范换算 |
| [LoadedMeasurement.swift](../../../../Sources/SpinLabDomain/Measurement/LoadedMeasurement.swift#L25-L70), [MeasurementColumn.swift](../../../../Sources/SpinLabDomain/Measurement/MeasurementColumn.swift#L25-L49) & [ZurichLVMLoader.swift](../../../../Sources/SpinLabApp/Library/Assets/ZurichLVMLoader.swift#L192-L210) | #257 已新增 `MeasurementRawMetadata`（`rawHeaderText`、`firstColumnHeaderName`、`declaredColumnNames`、`detectedDataColumnCount`、`hasTableauMarker`）；`ZurichLVMLoader` 将表头列名存于 `rawMetadata.declaredColumnNames`，单列 `MeasurementColumn.rawLabel` 仍为 `nil`；`MeasurementColumn` 仅含原始字段 | Parser 已具备布局识别所需元信息；LVM 映射需结合 `sourceColumnIndex` 与 `rawMetadata.declaredColumnNames` 匹配，且列模型尚无语义属性 |
| [MeasurementTableCodec.swift](../../../../Sources/SpinLabApp/Library/Assets/MeasurementTableCodec.swift#L11-L59) | `format = "measurement_table_v1"`，`codecVersion = 1`，持久化 `StoredTable`（含 `rawMetadata`）+ 列主序 `values.bin`；解码器拒绝未知 `codecVersion` | 可保持 `format = "measurement_table_v1"`，升级至 `codecVersion = 2` 并在解码器同时兼容 `v1`/`v2` |
| [LibraryAssetService+Standardize.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService+Standardize.swift#L20-L73) & [MeasurementTableAdapters.swift](../../../../Sources/SpinLabApp/Library/Assets/MeasurementTableAdapters.swift#L32-L60) | `requestHash` 仅哈希 `sourceID | adapterID`；`outcome.state == "standardized" && adapter_id == adapterID` 时直接返回旧 Dataset；`AssetStandardizationAdapter.standardize` 不接收 `SourceContext` 与 `MappingProfile` | **核心缺口**：改规则会静默返回旧 Dataset；Standardizer 无法读取已确认工作流/条件/通道 |
| [LibraryAssetService+Revise.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService+Revise.swift#L24-L66) | `reviseDataset` 已实现同 ID 递增 `revision`、`expectedRevision` 乐观并发检查、使依赖 Live 过期、不动 Snapshot/Result；生产代码尚无调用方 | 可直接复用为“同一信号显式更正”的底层持久化边界 |
| [LibraryAssetService+SourceIngest.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService+SourceIngest.swift#L309-L390) & [SourceContextModels.swift](../../../../Sources/SpinLabApp/Library/Assets/SourceContextModels.swift#L10-L34) | `amendSourceContext` 只允许 `unknown -> confirmed`（对 `measuredAt` 额外允许 `.fallback` 被覆盖，但 `ContextOrigin.isConfirmed` 对 `.fallback` 返回 `true`） | 需统一复核 `.fallback` 资格，并补充“已确认值/映射的显式更正”安全路径 |
| [LibraryAssetService+Plot.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService+Plot.swift#L536-L564) & [MeasurementInputResolver.swift](../../../../Sources/SpinLabApp/Library/Assets/MeasurementInputResolver.swift#L38-L68) | `validatePlotInputs`（由 `validatePlotRequest` 调用）对 `measurement_table_v1` 校验 `storedChannels(db, sourceID:)`；`InboxSelectionWorkbenchPanel` 的 `v2ChannelCandidates` 仅对 `.dat` 生成通道 | 新入库 LVM 的 `storedChannels` 为空，必须通过 SQLite 落盘的 `deviceScope` 与统一的读取时 `file` 通道派生打通目录、Resolver 与 Plot 校验 |
| [AnalyzeRTWorkflowUseCase.swift](../../../../Sources/SpinLabApp/Workbench/Workflows/RT/Logic/AnalyzeRTWorkflowUseCase.swift#L66-L83), [IngestAHESelectionsUseCase.swift](../../../../Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/IngestAHESelectionsUseCase.swift#L129-L136) & [AHEAxisDetector.swift](../../../../Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/AHEAxisDetector.swift#L17-L41) | RT 仍按 `.dat`/`.lvm` 分叉走 `RTPPMSDatParser` / `ThreeOmegaLVMParser`；AHE V2 已走 `MeasurementTableCodec`（`v1`），按硬编码列名取列并显式执行 `Oe -> T` 换算 | P2b 按 Workflow 开关先将 RT 迁入新路线；未迁入的 AHE V2 在 P2 保持 `v1` 兼容并**禁止**误读 `v2` 标准数值（防二次 `Oe -> T` 换算） |

---

## 2. D1：科研标准语言与数据合同

### 2.1 Measurement Dictionary（唯一科研规范权威，代码内）

沿用 `PhysicalQuantityID` + `PhysicalQuantityRegistry` + `PhysicalQuantityUnitTag` 作为唯一物理量与规范单位权威，**不另建第二份 Dictionary**。

#### 2.1.1 避免“电阻 + Rxx”与“Rxy”双权威

`PhysicalQuantityID` 已发布 `rxx`、`rxy`、`resistance1omega`、`resistance3omega`、`voltage`、`current`、`temperature`、`externalMagneticField`、`deviceAngle`、`angleOffset`（且 `rawValue` 绑定了既有 Sidecar / `WorkbenchMetricRecord`）。为保持兼容同时杜绝双权威，采用**约束正交模型**：

1. **保留既有 `PhysicalQuantityID` case**（不删改已发布 `rawValue`）；仅按当前消费者需要补充 `frequency`（`Hz`，用于 3ω/LVM 参考频率列）。
2. **列级语义由 `MeasurementColumnSemantics` 补齐正交属性**：
   - `quantity: PhysicalQuantityID`
   - `role: SignalRole?` — `sweepAxis | longitudinal | transverse | reference | excitation | frequency | auxiliary`
   - `harmonic: HarmonicSpec` — 显式枚举：`dc`（已确认直流/非调制） | `order(Int)`（已确认锁相谐波阶数，如 `1`、`3`） | `unknown`（科研事实未确认） | `unspecified`（不适用谐波的标量轴如温度/磁场/角度）；**禁止将未知、直流和不适用混同**。必要信号依赖的谐波未确认时拒绝标准化或科研消费。不能仅凭 PPMS/RT 测量模式推断直流。
   - `component: SignalComponent?` — `x | y | r | theta`（用于锁相解调分量；直接电阻/标量轴为 `nil`）
   - `amplitudeBasis: AmplitudeBasis?` — `rms | peak | dc`（**`current` / `voltage` 作科学分析输入时必填**；电阻/温度/磁场/角度为 `nil`）
   - `valueOrigin: SignalValueOrigin` — `measured | setpoint | instrumentComputed`
   - `channelSlot: String?` — 映射目标通道槽位（如 `"ch1"`, `"ch2"`, `"ch3"` 或 `"file"`）
3. **单一权威规范表达与兼容（Validator 硬规则）**：
   - 新 Mapping 中的电阻类科研列统一使用 `rxx`（强制 `role = .longitudinal`）与 `rxy`（强制 `role = .transverse`），并由 `harmonic` 明确区分 `.dc`、`.order(1)`、`.order(3)`（例如 3ω 纵向谐波电阻为 `quantity: .rxx, role: .longitudinal, harmonic: .order(3)`）；
   - `resistance1omega`、`resistance3omega` **仅作为历史 `PhysicalQuantityID` 兼容标识保留**（供既有 Sidecar / `WorkbenchMetricRecord` 读取）；**新 `MappingProfile` 禁止以 `resistance1omega` / `resistance3omega` 作为目标 `quantity`**，彻底消除 `rxx + harmonic: .order(1)` 与 `resistance1omega` 的双重表达；
   - `rxx` 禁止配 `role: .transverse`，`rxy` 禁止配 `role: .longitudinal`。

#### 2.1.2 单位族扩展与口径语义

在 `PhysicalQuantityUnitTag` 与 `PhysicalQuantityRegistry` 中新增当前消费者所需单位族（无消费者需求者不穷举）：

| 物理量 / 家族 | 新增单位枚举 | 规范单位（Canonical） | 换算原则 |
|---|---|---|---|
| `.magneticField`（已有） | `MagneticFieldUnit`（`T`, `mT`, `Oe`, `kOe`, `G`） | `T`（Tesla） | `1 Oe = 1e-4 T` |
| `.temperature`（已有） | `TemperatureUnit`（`K`, `C`） | `K`（Kelvin） | `T(K) = T(C) + 273.15` |
| `.current`（已有） | `CurrentUnit`（`A`, `mA`, `uA`） | `mA`（milliampere） | 线性倍率；**峰值/有效值不自动互算为同一 `amplitudeBasis`**，保留真实 `amplitudeBasis` |
| `.resistance`（新增） | `ResistanceUnit`（`ohm`, `kohm`, `mohm`） | `ohm`（Ω） | 线性倍率 |
| `.voltage`（新增） | `VoltageUnit`（`V`, `mV`, `uV`, `nV`） | `V`（Volt） | 线性倍率；必须带已确认 `amplitudeBasis` |
| `.angle`（新增） | `AngleUnit`（`degree`, `radian`） | `degree`（°） | 线性倍率 |
| `.frequency`（新增） | `FrequencyUnit`（`hertz`, `kilohertz`） | `hertz`（Hz） | 线性倍率 |

- **峰值 / RMS 原则**：规范单位相同（如 `V` 与 `V`、`mA` 与 `mA`）不代表口径相同。Standardizer **不做** `peak ↔ rms` 自动乘除 `√2`，而是把已确认的 `amplitudeBasis` 忠实写入列语义，由分析层按需校验或显式转换。当 `current`/`voltage` 列被标为 `required: true` 或被 `requiredSignals` / `consistencyChecks` 引用时，未确认 `amplitudeBasis` 在配置校验阶段即判 `mapping_invalid`；作为可选/辅助列时允许携带 `amplitudeBasis == nil` 落盘，但若被分析查询则由 `missingAmplitudeBasis` 拒绝。

### 2.2 Parser 原始列 vs 已映射标准列

| 边界 | 职责 | 禁止事项 |
|---|---|---|
| **Parser（`PPMSDATLoader` / `ZurichLVMLoader`）** | 忠实输出 `LoadedMeasurement`：`rawMetadata`（原表头、首列名、声明列名列表、实际数据列宽、`hasTableauMarker`）、原始列（`stableSourceKey`、`rawLabel`、`sourceColumnIndex`、原始 `values`、文件自带 `sourceUnit` 或 `.undeclared`）、诊断（截断、非数值、#257 `unsupported_layout`） | 不赋未经确认的科研语义；不丢弃多段表头或超宽列；不把 `declaredColumnNames.count == 21` 当作实际 21 列数据 |
| **Standardizer → 唯一正式 Dataset** | 持有一个 `MappingProfile` + 已确认 `SourceContext`，一次完成列分配、单位换算、语义标注与一致性校验，输出单个 `measurement_table_v1` Dataset（`codecVersion = 2`） | 不建第二份“忠实但未映射”的正式 Dataset；未映射列可作为 `semantics = nil` 的辅助列忠实保留原值与原单位，**分析读取器禁止读取 `semantics == nil` 的列** |

### 2.3 Dataset 持久化契约（`measurement_table_v1` `codecVersion = 2`）

> 长期规范已移到 [specs/07_MEASUREMENT_TABLE_FORMAT.md](../../../../specs/07_MEASUREMENT_TABLE_FORMAT.md)，以它为准；本节保留设计推导。

- 保持 `MeasurementTableCodec.format == "measurement_table_v1"`（`reviseDataset` 与 `PlotFormatRegistry` 均绑定该格式名）。
- **原始数据接口与标准科研数据接口严格隔离（防止单位混淆与 10000× 二次换算）**：
  - `LoadedMeasurement` / `MeasurementColumn`（`raw` 数值 + `sourceUnit`）是**纯原始未映射接口**，仅用于 Parser 输出及 `codecVersion = 1` 旧表格（如 P3 迁入前的 AHE V2）。
  - `codecVersion = 2`（已映射标准 Dataset）**不得**将已换算的标准数值（如 `1.0 T`）塞回标着 `sourceUnit = Oe` 的 `LoadedMeasurement` 中。`MeasurementTableCodec.decode` 对 `v1` 与 `v2` 返回明确区分的解码结果：
    - `v1` → `.legacyUnmapped(LoadedMeasurement)`（数值与 `sourceUnit` 保持原始未换算，如 `10000 Oe`）；
    - `v2` → `.standardized(StandardizedTableDataset)`，内含 `mappingProvenance`、`effectiveContextSnapshot`、`rawMetadata` 及 `[SemanticDatasetColumn]`（每列仅存一份 `values: [Double]` 与其对应的 `valueUnit`——已映射列存规范单位数值与 `canonicalUnit`，未映射辅助列存原始数值与 `sourceUnit`——**数值与实际单位在类型与存储上始终 1:1 一致，不存两份数值**）。
  - 既有旧消费者（如 [IngestAHESelectionsUseCase.swift](../../../../Sources/SpinLabApp/Workbench/Workflows/AHE/Logic/IngestAHESelectionsUseCase.swift#L129-L136)）调用旧原始接口时，若遇到 `v2` 标准 Dataset **直接拒绝**（`requiresSemanticConsumer`），从类型系统上杜绝“对已换算成 `1.0 T` 的数据再做一次 `Oe -> T` 换算”的错误。
- `codecVersion = 2` 持久化结构：
  - `StoredTable`（`v2`）保留 `v1` 全部字段（`codecVersion`, `loaderFormat`, `rowCount`, `columns`, `diagnostics`, `rawMetadata`），新增：
    - `mappingProvenance: MappingProvenanceSnapshot`（`profileID`, `profileVersion`, `profileContentHash`, `profileSnapshotJSON`, `contextDigest`, `appliedAt`）
    - `effectiveContextSnapshot: EffectiveContextSnapshot`（标准化时生效的 `workflowID`、关键条件及来源、`effectiveChannels`、`deviceScope`）
  - `StoredColumn`（`v2`）保留 `stableSourceKey`, `sourceColumnIndex`, `rawLabel`, `physicalQuantityID`, `instrumentChannelLabel`：
    - `unit: StoredUnit`：**始终表示 `values.bin` 中实际数值的当前单位**（已映射列为 `canonicalUnit`，未映射辅助列为 `sourceUnit`）；
    - `sourceUnit: StoredUnit?`：仅记录来源原始单位作溯源审计；
    - `semantics: MeasurementColumnSemantics?`（未映射辅助列为 `nil`）。
  - `values.bin`：只保存一份列主序 `Float64` 数组（已映射列为规范单位数值，未映射辅助列为原始数值）；原始字节始终由 `Source` 完整保存。
- **过渡期与旧 `codecVersion = 1` 兼容性**：
  - `v1` 解码为 `.legacyUnmapped`（`isSemanticallyMapped == false`）。
  - **按 Workflow 逐步启用新标准化路线（禁止未迁入工作流受阻）**：
    - 维护明确的**已启用 Mapping 工作流集合**（P2b 为 `["RT"]`；后续 P3 启用 `AHE`，P4 `XY`，P5 `3omega`，P6 `IV`；`RSM` 沿用独立 WP7 路线）。
    - **已迁入的工作流（P2b 起为 `RT`）**：入库标准化**强制走 Mapping + Selector → `codecVersion = 2`**；缺少或冲突 Mapping、缺必要信号一律 `not_standardized` 失败，**绝不回退到旧 `v1` 或旧位置解析器**。
    - **尚未迁入的工作流（P2 期间的 `AHE` 等）**：继续沿用现有 `codecVersion = 1` 忠实表格标准化与既有消费路径，保证 P2a/P2b 上线后 AHE 等现有功能正常接收与分析新数据；唯一已确认开发期例外为 §5.2 中 Storage V2 已生成 Dataset 的科研字段补录暂禁。真实库为 V1（无真实 V2 库），无需自动迁移；开发/测试 `v1` 夹具在对应工作流迁入后通过显式更正路径升级为 `v2`。

---

## 3. D2：Mapping Book 与 Selector

### 3.1 Mapping Book（`measurement_mappings.json`）

复用 `RuleLoader` 与 Rules Book 目录（与 `workflow.json` 同级），使用单一 JSON 文件 `measurement_mappings.json`。#260 的完整扁平 Profile 继续有效；#280 增加 §0.3 的最小布局引用并在加载时展开为同一完整 Profile（不建规则继承、组合 DSL、打分引擎或通用插件平台）。

下例为历史合成配置，不是可直接部署的 RT 默认 Profile；实际 41 列辅助白名单、谐波与布局适用条件按 P2b 核验。

```json
{
  "schemaVersion": 1,
  "profiles": [
    {
      "id": "rt_ppms_dat_standard",
      "version": 1,
      "displayName": "RT PPMS DAT (Bridge N = Rxx)",
      "deviceScope": "channelScoped",
      "applicability": {
        "containerFormat": "ppmsDAT",
        "requiredWorkflowID": "RT",
        "firstColumnHeaderName": null,
        "expectedDataColumnCount": null,
        "requiredRawLabels": ["Temperature (K)"],
        "requiredFilenameTokens": [],
        "excludedFilenameTokens": ["MR", "AHE", "XY"],
        "headerSignatureHash": null
      },
      "channelBinding": {
        "mode": "templatePerConfirmedChannel",
        "bridgeColumnTemplate": "Bridge {N} Resistance (Ohms)",
        "excitationColumnTemplate": "Bridge {N} Excitation (uA)"
      },
      "columnMappings": [
        {
          "match": { "rawLabel": "Temperature (K)" },
          "quantity": "temperature",
          "sourceUnit": "K",
          "role": "sweepAxis",
          "harmonic": { "kind": "unspecified" },
          "component": null,
          "amplitudeBasis": null,
          "valueOrigin": "measured",
          "channelSlot": "file",
          "required": true
        },
        {
          "match": { "bridgeTemplate": "Bridge {N} Resistance (Ohms)" },
          "quantity": "rxx",
          "sourceUnit": "ohm",
          "role": "longitudinal",
          "harmonic": { "kind": "dc" },
          "component": null,
          "amplitudeBasis": null,
          "valueOrigin": "instrumentComputed",
          "channelSlot": "ch{N}",
          "required": true
        }
      ],
      "requiredSignals": [
        { "quantity": "temperature", "role": "sweepAxis", "scope": "file" },
        { "quantity": "rxx", "role": "longitudinal", "scope": "perConfirmedChannel" }
      ],
      "requiredContext": [],
      "consistencyChecks": [],
      "undeclaredColumnPolicy": "allowDeclaredAuxiliary",
      "knownAuxiliaryRawLabels": ["Comment", "Time Stamp (sec)", "Status (code)", "Sample Position (deg)", "Magnetic Field (Oe)"],
      "knownAuxiliaryTemplates": ["Bridge {N} Resistivity*", "Bridge {N} Excitation (uA)", "UnconfirmedBridgeResistance"]
    }
  ]
}
```

- **已知辅助列显式白名单**：当 `undeclaredColumnPolicy == "allowDeclaredAuxiliary"` 时，仅当列匹配 `knownAuxiliaryRawLabels`（精确列名）、`knownAuxiliaryTemplates`（含未在 `effectiveChannels` 内的其它桥列，例如仅确认 `ch2` 时文件里的 `Bridge 1/3 Resistance (Ohms)` 及 `Bridge 1/2/3 Resistivity`）才作为 `semantics = nil` 的辅助列保留；其余任何未声明列均触发 `undeclared_columns`。

- **多样品同接线复用**：通过 `bridgeTemplate`（`{N}` 按 `Source` 已确认的 `effectiveChannels` 展开，如 `ch2` → 桥 2），不同样品在同一接线规则下**共用一条 Profile**，无需逐样品复制。
- **内容哈希（`profileContentHash`）**：对规范化编码（`sortedKeys`）的单条 `MappingProfile` 计算 SHA-256，与 `id` + `version` 一并持久化。
- **与现有 Rules Book 分工**：
  - `workflow.json`（含 `measurementTagRules`）负责“入库识别工作流与展示标签”；
  - `measurement_mappings.json` 负责“在已确认布局 + 上下文下如何把原始列解释为科研语义”；两者互不覆盖。

### 3.2 确定性 Selector 与校验失败策略

**适用范围隔离与按 Workflow 渐进启用**：
- `MappingBook` 与 Selector **仅作用于表格类 `measurement_table_v1` 适配器**（`ppms_dat`、`zurich_lvm` 及未来 `csv`），且**仅对已启用 Mapping 的工作流**（P2b 为 `["RT"]`）生效；非表格适配器（`afm_ibw@1`）与尚未迁入的工作流（P2 期间的 `AHE`）不受影响，`FilenameRuleSet` 的 Inbox 工作流识别保持独立。
- 已启用 Mapping 的工作流严格执行 Selector 与校验，**失败后禁止回退到旧 `v1` 或旧位置解析器**。

Selector 输入：`(LoadedMeasurement, originalFileName, FilenameRuleSet, confirmedSourceContext, MappingBook)`。

1. **前置布局拒绝**：若 Parser 产出致命结构问题（如 #257 `unsupported_layout`、LVM 丢行、数据列数与 Profile 不符），直接失败（`unsupported_layout`），不进入匹配。
2. **确定性候选过滤**：仅当 `applicability` 全部条件满足（容器格式、已确认 `workflowID`、首列名、`expectedDataColumnCount`、`requiredRawLabels`、必需/排除词元、`headerSignatureHash`）时入选。
   - **禁止**：从数值幅值、文件扩展名猜物理量，或把 `1st`/`2nd` 当作谐波阶数。
   - **词元复用**：文件名分词沿用 `FilenameRuleSet` 分词器；若文件名携带与选中 Profile 明确冲突的词元（如 `chA_Rxy_chB_Rxx` 命到正向顺序 Profile），直接排除或报错。
3. **基数与合法性裁决**：
   - `0` 条候选 → `not_standardized(code: "mapping_missing")`；
   - `>= 2` 条候选 → `not_standardized(code: "mapping_conflict", detail: 列出冲突 profileID)`；
   - `1` 条候选（或用户在人工入口显式指定一条且通过兼容性校验）→ 执行以下校验，任一失败即整次拒绝并保留 Source：
     - `undeclared_columns`：存在既未映射又不属于允许辅助列的数据列（`undeclaredColumnPolicy == .reject` 时）；
     - `channel_unconfirmed` / `channel_conflict`：Profile 为 `channelScoped` 但 `effectiveChannels == nil` 或为空，或声明了 `singleDevice` 但 `effectiveChannels` 含多个样品/冲突 PPMS 通道；
     - `missing_required_signal`：必要信号列缺失、或该通道整列全为 `NaN`/空（**真实 `0.0` 为有效值，不判缺测**；部分行 `NaN` 按 Profile 声明的明确策略处理：若要求全列有效或有效行数为 `0` 则失败，不静默填零或换桥替代）；
     - `consistency_check_failed`：如声明了 `R_H == V_1x / I_rms` 校验且超出容差（或缺少校验所需已确认 `current` 上下文）。

### 3.3 配置损坏、版本更新与首版人工入口

- **配置未加载或 JSON 损坏**：仅对已启用 Mapping 的表格类 `measurement_table_v1` 自动标准化执行 fail-closed，报 `mapping_book_unavailable` / `mapping_book_corrupt`（不退回硬编码猜测）；不影响未启用 Mapping 的工作流、RSM 独立路线、AFM IBW 等非表格资产与既有 `FilenameRuleSet` 分类。
- **版本更新**：规则本修改只影响之后的新标准化或显式更正操作，**不静默重解释已有 Dataset**。

**配置新增与复用步骤（#260 已实现；生产启用集合为空，下列步骤当前只在合成测试中生效）：**

1. 在 Rules Book 目录（与 `workflow.json` 同级）编辑 `measurement_mappings.json`，在 `profiles` 中追加一条完整 Profile（§3.1 为历史合成示例，不可直接用作真实配置；#280 也允许 §0.3 的显式布局引用），改动旧条目时递增其 `version`。
2. 无需重启：每次标准化都重新读取该文件。整本任一条目无效（未知键、单位/语义不合法、重复 `id`）时整本拒绝，原因见 Source 的未标准化状态。
3. 同一布局的其他样品直接复用同一条 Profile；`{N}` 按各自确认的通道展开。新列名/列顺序的变体另加一条，并用 `applicability` 使两条不同时命中。
4. 使用了文件名 token 条件时，Rules Book 的分词规则必须可用，否则报 `filename_rules_unavailable`。
5. 之前失败的文件用新操作重试（现有“Standardize again”）；已生成 Dataset 的文件必须通过 #272 的显式安全更正换映射，不走普通标准化。
6. 全新容器格式另需一个只负责忠实读取的 loader/adapter；分析端不改。
- **首版可配置性（D2 验收）**：
  - 支持通过 Rules Book 目录下的 `measurement_mappings.json` 新增/编辑完整 Profile 并重载生效（无需改 Swift）；
  - 在 Inbox / Library 资产详情提供最小人工选择/诊断入口：展示 `mapping_missing` / `mapping_conflict` / `missing_required_signal` 原因，允许为当前 Source 选择兼容 Profile（或触发新 `operationID` 重试）。复杂可视化列映射编辑器留待后续需求确认，不在 P2 预建。

---

## 4. D3：归属与统一科研消费

### 4.1 通道级（PPMS）与文件级（LVM）归属统一规则

| 形态 | `deviceScope` | 通道权威 | Plot / Catalog / Resolver 所见通道 | 冲突拒绝 |
|---|---|---|---|---|
| **PPMS 多桥 DAT** | `.channelScoped` | `sample_asset_links.effective_channels_json`（入库确认的 `ch1`/`ch2`/`ch3`） | 仅限该 Sample 已确认的 PPMS 通道 | `effectiveChannels == nil` 或未包含 Profile 所需桥（如 XY 需 `ch2+ch3` 但只确认了 `ch2`）→ 拒绝 |
| **单器件 LVM** | `.singleDevice` | Source 的唯一 Sample 归属 + Dataset 快照中 `deviceScope == .singleDevice` | **读取时派生 `EffectiveChannel(id: "file", role: nil)`**（不回写 `source_channels`） | 若 Source `storedChannels` 已存有与单器件冲突的多通道记录，或多样品共享同一文件却使用 `.singleDevice` 测量信号 → 拒绝 |

- **单一共享派生函数与 SQLite 零磁盘 I/O 约束**：为保证 `MeasurementCatalog.listMeasurementCatalog`（[MeasurementCatalog.swift](../../../../Sources/SpinLabApp/Library/Assets/MeasurementCatalog.swift#L123-L180)）继续保持纯 SQLite 批量查询而不逐个读取磁盘 `columns.json`，标准化与显式更正提交时将 `device_scope`（`'channelScoped' | 'singleDevice'`）同步落盘到 SQLite `standardization_outcome`（或 `asset_dependencies.signal_locator`）。`LibraryAssetService` 内提供统一的纯事实派生函数 `resolvedChannelsForDataset(storedChannels:deviceScope:hasActiveSingleOwner:)`，由以下三处共同调用：
  1. [MeasurementCatalog.swift](../../../../Sources/SpinLabApp/Library/Assets/MeasurementCatalog.swift#L164)（目录列表与筛选）
  2. [MeasurementInputResolver.swift](../../../../Sources/SpinLabApp/Library/Assets/MeasurementInputResolver.swift#L38)（`resolveMeasurementInput`）
  3. [LibraryAssetService+Plot.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService+Plot.swift#L536-L564)（`validatePlotInputs`，由 `validatePlotRequest` 调用）

### 4.2 源无关科研取列接口

在 `ResolvedMeasurement`（[MeasurementInputResolver.swift](../../../../Sources/SpinLabApp/Library/Assets/MeasurementInputResolver.swift#L18-L30)）上提供统一语义查询方法，Workbench / Automation **禁止直接按 `.dat`/`.lvm` 扩展名或原始列名取列**：

```swift
struct SemanticColumnQuery: Sendable {
    var quantity: PhysicalQuantityID
    var role: SignalRole? = nil
    var harmonic: HarmonicSpec? = nil
    var component: SignalComponent? = nil
    var channelID: String? = nil   // nil = 自动限定在当前 Sample 有效通道内；多通道时须显式指定
}

enum SemanticColumnLookupError: Error, Equatable {
    case unmappedDataset(datasetID: String)
    case missingColumn(SemanticColumnQuery)
    case ambiguousColumn(SemanticColumnQuery, matchCount: Int)
    case channelNotConfirmed(channelID: String)
    case missingAmplitudeBasis(PhysicalQuantityID)
}
```

- `requireUniqueColumn(_ query: SemanticColumnQuery) throws -> ResolvedSemanticColumn`：
  - 仅在 `isSemanticallyMapped == true` 且通道归属校验通过后检索；
  - 命中 `0` 个 → 抛 `missingColumn`；
  - 命中 `> 1` 个 → 抛 `ambiguousColumn`（不猜、不取第一列）；
  - 命中 `1` 个 → 返回规范单位数值数组、`canonicalUnit`、`semantics` 与溯源 `rawLabel`/`sourceUnit`。
- `matchingColumns(_ query: SemanticColumnQuery) throws -> [ResolvedSemanticColumn]`：仅用于合法需要多通道/多谐波集合的消费者。
- **P2b 首个消费证明**：`AnalyzeRTWorkflowUseCase` 新增基于 `ResolvedMeasurement` 的统一入口：查询 `(quantity: .temperature, role: .sweepAxis)` 与 `(quantity: .rxx, role: .longitudinal, channelID: selectedChannel)`，不再分支调用 `RTPPMSDatParser` 或 `ThreeOmegaLVMParser`。

---

## 5. D4：持久化、操作语义与安全更正

### 5.1 请求哈希与幂等重放绑定

升级 `LibraryAssetService+Standardize.swift` 中的标准化请求绑定：

- **上下文摘要（`contextDigest`）与 `.fallback` 排除**：对标准化时读取的 `SourceContextRecord` 计算确定性 SHA-256，但**只纳入真正已确认的科研事实（`origin == .rule || origin == .manual`）**；`.fallback` 推断值（如文件 mtime 推断或回退默认值）**严禁**作为已确认科研事实参与 Mapping 选择或 `contextDigest`。
- **扩展 `requestHash` 与快照绑定**：
  `requestHash = sha256(sourceID | adapterID | mappingProfileID | mappingContentHash | contextDigest)`
  同时将选中的 `MappingProfile` 快照（`profileSnapshotJSON`）写入 `StandardizeOpPayload`，确保同 `operationID` 的恢复/重试始终使用当时绑定的快照，而不是重新读取已修改的规则本。
- **`LibraryAssetDatabase` Schema 增量升级（`schema_version` `"3"` → `"4"`）**：
  - 当前 [LibraryAssetDatabase.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetDatabase.swift#L143-L147) 严格校验 `schema_version == "3"`。P2a 将 `schemaVersion` 升至 `"4"`，提供 `upgradeFromVersion3`，保留现有 2→3 迁移链并验证 2→3→4 与 3→4：在 `standardization_outcome` 新增可空列 `mapping_id TEXT`、`mapping_hash TEXT`、`context_digest TEXT`、`device_scope TEXT CHECK (device_scope IN ('channelScoped', 'singleDevice'))`。真实库为 V1（无真实 V2 库），仅开发/测试 V2 库平滑升级。
- **行为矩阵**：

| 场景 | 行为 |
|---|---|
| 同 `operationID` + 同 `requestHash` 重放 / 中断恢复 | 直接返回已提交的 `StandardizationResult`（或以 `StandardizeOpPayload` 中已绑定的 `profileSnapshotJSON` 完成恢复，绝不重新读可变规则本） |
| 同 `operationID` + 规则本或上下文已变（`requestHash` 不同） | 拒绝：`operationRequestMismatch`（防静默用新规则覆盖旧操作语义） |
| 新 `operationID` + Source 为 `not_standardized`（补齐规则或上下文后重试） | 允许以新 `operationID` 重新运行 Selector + Standardizer；正常 `.notStandardized` 提交时 `settleFollowups`（[LibraryAssetService+Coordination.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService+Coordination.swift#L115)）已把关联 followup 标为 `'done'`；若因中断残留了旧 `operationID` 的 `'pending'` followup，重试提交时一并清理/作废该 `source_id` 的过期 `'pending'` 行 |
| 新 `operationID` + Source 已为 `standardized`，且 `(adapterID, mappingHash, contextDigest)` 完全一致 | 幂等返回现有 Dataset ID 与当前 revision |
| 新 `operationID` + Source 已为 `standardized`，但 `mappingHash` 或 `contextDigest` 变化 | **`standardizeSource` 直接抛出类型化错误**（如 `LibraryAssetError.alreadyStandardizedWithDifferentMapping`），**严禁**走 `recordNotStandardized`（后者会检查既有 Dataset 并静默返回 `.standardized(...)`），也不得新建第二批重复 Dataset；P2a-2 前明确提示暂不支持更正；完成后引导显式更正路径 |
| 已存在正式 Dataset 时，一次显式更正/重新校验失败 | 保留原正式 Dataset、`standardization_outcome = standardized` 及 Live 依赖保护，**绝不**把旧 Dataset 标成新映射成果 |

### 5.2 安全显式更正路径（Dataset 生成前 vs 生成后严格分界）

**分阶段实施（2026-12-04）：** #260 只实现 A 与 B 的统一锁定及明确失败反馈，接受开发期 Storage V2 中 Codec v1/v2 Dataset 均不可直接补录科研字段；不维护短期兼容分流，不改变 Storage V1。B 的联合事务更正机制及相应可用入口在 P2a-2 独立交付，本轮不开放半成品接口；在该机制完成验收前保持生产 Mapping 启用集合为空。以下为最终更正合同，完整保留。

**#260 实施记录（2026-12-04，技术决定由 Worker 代为作出）：** 测量时间 `measuredAt` 不影响任何数值的读取方式，不进入 `contextDigest`，已有 Dataset 时仍可按原规则补录；锁定范围是 workflow、通道和条件。**P2a-2 需要处理的缺口：** 未经 Mapping 的 v1 Dataset 与 workflow 未知时生成的 Dataset 没有映射记录，P2a-2 要么支持它们的科研信息补录，要么明确接受“迁移前不可补录”；本轮不决定。另记：锁定按 Source 而非文件内容；同一字节“Store as a new Source”可另建一个不同上下文的 Dataset，复用既有 Source 时新填的通道/workflow 不会写入（均为既有归档行为），P2a-2 需一并处理。中断的映射操作在同一 Source 已有更新的已提交尝试后不再复活。

1. **区分 Dataset 生成前补录与生成后更正（防止绕过 `reviseDataset`）**：
   - **A. Dataset 生成前（仅 Source-only / `not_standardized`）→ `amendSourceContext`**：
     - 允许将 `unknown` 与 `.fallback`（`workflow`、`conditions`、`measuredAt`）补录为 `manual`（留 `context_amendment` 审计记录），并修复 `normalizedChannels` / `amendSourceContext`（`SourceIngest.swift:368`）：空数组 `[]` 与 `nil` 同等视为“未确认通道”。
   - **B. Dataset 生成后（已存在 ready Dataset）→ 锁定 `amendSourceContext` 科研字段，强制走显式更正**：
     - 一旦 Source 已存在 ready Dataset，`amendSourceContext` **必须拒绝**任何会改变 `workflowID`、`effectiveChannels` 或影响科研含义/进入 `contextDigest` 的 `conditions` 的补录或修改（抛出 `LibraryAssetError.contextCorrectionRequiresDatasetRevision`），防止出现“`SourceContext` 已变但 `Dataset revision` 未变”的不一致。
     - #260 期间对这类修改明确拒绝并提示暂不可更正，不假装已有可调用的更正服务。P2a-2 完成后，所有生成 Dataset 后的科研上下文/映射修正，必须调用 **`correctSourceAndReviseDataset(sourceID:expectedRevision:contextCorrection:mappingProfile:operationID:rootURL:)`**：
       1. 在写锁内校验 `source_context` 变更（写 `context_amendment` 审计记录，标明 `before -> after`）与目标 `MappingProfile`；
       2. 重新读取 `Source` 原始字节并执行 Standardizer；若失败，**事务中止，原上下文与原 Dataset 均不改**；
       3. 若成功且仍为同一物理信号集合：在**同一提交事务边界内**完成 `reviseDataset`（更新 `assets`、`live_state`）并同步更新 `standardization_outcome`（`mapping_id`, `mapping_hash`, `context_digest`, `device_scope`, `attempted_at`）：
          - 同 `datasetID`，`revision` 递增；
          - `expectedRevision` 不匹配（并发/晚到提交）→ `staleRevision` 拒绝；
           - 更正操作持久绑定实际请求内容（目标、起始 revision、上下文与 Mapping 快照/哈希），同 operationID 同请求重放原回执，异请求拒绝，不因已有 committed 回执而忽略请求差异；
          - 自动把依赖该 Dataset 的 `Live Plot` 标为 `stale`；
          - **`Snapshot` 与人工确认的 `Sample Result` 保持不变**（K10/K11）。
**P2a-2 实施记录（2026-12-04）：** 本决策来自 Jack：用户明确确认后，允许把选错的通道/源列更正为同一 Sample 的另一通道/源列，前提是独立信号组数不变；这属于对原解释的更正，不视为更换物理信号集合，审计记录新旧通道与源列。另一 Sample 在同一文件上持有（或通道未确认、可能持有）的信号一律拒绝。以下由 Worker 代为作出：服务接口为 `correctSourceAndReviseDataset(request, adapter:, operationID:, rootURL:)`，请求携带用户所见的上下文摘要与 Profile 哈希；操作类型 `correct_dataset`，审计复用 `context_amendment`，数据库 schema 不变；器件范围（channelScoped/singleDevice）变化因无法判断同一对象而拒绝；更正只设置或补录条件，不提供删除条件键。

2. **超出当前合同的边界（明确拒绝）**：
   - 若更正涉及**更改 `Source` 的 `Sample` 科研归属**或**把一个 Dataset 拆分成多个独立信号 / 合并多个 Dataset**，P2 明确拒绝并报错提示，不通过“删除后重新入库”绕过安全边界。

**#260 收口记录（2026-12-04，验收前复核）：** 新 `operationID` 幂等返回现有 Dataset 时也写入自己的已提交回执（同 ID 异请求拒绝）；已映射 Dataset 的读取接口以 Dataset 保存的上下文快照回答 workflow 与条件，目录列表和条件筛选同样不返回 `.fallback` 推断值。未映射的 v1 Dataset 行为不变。

---

## 6. D-AC1：合成 RT-DAT 与 RT-LVM 同语义闭环推演

> **声明**：以下推演使用**合成夹具**验证语义流水线等价性；真实实验物理等价仍依赖待确认项（见 §6.3）。

### 6.1 合成输入对照

- **样品**：`smp_syn_001`（已确认归属）。
- **合成 RT-DAT**（`S001_RT_ch2_smp_syn_001.dat`）：
  - 入库上下文：`workflow = RT`（`rule`），`effectiveChannels = [ch2]`（`manual`）；
  - Parser  fact：`loaderFormat = ppmsDAT`，列 `Temperature (K)`（单位 `K`）、`Bridge 2 Resistance (Ohms)`（单位 `Ohm`）、`Bridge 1 Resistance (Ohms)`（全 `NaN`，参考/空通道）、`Bridge 2 Excitation (uA)`（`50.0`）；行 `[300.0, 120.5]`、`[10.0, 45.2]`；尾部省略空列不再误报 `tooFewFields`；
  - Selector 命中：`rt_ppms_dat_standard`（`deviceScope = channelScoped`）；按 `ch2` 展开绑定 `Bridge 2 Resistance (Ohms)`；`Bridge 1` 不在 `effectiveChannels` 内，被忽略；
  - 标准化列：`temperature`（`role: sweepAxis`, `canonicalUnit: K`, `[300.0, 10.0]`）与 `rxx`（`role: longitudinal`, `canonicalUnit: ohm`, `channelSlot: ch2`, `[120.5, 45.2]`）。
- **合成 RT-LVM**（`S001_RT_0deg_1mA_0T.lvm`）：
  - 入库上下文：`workflow = RT`（`rule`），`effectiveChannels = nil`（Inbox 未提供 `.lvm` 通道）；
  - Parser fact（对应 `ZurichLVMLoader.swift:192-210`）：`loaderFormat = zurichLVM`，`rawMetadata.firstColumnHeaderName = "Temp"`，`rawMetadata.declaredColumnNames` 含两段表头列名（第 0 项 `"Temp"`、第 9 项 `"1st R_H"`），`detectedDataColumnCount = 11`，`hasTableauMarker = false`（L4 回退首数值行）；**各 `MeasurementColumn` 的 `rawLabel` 均为 `nil`**、`sourceUnit = .undeclared`、`stableSourceKey` 为 `"col0"`..`"col10"`；Selector 与列映射按 `sourceColumnIndex`（`0`、`9`）结合 `rawMetadata.declaredColumnNames` 匹配；假设该合成 Profile 已按待决占位确认 `Temp` 为 `K`、`1st R_H` 为 `rxx`（`ohm`, `harmonic: .dc`）；行 `[300.0, 120.5]`、`[10.0, 45.2]`；
  - Selector 命中：`rt_zurich_lvm_standard`（`deviceScope = singleDevice`）；
  - 标准化列：`temperature`（`role: sweepAxis`, `canonicalUnit: K`, `[300.0, 10.0]`）与 `rxx`（`role: longitudinal`, `canonicalUnit: ohm`, `channelSlot: file`, `[120.5, 45.2]`）。

### 6.2 持久化、Resolver 与统一分析输入

- **Dataset 持久化**：两者均为 `measurement_table_v1`（`codecVersion = 2`），各自保存完整 `mappingProvenance`（`profileID`、`profileContentHash`、`contextDigest`）与 `effectiveContextSnapshot`。
- **Resolver 所见**：
  - RT-DAT 有效通道：`["ch2"]`；RT-LVM 读取时派生有效通道：`["file"]`；
  - `AnalyzeRTWorkflowUseCase` 对两者执行完全相同的调用：
    - `requireUniqueColumn(quantity: .temperature, role: .sweepAxis)` → `[300.0, 10.0]`（`K`）
    - `requireUniqueColumn(quantity: .rxx, role: .longitudinal, channelID: selectedChannel)` → `[120.5, 45.2]`（`ohm`）
  - 排序与输出 `RTAnalysisResult` 完全一致，并可正常通过 `validatePlotRequest` 保存为正式 RT Plot。

### 6.3 RT 必需待决 vs 可暂缓清单（D-AC1）

> 历史待决清单：2026-12-05 已确认事项及后续 Worker 核验边界以 §0.2 与 P2b 实施合同为准。

| 归类 | 题号 | 问题 | P2 处理方式 |
|---|---|---|---|
| **RT 闭环必需确认（启用真实 RT 配置前由 Jack 确认）** | `Q2a` | LVM 首列 `Temp` 单位是否确定为 `K`（及 `Field`=`Oe`、`Position`=`deg`） | 设计期在合成 Profile 显式标注 `[PENDING: Q2a]`；P2b 真实 RT-LVM 配置前确认 |
| **RT 闭环必需确认** | `Q2b` | LVM `Iac` 为峰值 A、锁相 `X/Y` 为 RMS V | 若 RT-LVM 需校验 `R_H == V_1x / I_rms` 或记录电流口径，P2b 前确认 |
| **RT 闭环必需确认** | `Q6a` | RT-DAT 中 `chN_<样品>` / `CN_<样品>` 的桥 `N` 电阻是否固定为 `Rxx` | P2b 真实 RT-DAT Profile 前确认 |
| **RT 闭环必需确认** | `Q7` | PPMS `Bridge N Excitation (uA)` 口径（峰值/RMS）及 DAT 电流条件是否改以该列为准 | 涉及 RT 条件展示/检索归一化，P2b 前确认 |
| **RT 闭环必需确认** | `Q8` | L4（RT-LVM）的 `1st R_H` 是否即 `Rxx`，并指定一对同器件 RT-DAT / RT-LVM 做真实等价核对 | 决定真实数据跨格式等价能否成立，P2b 真实验证前确认 |
| **可暂缓（不阻塞 P2）** | `Q3`, `Q5`, `Q6b`, `Q6c`, `Q9`, `Q10`, `Q11`, `Q12` | 分别对应 3ω（P5）、IV（P6）、AHE（P3）、XY（P4）、异常归类与复杂更正 UI | 各自所属阶段前再集中确认 |

---

## 7. D-AC2：可配置性与失败验收矩阵

### 7.1 新增/复用可配置性场景

1. **同格式新布局**：现有 `PPMSDATLoader` / `ZurichLVMLoader` 可解析的新列名/新顺序变体，**仅在 `measurement_mappings.json` 新增一条 Profile** 即可完成标准化与 RT 分析，无需修改 Swift。
2. **未来新格式（合成 CSV）**：以合成 CSV 夹具证明扩展性边界——新增一个只负责忠实读取的 `CSVLoader`（及 Adapter 注册）+ 一条 `MappingProfile`，**Workbench 分析代码、Catalog、Resolver、Plot 校验零改动**即可消费。

### 7.2 失败与安全拒绝验收矩阵

| 用例 | 触发条件 | 预期行为 |
|---|---|---|
| 唯一匹配 | 恰好 1 条 Profile 满足条件且校验通过 | 自动标准化并落盘 `v2` Dataset |
| 零匹配 | 无 Profile 满足 `applicability` | `not_standardized(mapping_missing)`；保留 Source |
| 多匹配冲突 | >= 2 条 Profile 同时满足 | `not_standardized(mapping_conflict)`；不打分、不猜 |
| 未知/未声明列 | 出现 Profile 未分配且非允许辅助列的数据列 | `not_standardized(undeclared_columns)`；未知不伪装为已知 |
| 错误单位/谐波/口径 | Profile 单位族不兼容、或 `rxx` 配 `transverse`、或必要 `current`/`voltage` 列（`required: true` 或被 `requiredSignals`/`consistencyChecks` 引用）缺 `amplitudeBasis` | 加载/校验阶段即拒绝（`mapping_invalid`）；可选辅助列缺 `amplitudeBasis` 则在被分析查询时由 `missingAmplitudeBasis` 拒绝 |
| 无确认通道 | `channelScoped` Profile 但 `effectiveChannels == nil` / 空 | `not_standardized(channel_unconfirmed)` |
| 参考桥误替换（Q6d 模式） | `ch3` 全空、`ch1` 有参考样品数据 | 报错 `missing_required_signal(ch3)`，**严禁**用 `ch1` 替补或生成部分 Dataset |
| 有效零值 | 温度/磁场/电阻列含 `0.0` | 视为有效数值正常通过 |
| 必要信号全缺 / 全 NaN | 选中通道存在列名但数值全为 `NaN` | `not_standardized(missing_required_signal)` |
| 部分缺行 | 某几行出现 `NaN` | 按 Profile 显式策略处理（保留诊断或全部有效行为 0 时拒绝），不静默填零 |
| #257 `unsupported_layout` | LVM 丢行、21 列未配置、混合宽度截断 | `not_standardized(unsupported_layout)`，保留诊断 |

---

## 8. D-AC3：持久化、并发修订与安全验收

| 验收项 | 预期验证断言 |
|---|---|
| Schema 与版本（#260） | 数据库 2→3→4、3→4 均须可验证；`measurement_table_v1` `codecVersion = 2` 正确读写 `mappingProvenance` 与 `semantics`；旧 `codecVersion = 1` 可读且 `isSemanticallyMapped == false` |
| 同操作重放（K4） | 同一 `operationID` + 同一 `requestHash` 返回原结果；改规则后用同一 `operationID` 重放报 `operationRequestMismatch` |
| 失败后新操作重试 | `mapping_missing` 修复配置后用新 `operationID` 重试成功；旧 `operationID` 的 pending followup 不重复执行 |
| 规则本修改不重解释历史 | 修改 `measurement_mappings.json` 后，已有 Dataset 的 `columns.json`、`values.bin` 与读取结果不变；已标准化的 Source 再调 `standardizeSource` 被拒绝 |
| 统一更正前锁定（#260） | Storage V2 中 Codec v1/v2 已生成 Dataset 的科研补录/修改均被服务拒绝，UI 明确提示，原数据与依赖不变；Source-only 补录及 V1 Library 日常行为保持。 |
| 同信号显式更正（P2a-2） | `correctSourceAndReviseDataset` 递增 `revision`（同 `datasetID`），关联 `Live Plot` 标 `stale`，`Snapshot` 与人工 `Sample Result` 不变 |
| 并发旧提交拒绝（现有 revise 回归 + P2a-2） | 传入过期 `expectedRevision` 的 `reviseDataset` 报 `staleRevision` 并中止；新更正入口晚到提交同样拒绝。 |
| 更正请求重放与故障恢复（P2a-2） | 同操作同请求回执、异请求拒绝；staging/publish/commit 各故障点恢复后，上下文、审计、Dataset revision、outcome 和依赖必须原子一致。 |
| 归属与删除保护 | 永久删除 Sample 时历史归属仍正确隔离；单器件 LVM 的 `file` 通道在无有效 Sample 归属时被 Plot/Resolver 拒绝 |
| 失败不破坏旧 Dataset | 已有正式 Dataset 时新转换失败，原 Dataset、`standardization_outcome = standardized` 与 Live 状态完整保留 |

---

## 9. D-AC4：独立实施拆分与回归计划

2026-12-04 已确认按 **P2a 首次标准化（#260）→ P2a-2 安全更正（后续独立 PR）→ P2b RT** 交付。保留全部最终验收要求，按能力独立验收，不在 #260 实施更正联合事务，不在 P2a-2 验收前启用生产 Mapping：

### 阶段拆分

1. **P2a 首次标准化（#260）：公共语义、Mapping 基础与更正前锁定**
   - 预计改动模块：`PhysicalQuantityID`/`Registry`/`UnitTag`、`MeasurementColumnSemantics`（含 `HarmonicSpec`）、`StandardizedTableDataset`/`MeasurementTableCodec`（`v2` + `v1` 严格隔离解码）、`RuleLoader`/`MappingBook`、`MappingSelector`、`LibraryAssetDatabase`（`schemaVersion` `"3" -> "4"`）、`LibraryAssetService+Standardize`/`SourceIngest`/`Plot`/`MeasurementCatalog`/`MeasurementInputResolver`；现有 `Revise` 保持回归。
   - 独立验收：全部用**合成夹具**跑通 D-AC2 与 D-AC3 首次标准化、读写、幂等、统一锁定与回归部分（含合成 CSV 仅配置接入用例），以及新入库 LVM 通过 `file` 通道保存正式 Plot。显式更正联合事务验收留 P2a-2。
   - 主要风险：公共契约一次定错会波及后续 P3–P6，因此 P2a 必须先用合成端到端用例锁死语义查询接口与 `requestHash` 边界。

2. **P2a-2：安全显式更正（独立 PR）**
   - 复用现有 revision、staging/recovery 机制，实现 §5.2 的上下文与 Dataset 联合提交、请求重放绑定、过期保护及故障恢复；补齐适用的安全修改入口，不为过渡期另建一套补录逻辑。
   - 验收 D-AC3 剩余显式更正矩阵及 #260 回归。该阶段完成前不启用任何真实 Workflow 的新 Mapping 路线。

3. **P2b：RT DAT/LVM 接入与正式 Plot 闭环**
   - 前置依赖：P2a 首次标准化与 P2a-2 安全更正已独立验收并合并；按 §0.2 和 P2b 合同核实必要 RT 科研事实后才启用真实 RT Profile。合成验证不代替真实科研事实确认。
   - 本轮顺序：§0.3 最小配置复用与等价验证 → 实际 RT Mapping → RT 消费者闭环；不提前配置其他实验。
   - 预计改动模块：Mapping Book 加载/展开/校验、RT 默认 Mapping Profiles（`measurement_mappings.json`）、`AnalyzeRTWorkflowUseCase`（切到 `ResolvedMeasurement` 语义取列）、Inbox/Library 最小人工选择与诊断 UI（遵循 `specs/04_UI_RULES.md`）、RT 正式 Plot 保存集成。
   - 独立验收：D-AC1 合成 RT-DAT/LVM 等价闭环；按 §0.2 核验必要证据后在隔离副本上核对真实 RT-DAT 与 RT-LVM；真实配对不可得时明确披露。

### 回归与隔离 GUI 验收（实施阶段要求）

- **回归范围**：V1 全部既有行为（RT/AHE/XY/3ω/IV）、V2 既有 AFM/AHE/Growth/Sample 归属/删除恢复（唯一明确接受的开发期差异为已有 Dataset 科研补录暂禁）；确保既有 `WP2StandardizationTests`、`Task11P1ParserFidelityTests` 等不降低原 AC-W56-1–3 要求。
- **隔离 GUI 验收**：使用 `spinlab-gui-validation`（Cua Driver CLI + 隔离合成夹具）按阶段验证：#260 的暂禁/失败提示与现有功能回归，P2a-2 的显式更正入口及保护，P2b 的 Inbox Mapping 失败原因、RT 选图与正式 Plot 保存，不碰真实库与 `/Applications/SpinLab.app`。

---

## 10. 独立设计审查记录

- **方式**：只读 fresh-context 子代理（`research`），对照 `brief-11-p2-measurement-semantics.md`、`specs/03_DATA_MODEL.md`、`design-11 §4.4` 与当前 HEAD（`113418bd`）源码逐项核验，不编辑、不提交。
- **第 1 轮（`NEEDS_REVISION`）**：提出 4 项 P1（`MeasurementCatalog` 纯 SQLite 与 `deviceScope` 落盘、`LibraryAssetDatabase` `schemaVersion` 3→4 与 `standardizeSource`/`correctSourceAndReviseDataset` 同步、`.fallback`/`[]` 在 `amendSourceContext` 的处理、`LoadedMeasurement`/`MeasurementColumn` 边界与 `knownAuxiliary` 白名单）、3 项 P2（`AFMIBWStandardizationAdapter` 隔离、`amplitudeBasis` 校验时机、`coordinator_followup` 重试对齐 `settleFollowups`）及 2 项 P3 命名核对。已全部采纳并修订。
- **第 2 轮（`PASS`）**：复核上述全部 P1/P2/P3 均已解决且无新阻塞项。
- **第 3 轮（`PASS`，达到上限）**：纳入用户补充审查的四项收口要求（按 Workflow 渐进启用、原始/标准单位接口隔离防二次换算、Dataset 生成后锁定 `amendSourceContext` 与 `.fallback` 排除及快照绑定重试、`rxx`/`rxy` + `HarmonicSpec` 统一表达与 LVM `rawLabel == nil` 对齐）后复审通过，无新阻塞项。

