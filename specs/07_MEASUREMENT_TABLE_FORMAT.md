# 标准表格格式 `measurement_table_v1`

Status: active. 表格类测量（PPMS DAT、锁相 LVM、CSV 等）标准化后的 Dataset 存储格式的唯一权威。数据模型原则（K5 Source/Dataset、K7 原始文件不改写、K12 不知道就留空）见 [03_DATA_MODEL.md](03_DATA_MODEL.md)；本页只定义格式本身。

**核心约定：标准格式不随文件格式变化。** 新的仪器文件格式只新增**适配器**（读文件）和**映射**（Mapping Book 里的 Profile，说明各列的物理含义），把结果写成本页的格式；不为某种文件改标准格式。格式本身要变，必须按下文「版本规则」升版本。

## 1. 一个 Dataset 由什么组成

- `format = "measurement_table_v1"`。这个名字和下面的文件名永久不变。
- 两个文件：`columns.json`（结构与语义）和 `values.bin`（数值）。
- 每个 Dataset 恰有一个 Source（K5）。一个 Source 可以按固定测试条件切成多个 Dataset（K7；表格的切分已实现：Mapping Profile 的 `sliceBy`），每个 Dataset 是同一 Source 中连续的一段行，保持原始行序，切分依据的列必须是数值列并保留在 Dataset 中，使每段的条件能从它自己的数值读出；连续扫描轴（磁场、温度扫描）和同一次测量的多个通道不拆开。切分身份（这个 Dataset 是哪一段）记在资产库的 Dataset—Source 关系上，不写进本格式。
- 测量上下文（Inbox 确认的工作流、条件、通道）不属于 Dataset 本体；codec 2 只保存一份**标准化当时生效的快照**用于追溯（见 §4）。

## 2. `values.bin`

- 列主序：第 1 列全部行，接着第 2 列全部行……列的顺序与 `columns.json` 的 `columns` 一致。
- 每个值是 IEEE 754 Float64，小端序。NaN、±0、±∞ 的位模式原样保存；缺值就是 NaN，不补值、不删行。
- 文件长度必须正好是 `列数 × rowCount × 8` 字节，否则读取失败。

## 3. `columns.json`

顶层字段：

| 字段 | codec 1 | codec 2 | 含义 |
|---|---|---|---|
| `codecVersion` | `1` | `2` | 见 §5 |
| `loaderFormat` | ✓ | ✓ | 读文件的适配器族：`zurichLVM`、`ppmsDAT`、`rsmText`、`delimitedText` |
| `rowCount` | ✓ | ✓ | 行数（≥ 0） |
| `columns` | ✓ | ✓ | 每列一项，顺序即原文件列序；未映射的列也保留。（已实现：`delimitedText` 读取器）无法用数值表示的纯文字列（如状态文字）只保存在 Source 中，由诊断列出；真/假列存为 1/0，单位 `raw("boolean")` |
| `diagnostics` | ✓ | ✓ | 读取与标准化诊断：`code`、`message`，可选 `columnKey`、`rowIndex`（本 Dataset 内的行号，从 0 开始）；切分后的 Dataset 只带属于自己那段行的诊断与全文件诊断 |
| `rawMetadata` | ✓（可空） | ✓（可空） | 原文件事实：`rawHeaderText`、`firstColumnHeaderName`、`declaredColumnNames`、`detectedDataColumnCount`、`hasTableauMarker`、`extra`（字符串字典） |
| `mappingProvenance` | — | ✓ | 用了哪条映射，见 §4 |
| `effectiveContextSnapshot` | — | ✓ | 当时生效的测量上下文快照，见 §4 |

每一列：

| 字段 | codec 1 | codec 2 | 含义 |
|---|---|---|---|
| `stableSourceKey` | ✓ | ✓ | 原文件中稳定的列键 |
| `sourceColumnIndex` | ✓ | ✓ | 原文件列号（从 0 开始） |
| `rawLabel` | ✓（可空） | ✓（可空） | 原列名 |
| `unit` | ✓ | ✓ | **`values.bin` 中这一列数值的实际单位**。codec 2 的已映射列必须是规范单位 |
| `sourceUnit` | — | ✓（可空） | 原文件单位，仅供追溯；数值只存一份 |
| `physicalQuantityID` | ✓（可空） | ✓（可空） | 物理量标识；codec 2 中等于 `semantics.quantity` |
| `instrumentChannelLabel` | ✓（可空） | ✓（可空） | 仪器上的通道名（如 `Bridge 1`） |
| `semantics` | — | ✓（可空） | 列的科研含义；`null` = 忠实保留但未映射，分析不得读取 |

派生列（Mapping Profile 的 `derivedColumns`，如 3ω LVM 的激励电流）不在原文件中：`stableSourceKey` 为 `derivedN`，`sourceColumnIndex` 排在原文件各列之后。

单位 `unit` / `sourceUnit` 写作 `{"kind", "value"}`：

| `kind` | `value` 取值 | 规范单位 |
|---|---|---|
| `magneticField` | `oersted`、`tesla`、`millitesla` | `tesla` |
| `temperature` | `kelvin`、`celsius` | `kelvin` |
| `current` | `ampere`、`milliampere`、`microampere` | `milliampere` |
| `resistance` | `ohm`、`kiloohm`、`milliohm` | `ohm` |
| `voltage` | `volt`、`millivolt`、`microvolt`、`nanovolt` | `volt` |
| `angle` | `degree`、`radian` | `degree` |
| `frequency` | `hertz`、`kilohertz` | `hertz` |
| `raw` | 文件里原样的单位文字 | — |
| `undeclared` | 无 `value` | — |

单位的含义与换算由全局单位表给出（[01_PRODUCT_RULES.md](01_PRODUCT_RULES.md) 的 Units）；本表只规定格式里可以存哪些取值。

codec 1 只出现 `magneticField`、`temperature`、`current`、`raw`、`undeclared`。

### 3.1 `semantics`（codec 2）

| 字段 | 取值 | 说明 |
|---|---|---|
| `quantity` | `PhysicalQuantityID` 的取值，如 `field`、`temperature`、`deviceAngle`、`current`、`voltage`、`rxx`、`rxy`、`frequency` | 物理量 |
| `role` | `sweepAxis`、`longitudinal`、`transverse`、`reference`、`excitation`、`frequency`、`auxiliary`，或省略 | 信号角色；固定条件列（如设定温度）不写角色 |
| `harmonic` | `{"kind":"dc"}`、`{"kind":"order","order":n}`（n ≥ 1）、`{"kind":"unknown"}`、`{"kind":"unspecified"}` | 直流、锁相倍频、事实未确认、不适用四者不同；`unknown` 永远不当作直流 |
| `component` | `x`、`y`、`r`、`theta`，或省略 | 锁相分量；`theta` 是相位，单位族为角度 |
| `amplitudeBasis` | `rms`、`peak`、`dc`，或省略 | 振幅口径；标准化不做峰值 ↔ 有效值换算，分析需要时显式换算 |
| `valueOrigin` | `measured`、`setpoint`、`instrumentComputed` | 实测、设定值、仪器程序算出的量 |
| `channelSlot` | `file` 或 `chN`（N ≥ 1） | 归属槽位：`file` = 公共轴或单器件文件的信号；`chN` = PPMS 第 N 个桥 |

合法组合（读写都校验，不合法即拒绝）：`rxx` 只能是 `longitudinal`，`rxy` 只能是 `transverse`；`longitudinal`/`transverse` 只用于电阻、电压、电流；电阻、电压、电流必须写 `dc`、`order` 或 `unknown`，其他量必须是 `unspecified`；直流没有锁相分量；电流、电压的振幅口径与倍频一致（倍频不能是 `dc` 口径，直流只能是 `dc` 口径）；电阻不是设定值；历史标识 `resistance1omega` / `resistance3omega` 和倒空间坐标、`Hc` 不能作为映射列。已映射列的 `unit` 必须是其单位族的规范单位。

## 4. 映射来源与上下文快照（codec 2）

- `mappingProvenance`：`profileID`、`profileVersion`、`profileContentHash`、`profileSnapshotJSON`（当时 Profile 的完整内容）、`contextDigest`、`appliedAt`。之后修改 Mapping Book 不会重新解释已有 Dataset。
- `effectiveContextSnapshot`：`workflowID`、`conditions`（条件名 → `{value, origin}`，`origin` 为 `rule`、`manual`、`fallback`、`unknown`）、`effectiveChannels`（`{id, role?}` 列表，可空）、`deviceScope`（`channelScoped` 或 `singleDevice`）。

## 5. 版本规则

- `codecVersion` 是格式版本。当前：**1** = 忠实读取、未映射（只读兼容的旧表格，原单位）；**2** = 已映射、规范单位、带语义。程序按版本分别读取，codec 2 不能经旧的原单位接口读取。
- **必须升版本的变化**：文件名、字段名、字段类型、必填/可空、数值编码、单位或词表中已有取值的含义、合法组合规则的放宽或收紧。升版本时旧版本的读取保持可用，已存 Dataset 不改写。
- **不升版本的变化**：词表中新增取值（新物理量、新单位、新 `loaderFormat`、新诊断代码），已有取值的含义与编码不变。读取遇到不认识的取值会拒绝，所以用了新取值的 Dataset 旧版 App 读不了；这是有意的（V2 库只用当前版本 App，见 03「使用上的前提」）。已存的取值永不改名、不删除。
- **新文件格式**：只加适配器（新的 `loaderFormat` 取值属于词表新增）和映射 Profile，标准格式不变。

## 6. 机器检查

`Tests/SpinLabAppTests/Assets/MeasurementTableFormatFreezeTests.swift` 对每个在写的 codec 版本，用固定样例编码，与仓库内记录 `Tests/SpinLabAppTests/TestData/MeasurementTableFormat/codec-<N>/` 逐字段比对（JSON 按数据比较，`values.bin` 按字节比较），并确认每份记录仍能读取、读后再编码不变。`vocabulary.json` 记录格式中出现的全部枚举字符串（loaderFormat、物理量、单位、角色、分量、口径、来源、倍频种类、器件范围、条件来源）：代码里的取值必须都已记录，已记录的取值必须仍能读取。已有版本的记录永不改写，词表只增不减；升版本时只新增一份记录。在哪里跑：上述测试在本地全量（`./scripts/run_full_tests.sh`）里跑；GitHub 的 Controls Contract Guard 跑「Table format records are never rewritten」（`scripts/check_table_format_record.py`，与父提交比较）。
