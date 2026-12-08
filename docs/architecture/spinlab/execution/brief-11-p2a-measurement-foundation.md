# Task 11 P2a — 公共测量语义与映射基础（实施）

## 任务、合同和授权范围

基线 main `c71474236d8913d2ac8d81605e9fa8a0891f365a`（v6.15.1；#255 Audit、#257 Parser、#259 Design 均已合并）。执行 [已批准的 P2 设计](design-11-p2-measurement-semantics.md) §2–§5、§7–§9 P2a，继承 [P2 brief](brief-11-p2-measurement-semantics.md)、[Task 11 §4.4](design-11-v2-migration-readiness.md)、[03_DATA_MODEL](../../../../specs/03_DATA_MODEL.md)、[执行包 README](README.md)、WP1–WP4、[P1 Parser 合同](brief-11-parser-fidelity.md)、AGENTS 与 Deliver。以当前代码核实实现细节，不重开架构选型。

本轮授权实施 P2a 公共底座，以隔离合成数据完成首次标准化端到端验证。**生产 Mapping 启用集合保持为空**；仅通过测试/隔离夹具走新语义路径。P2b 才确认并启用真实 RT Profile、接入 RT Workbench 和最小人工选择/诊断界面；AHE、XY、3ω、IV 另行实施。首版必须可以配置复用 Mapping，而非把合成 Profile 硬编码进 Swift。

### 2026-12-04 范围收口（本决策来自 Jack）

- 真实 Library 仍使用 V1；接受开发期 Storage V2 中已生成 Dataset 后的科研信息补录暂时不可用，不为短期过渡增加 Codec v1/v2 分流补录逻辑。**统一保护已生成 Dataset（无论 Codec v1/v2）**，拒绝绕过 revision 的科研语义、工作流、通道或影响科研解释的条件修改/补录，向用户明确说明暂不可更正；Source-only 仍可补录未知/推断项。V1 Library 日常使用不变，不删除/改写既有数据，也不取消与科研语义无关的功能。
- 采纳 Worker 的风险拆分建议：#260 只做首次标准化、持久化、读取、正式 Plot、幂等与锁定保护；原合同中的 `correctSourceAndReviseDataset` 联合事务、显式更正、重放绑定与故障恢复，移至 **P2a 安全更正后续 PR（暂称 P2a-2，另行开 PR）**。本轮不提前实现该机制或假装已有可用更正入口。原更正验收全部保留在后续阶段，不降低最终安全合同；该机制通过独立验收且相应可用修改入口具备后，才允许启用真实 Workflow 的新 Mapping 路线并进入 P2b。
- 除上述明确接受的临时 V2 补录限制外，其余既有功能回归要求不变。按最新 main 同步实施分支并复核相关接口/版本（开工评估时 main 已到 `c5bf65d1` / v6.18.0）；不覆盖其他 PR 的成果，不把本 brief 的历史起点当作当前合并基线。

## 实施范围

### A. Measurement Dictionary 与语义 Dataset

- 扩展现有 PhysicalQuantityID / Registry / UnitTag，保留已发布标识和 canonical unit；统一新 Mapping 使用 rxx/rxy + role + HarmonicSpec，历史 resistance1omega/resistance3omega 仅保留兼容。严格校验数量、方向、分量、谐波、幅值口径及 measured/setpoint/instrumentComputed 的合法组合。不因 RT/PPMS 测量模式默认 dc；HarmonicSpec 明确区分 dc、order(Int)、unknown（事实未确认）和 unspecified（不适用）；谐波未知不是直流，必要信号若依赖该语义则拒绝转换/消费，也不把 1st/2nd 解调器序号当谐波。未确认的必要语义不得供分析使用。峰值/RMS 不自动换算。
- 保持 Parser 的 LoadedMeasurement / MeasurementColumn 为原始接口，#257 的布局诊断、列名和原始 Source 不变。标准化接口独立持有实际数值、对应单位、已确认语义、源列及源单位证据。
- 保留 format = measurement_table_v1，Codec v1/v2 严格隔离；v1 读取既有原始单位数值，v2 只存一份真实单位一致的数值，并持久化 Mapping 快照/哈希、有效上下文快照及溯源。旧消费者不能误读 v2 或二次单位换算；新语义查询不能把 v1 当已映射。新旧读取分流与既有 RSM/AFM 的行为保持兼容。

### B. Mapping Book、Selector、Standardizer

- 通过现有 Rules Book / RuleLoader 接入单一 measurement_mappings.json，支持完整扁平 Profile 的新增、修改、重载、版本和内容校验。按已批准 schema 复用命名分词，处理布局签名、列键/原列名/源索引、通道模板、必要信号及显式辅助列白名单；LVM 用实际列索引与 rawMetadata.declaredColumnNames 对齐，不能假设 rawLabel 非空或 21 个声明就是 21 列数据。无继承、组合、评分、通用表达式引擎或 AI 运行依赖。
- Selector 唯一适用才自动选择；零/多匹配、兼容性错误、配置损坏、必要事实缺失、未声明非白名单列、#257 不支持的结构，均有明确类型化失败原因并保留 Source。人工指定 Profile 通过同一适用性与合法性校验；本轮提供必要底层接口，界面留 P2b。
- Standardizer 单次读取、映射、单位/结构规范和校验后才提交正式 Dataset。不做 V/I、电流峰值/RMS推导、拟合、背景扣除等分析；必要通道/信号缺失或无有效数据，整次转换失败，不创建部分 Dataset、不替换参考桥、不补值，真实零值有效。部分缺行按明确策略保留缺失及行对齐或拒绝，不能静默产生错误配对。配置一致性校验仅按已确认规则执行，不从幅值猜测科研含义。
- 通过明确 Workflow 启用边界接入现有标准化入口；P2a 生产功能不启用新 Mapping，合成测试启用新路线并证明失败后绝不回退旧 v1/位置解析。Mapping Book 缺失/损坏不能影响未启用工作流、非表格资产、FilenameRuleSet 或 MR Source-only。尚未迁入的消费者维持既有行为，唯一临时例外是本轮已明确接受的 Storage V2 已有 Dataset 科研信息补录锁定。

### C. 归属、首次持久化与更正前锁定

- 延续 Source 唯一 Sample 归属；PPMS 仅在已确认桥通道取列，LVM 单器件 file 虚拟通道须由持久化已确认 deviceScope、有效归属与无冲突通道共同派生。沿用 §4.1 SQLite 索引和共享派生函数，Catalog 保持批量 SQLite 查询，无逐文件 I/O；Resolver、Catalog、Plot 校验一致。公共扫描轴与样品信号分开，不把未确认通道或参考桥变成可消费信号。
- 实现源无关语义查询 requireUniqueColumn / matchingColumns，按物理量及必要 role、harmonic、component、channel 查询，零/多匹配明确拒绝，未知辅助列不可查询为已知。测试通道归属隔离与真正单器件输入的正式 Plot 保存。
- 复用 standardizeSource、asset_operations、standardization_outcome、MeasurementTableCodec 和现有写入/恢复边界；按设计增量升级开发/测试 V2 数据库 schema 3→4，保留现有 2→3 升级链并验证 2→3→4 和 3→4，支持旧 codec 与历史操作载荷的兼容读取，不迁移真实 Library。映射实际内容及有效上下文参与幂等绑定，.fallback 不作为已确认科研事实，绑定包括生效通道。区分同操作的重放/恢复（使用已绑定请求与快照，不重新选择当前规则）和显式改变请求（同 operationID 拒绝，新 operationID 走新请求）。失败修复后新操作重试，旧 followup 不重复触发。已标准化 Source 不因换配置/adapter 而产生重复 Dataset 或被误标为新结果。
- **本轮仅实现更正前锁定。** Source-only 可正常补录未知/推断项；Storage V2 中存在 Dataset 时，科研语义修改或补录不得绕开正式更正（不按 codecVersion 区分）。在权威服务入口检查，UI 不能继续显示为可成功补录，应明确提示此开发阶段暂不支持；保持失败前后 SourceContext、Dataset/revision、依赖和结果不变。对已有 Dataset 的不同映射或上下文重新标准化明确拒绝，不另建 Dataset，不以删除重入规避保护；核查删除/恢复及现有 reviseDataset 调用，不允许借临时状态或旧入口绕过锁定，也不破坏既有非科研更正事务。
- **后续 P2a-2（不属于 #260 实现与通过条件，属于真实启用前硬性依赖）**：按设计 §5.2 实现 correctSourceAndReviseDataset，复用 reviseDataset 的 staging/recovery/expectedRevision，在同一正式提交事务同步上下文、更正审计、Dataset revision、standardization_outcome 与 Live 过期；保留 Snapshot 和人工 Sample Result。更正操作须持久绑定请求内容（含目标、起始 revision、实际上下文与映射内容），同 operationID 同请求重放原回执、异请求明确拒绝，晚到旧提交拒绝；验证失败、中断、恢复和重放的原子性。超出合同的独立信号拆并或 Sample 归属变更拒绝。设计完整更正验收不删除，后续 PR 独立实施验证；不建设临时补录兼容分支或复杂更正 UI。

## 验收（全部使用隔离合成数据）

| ID | 必验 |
|---|---|
| AC1 标准语言与 Codec | 真实单位转换（含 Oe→T 非 1:1 数值用例）、正交语义合法性、unknown vs unspecified vs dc vs order、原单位溯源、v1/v2 隔离、拒绝二次换算；保存并重开后语义/数值一致，旧数据可读。 |
| AC2 配置与转换 | 通过配置文件新增/重载完整 Profile，无需改 Swift；同格式新布局及测试专用合成 CSV loader/adapter+配置走相同公共入口和语义消费者。跑通设计 §7 全部失败矩阵，包括损坏书、未启用 Workflow 不受影响、唯一/零/多匹配、缺必要信号、参考桥、真实零、部分缺行、未知辅助列、超宽/截断。 |
| AC3 合成 DAT/LVM 闭环 | 经真实 DAT/LVM Parser（非直接构造最终 Dataset 绕过入口）→ Selector → Standardizer → 正式持久化 → Catalog/Resolver → 同一个测试语义消费函数。证明温度/电阻等价输入（配置仅合成假设）、PPMS 已确认桥 vs LVM file；新入库 LVM 能通过正式 Plot 保存及重读。无需在本轮切换实际 RT Workbench。 |
| AC4 首次标准化与锁定 | 设计 §8 中首次标准化部分：schema 2→3→4 / 3→4 与 codec 兼容、规则变更、绑定快照与重放、异请求拒绝、失败后新操作重试/旧 followup、阻断重复 Dataset、Source-only 补录；已生成 Dataset 的科研信息补录/修改在 Codec v1/v2 均明确拒绝（包括原 Fill in missing info… 入口），不更动 SourceContext、revision、Live/Snapshot/人工 Result。首次提交的 staging/publish/commit 故障恢复、删除恢复、归属与现有事务安全回归。更正联合事务、成功 revision 递增、显式更正的故障恢复及新更正入口验收转 P2a-2；本 PR 不宣称通过。 |
| AC5 回归交付 | V1 既有 RT/AHE/XY/3ω/IV、V2 未启用表格/AFM/AHE/RSM/现有 Sample/Growth/删除恢复正常（仅接受已生成 Dataset 科研信息补录暂禁这项明确差异），MR Source-only、#257 保真防护保留。先定向测试，后全量测试与规范检查。用户可见的暂禁提示须用隔离 GUI 验证；必要的现有入口状态/错误反馈属于本轮，不新增更正或 RT 工作界面，不把 P2b GUI 验收提前宣称完成。按 AGENTS/Deliver 完成版本选择、构建与交付证据。 |

## 禁止扩大范围

不启用真实 RT Mapping，不提前决定 Q2a/Q2b/Q6a/Q7/Q8 或其他实际接线/科研事实；不将合成数据等价当作真实实验验证。Q1 顺序修复留后续 XY 阶段处理；Q4 双组数据暂不用于定量结果，Q6d 缺横向通道不补。无生产 CSV 注册、实际 Rules Book/真实 Library 写入、真实数据迁移、历史清洗、旧科学算法改动、显式安全更正联合事务（P2a-2）、复杂配置/更正 GUI、自动化新业务、WP7/0/8/9、Result 重构或手机项目改动。不勾选整个 Task 11。版本按实际代码改动及最新 main 由 Worker 按 AGENTS 决定；major 必须另行授权。保留设计未验证项，技术取舍和回归差异如实披露。

## 交付

按 Deliver 完成实现、必要独立审查与验收报告；给出准确 HEAD、测试数/关键断言、配置新增复用步骤、操作/故障恢复测试证据、版本及 build/check_required_actions 的准确结果、未验证项/待决项。真实库、真实规则、样品名不得上传。不因使用测试夹具而降低公共合同；不得把未实现的 P2a-2 或 P2b–P6 功能算作 #260 交付。保持 Draft 等待验收，不自行 Ready/merge，不自动进入 P2a-2 或 P2b；真实 Mapping 启用仍以 P2a-2 通过为前置。
