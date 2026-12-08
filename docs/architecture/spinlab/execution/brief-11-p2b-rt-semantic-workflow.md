# Task 11 P2b — RT 真实测量语义、Mapping 与 Workbench 接入（实施）

## 1. 授权、基线、范围

**本决策来自 Jack（2026-12-05）：** #260 与 #272 已验收合并，直接启动 P2b；RT 实验约定见下。能够由原始数据只读审计、采集程序、仪器手册或配置记录可靠确定的事实由 Worker 核实并留证，不再逐项询问 Jack；只有无法客观确定且确实影响科研结论/产品边界的事项再提出最小决策。不得以数值量级猜测接线、谐波或运行时单位。

基线 main `581517a84977d26b42772d828f843c8958657657`（v6.20.0，包含 #272 merge `044c2a47`、#260 merge `be6a5cab`、#278 测试审计）。沿用 [P2 设计](design-11-p2-measurement-semantics.md) §0.2–0.3、§3–9、[测量语义审计](audit-11-measurement-semantics.md) A2、[P2a](brief-11-p2a-measurement-foundation.md)、[P2a-2](brief-11-p2a2-dataset-correction.md)、[Task 11](design-11-v2-migration-readiness.md)、[03_DATA_MODEL](../../../../specs/03_DATA_MODEL.md)、AGENTS、Testing Strategy、Deliver。以最新 main 实际源码为准；#279 测试清理与 #263 附件设计独立，不重复或扩大其范围。

目标：完成首个真实 Workflow（RT）的 V2 标准化→Catalog/Resolver→Workbench 同语义分析→正式 Plot 闭环，证明 DAT 与 LVM 不再要求消费者了解来源格式。保持 V1 真实 Library 日常行为和旧包兼容。允许在本轮证据与验收充分时只启用 RT 的生产 V2 Mapping 路线；不授权真实 Library 迁移、真实 Rules Book 写入、历史数据改写或正式切换。

## 2. 已决定的科研约定与证据边界

| 项 | 状态与规则 |
|---|---|
| Q2a | Jack 确认 LVM `Temp` 源单位 K、`Position` 源单位 deg。Field 是 Oe 或 T，尚未确认；Worker 依据只读数据实际扫场范围（与明确已知的仪器/实验范围或记录对照）核实。现代码按 Oe 和数值量级相容只为辅助证据。Field 不阻塞 Temp 扫描 RT；不足以确定时保持未确认，不为后续工作流预先启用映射，不做运行时量级猜测。 |
| Q2b | Jack 确认 LVM 文件名 `Iac` 按 peak 保存，锁相 X/Y 为 RMS V。#255 A2：781 个可判别文件均满足 col9 = col1/(I/√2)，136 个不可判别；这证明采集程序计算口径，不是独立电流校准。保留电流 peak 与电压 rms 属性；未来分析计算才做振幅口径转换，Standardizer 只做单位/结构规范化，不重新计算 R_H、不自动除 √2。核实实际文件名单位（A/mA 等）和规则解析的换算，不把 mA 数字当 A。非 RT 的 Current 扫描列及新版 CSV 不在本轮自动启用。 |
| Q6a | Jack 确认 RT 都是 Rxx；DAT 中目标 Sample 的 Bridge N 电阻为纵向 Rxx，依据已确认的 Sample–Channel 关联，`chN_<样品>` 等命名只通过现有确认规则路由；核实 `CN_` 实际 RT 使用和等价命名，未证实不新增别名。禁止从其他桥代填；同文件多 Sample 分别绑定有效通道。 |
| Q7 | Worker 查 PPMS MultiVu 对应 Resistivity/AC 测量模块的官方手册、设置、原始导出及需要时采集记录，核实 Bridge N Excitation (uA) 是 peak、rms 或其他模式（不要按 Zurich 或 RT 名称猜）。#255 已证实 DAT 文件名标称与记录列经常不同；对实际激励采用目标桥的 Excitation 列作为优先证据，文件名标称保留独立 provenance；不同桥或随扫描变化的激励不能合并成一个确定固定条件。未知幅度口径可以保留未确认的非必需电流语义，但不得供需口径的计算/检索使用，不得假装已确认；若 Q7 仍有未解决且影响 RT 必要科研语义的缺口，报告并阻止相应真实 Profile 启用。 |
| Q8 | Jack 确认 RT-LVM 的 `1st R_H` 为 Rxx，RT 未特别标注谐波按 1ω 实验约定（不来自 1st 解调器序号，也不靠幅值推断）。明确相反标记/采集配置与该约定冲突时拒绝自动映射，不把 3w 文件强行归入 1ω RT。DAT RT 亦遵循用户的默认约定；同时核实仪器实际测量模式，不能把存在明确 DC 或其他相反证据的读数标成 1ω。确认 1st X/Y 的 RT 信号角色和必要谐波可用上述约定与证据；2nd 的角色/谐波未知不得因序号推断。Worker 自行寻找同器件 DAT/LVM 对照，无法识别可靠配对就如实披露，不把不同条件/不同扫温的数值相同作为要求，也不虚构真实物理等价。 |

历史审计数量仅为当时证据，不冒充当前文件数量。先在本地只读核实候选布局、通道、条件单位与规则匹配，记录覆盖范围/异常/无法确定；无需重新审计所有非 RT 文件。可以读取本机既有审计报告和原始记录进行核验；真实记录只读，任何派生数据写入隔离测试副本，禁止上传实验文件/真实样品名称/私有路径；公开交付用汇总与匿名合成夹具。证据中区分用户约定、文件自身声明、审计验证与推断；证据不充分时 Source-only 或明确拒绝，不为提高覆盖率降低合同。

## 3. 实施

### A0. 最小配置复用（2026-12-05 决策，先于 RT 实际配置）

**本决策来自 Jack：** 保持 Workflow 纵向交付（RT → AHE → XY → 3ω → IV），但 Mapping 配置组织独立于开发顺序。采纳两轮评估中的共同事实，选择现在实施最小仪器布局复用，而非等到第三条 DAT Profile 再提取；直接纳入 #280，不拆新 PR，不先铺开各实验 Mapping。参考 [第一轮评估](https://github.com/Jiaze-Li/SpinLab/pull/280#issuecomment-7434614972)、[第二轮评估](https://github.com/Jiaze-Li/SpinLab/pull/280#issuecomment-7434737820)。已决定路线，不再做第三轮方案比较。

- 单一 Rules Book 权威：在 `measurement_mappings.json` 中以最小、显式的布局引用复用 PPMS DAT 的已核实列匹配、基础物理量/量纲、源单位、可确定的值来源和辅助列白名单；实验 Profile 只定义扫描轴、Rxx/Rxy、谐波、分量、幅度口径（若依模式变化）、Sample 通道绑定、必要信号与缺测策略等实验含义。基础电阻尚无独立未定角色的 PhysicalQuantityID 时，布局可用现有 resistance 单位族/允许的 rxx/rxy 取值来约束实验绑定，不为分层另造 Dataset 物理量或修改唯一 Dictionary。未确定的事实不进入共享层；列定义仅适用于核实的仪器输出布局/版本，不以文件扩展名代替布局证据。
- 只允许一个明确的布局引用、一次确定性展开；旧完整扁平 Profile 继续有效，可与引用式 Profile 同存。LVM 先保持完整扁平实验配置，不硬造统一 Zurich 仪器层；本轮只注册已核实 RT 的真实 Profile，不加入未确认的 AHE/XY/3ω/IV 或占位 Profile。无需为证明复用而启用另一真实 Workflow；用第二个合成实验 Profile 证明同一 PPMS 布局可在不同实验角色下展开且不互相覆盖。
- 共享定义不允许任意覆盖、继承链、组合 DSL、运行时评分或双重转换；不存在/重复/冲突的引用、禁止的字段覆盖、错误的单位族或列归属必须可诊断地拒绝，展开后仍执行现有完整 Profile 验证及 Selector 适用性/Standardizer 的实际列冲突验证。辅助列允许规则保持显式白名单，不因复用扩大未知列接受范围。
- **关键不变量：** 加载器把声明展开成现有完整 `MeasurementMappingProfile`，下游 Selector、Standardizer、Codec、Dataset、Catalog/Resolver、请求绑定、#272 更正与恢复不需要知道来源是否分层。保持确定性顺序与规范 JSON 编码：语义及实际完整配置相同的扁平/引用写法展开后必须具有相同内容 hash、快照和效果；不得只对引用名计算 hash。布局实际内容变化必须反映到所有受影响展开 Profile 的 hash，并按版本约定记录相应 Profile version 更新；不相关 Profile 的 hash 不变。历史 Dataset 与绑定快照不重新展开，不自动重新解释或更正；继续按原合同处理同 ID 重放、故障恢复和显式更正。旧格式配置继续读；新版配置在旧程序中明确拒绝，给出兼容/部署说明；避免改动持久化 schema、Codec 或事务体系。
- Worker 决定最小字段名、schema 版本管理及实现细节，优先局限于 Mapping Book 解码/展开/校验和针对性测试；如确实需要改动底层权威或安全合同，说明具体阻碍与最小变更，不自行扩大范围。复用已有 Parser 的明确声明与 Dictionary 校验，避免新增同一物理量/单位的第二套权威。
- 落地验收：现有扁平 Profile 和绑定快照回归；同一布局用于两个测试 Profile；扁平/展开等价、hash/快照一致；未知引用、重复/冲突、禁止覆盖、布局不适用、单位矛盾、未知列等负例；共享布局改动影响正确引用者且不改变历史记录，旧请求/中断恢复/更正仍安全。用真实 41 列 PPMS 合成完整表头及已核实变体检查辅助列覆盖，不直接采用旧设计示例（上轮模拟 14/14 个去重 RT 文件被其拒绝，旧示例也仍写 dc）。核对历史通道缺失的明确补录/拒绝路径。不提前把 AHE/XY 的待决角色或谐波写成有效配置。

实施顺序：A0 最小加载层复用并定向验证 → A 的 RT-DAT/LVM 实际证据与配置 → B 的 RT 消费/正式 Plot/人工入口 → AC1–AC6 全部验收。已有科研约定与原合同的所有安全要求不降低；AHE 的后续接入再实际验证复用，XY 前按事实决定是否还需扩展，不预建。

### A. RT Mapping 和生产 Rules Book 接入

- RT-DAT/RT-LVM 的真实 Profile 用 `measurement_mappings.json` 表达，复用 P2a Dictionary、Selector、Standardizer、Codec v2、已确认 context digest 和 P2a-2 更正。只覆盖已核实布局。DAT 读取 `Temperature (K)` 与目标桥 `Bridge N Resistance (Ohms)`；非目标桥为明确的非消费数据，不推断 Resistivity 几何。RT-LVM 以 Temp 首列、实际 11 列及已验证列名签名/索引约束为基础，`1st R_H` 对应 longitudinal rxx 1ω，K/Ω，单器件 `file` 归属必须成立。21 列、异常布局、未知或多 Profile 不猜测；无必要有效值或目标桥缺失拒绝完整 Dataset，零值合法，保留原始 Source 和诊断。具体配置以审计为准。
- 按真实文件定义有证据的辅助列与信号；不能把未知 2nd 谐波、未经证实的激励口径、设定值/实测值区别伪装成确定事实。源单位规范化一次，振幅口径保留。对 LVM 的电流/电压与 R_H 的 √2 数值关系可作为独立只读证据或分析验证；不可利用一致性检查偷偷在 Standardizer 做 peak↔RMS 转换，更不可重算并覆盖已存电阻。条件层需明确 peak/rms 与来源；复用已有结构并在必要处作最小兼容扩展，不把电流字符串或全文件公共列作为新的权威。若现有模型不足，保留原事实并拒绝不安全的消费，记录缺口；不将 RT 以外的大范围条件重构塞入本轮。
- 配置部署沿用既有 Rules Book 唯一权威，提供可审查的 RT 默认 Profile 文件/模板及明确安装、版本、升级、回滚说明；Worker 核实现行 Rules Book 的初始化/配置目录、生产加载路径与校验，在独立 Rules Book 测试中验证真实加载与修改后的生效。不得从缺失/损坏 Book 静默回落旧 parser/硬编码 Profile，不覆写真实用户规则；不建设另一套隐藏规则权威。仅在所有 RT 前置证据及验收满足时将生产 V2 启用集合加入 RT；普通启动不可读测试合成开关。真实外部 Rules Book 配置安装仍需另行授权；说明新代码遇到未部署配置时的明确拒绝行为，保持真实 Storage V1 不变。
- 已有 V2 未映射 RT Dataset 不直接按语义使用、不批量重解释、不删除重入；通过 #272 明确更正到 v2，满足适用 Profile 和上下文的同 ID revision 保护，否则明确提示未映射/不可分析。已映射的失败、更正、重放、删除、恢复遵循 #260/#272。

### B. RT Workbench 和正式 Plot

- 在 `AnalyzeRTWorkflowUseCase` 新增/使用统一 `ResolvedMeasurement` 入口；V2 消费者只按温度 sweepAxis（K）与 longitudinal rxx（Ω，确认的 1ω）及选定 Sample 通道读取，不按 DAT/LVM、原始列号或文件名解析信号；不可回退 legacy Codec。源格式可作为 provenance/展示，不是算法分支。复用现有 RT 排序、曲线、归一化/显示、样品 legend、图控及科学计算；两格式用同一分析路径，保持现有数值算法，不用 R_H 再除电流。V1 保留旧 reader 与结果包兼容。
- 接通现有 V2 Catalog/Resolver、Workbench RT 搜索/选择、正式 Plot 保存与重开；DAT 多通道明确选择，LVM file 虚拟通道按已确认归属，不能因未知通道读取其他样品；输入绑定 Dataset ID/revision/Sample/channel，过期、错误归属、歧义、必要信号缺失明确拒绝。不把临时图、旧 pack 或 V1 path 当正式 V2 Plot 成功。更正后依赖 Live stale，Snapshot/人工 Result 不改。
- 复用 Inbox/Library 现有失败诊断与 #272 更正入口，最小人工选择适用 Profile（有歧义时可显示候选，不允许选择不适用者）、补录已知上下文、重新标准化及安全更正；明确显示 Source 已保存但 Dataset 未生成、原因与下一步；失败不能静默显示成功。遵循 UI Rules，避免全新工作台/复杂 Mapping 编辑器、无关 UI 优化。#272 的 P3 重绘性能建议独立留存，不借此重构 Inbox。

## 4. 验收 AC1–AC6

| ID | 必验 |
|---|---|
| AC1 科研证据与真实配置 | 对 RT-DAT/RT-LVM 布局、角色、单位、谐波、Sample 归属及 Q2a/Q2b/Q6a/Q7/Q8 逐项记证；公开可检查 Profile/Rules Book 部署合同，真实文件覆盖与拒绝原因汇总（不泄露实验数据）。A0 配置复用、旧扁平兼容、完整展开等价与哈希/版本/快照/失败校验全部通过；缺/损坏/冲突/不兼容规则 fail closed；生产仅 RT 且满足前置条件，其他 workflow 与 V1 不变。 |
| AC2 真实 parser 到语义 Dataset | 合成和隔离真实副本覆盖两格式，检查 raw bytes 不变，Source 归属与 Mapping snapshot、canonical 单位、峰值/RMS、列值和诊断；相同科研含义的合成 DAT/LVM 一阶电阻/温度经真实 parser 产生等值结果；多桥/无桥/无效桥、21 列、未知谐波/矛盾证据、0/NaN、单位口径、规则缺失/冲突等负例不生成错误 Dataset。独立核对原始列和现有 V1 结果；差异解释，真实配对不可得则明确限制。 |
| AC3 RT 语义消费者 | V2 DAT/LVM 实际走同一 AnalyzeRTWorkflowUseCase 语义路径，选中正确通道并排序/输出，验证合成等价及实际样本数值与已确认科学含义；旧 v1 Codec/未知/错误归属/过期/多义拒绝，不直接读 Source、按扩展名或原始列号分支。保持 V1 RT 回归。 |
| AC4 正式 Plot 与更正 | 两种格式实际选图、保存正式 V2 Plot、重开核对 Dataset ID/revision/Sample/channel、数值和样式；显式更正测试同 ID 新 revision 及 Live stale/Snapshot/人工 Result 保护；#260/#272 幂等、恢复、归属、删除与读取事实一致性回归。 |
| AC5 可用性及隔离 | 用最终交付 HEAD 的 spinlab-gui-validation 隔离合成库实际做 RT DAT 与 LVM 搜索/选择/分析/正式保存/重开，至少一个 Mapping 失败、一个候选人工选择或安全补录/更正流程，验证原因与反馈。使用独立真实副本做数值核对，不在真实库执行 GUI 或写规则；真实数据安全证据、占位文件及未验证项如实注明。 |
| AC6 兼容与交付 | 保持 AFM/AHE/RSM、MR Source-only、Growth/Sample、Result/Note、其他 V1 工作流及 P2a/P2a-2/#257 合同。按最新 Test Suite Lifecycle、Test Selection Rule 与 Closeout Scope 复用/更新受影响测试，先定向后完整 swift test（Swift/持久化/跨模块）；不降低断言、不重复堆测试、不干扰 #279。完成 applicable guards、check_required_actions/build/version、Deliver 精确 HEAD 证据。 |

## 5. 边界、完成条件

- 除 A0 最小通用配置复用外只做 RT，不提前 P3 AHE、P4 XY、P5 3ω、P6 IV、WP7 RSM；Q1/Q4/Q6d 原决策有效，其余接线/角度/符号等留对应阶段。Field 单位可客观核实并记录但不是启用 RT 的前置障碍；不为其他 Workflow 建 Profile。无全库迁移、WP0/8/9、真实库和真实规则写入、历史清洗、科研算法重构或移动端/附件改动。不得把生产 Mapping 可用代码等同于真实 Library 正式上线。
- 只对可靠证据无法解决且实际阻塞的科学/产品事项提出问题；可继续独立的代码和合成验证，但证据不足的 Profile 不启用，不以猜测/自动数值推断绕过。
- 按最新 main 与 AGENTS/Deliver 执行。版本由实际代码变更决定，major 需单独授权；不在初始合同提交预升版本。交付中列出真实 Profile 适用范围、真实对照核验与剩余限制、Rule Book 安装/失败行为、最终 HEAD 的 AC 证据和构建验证。保持 Draft，等待 Jack 验收；不自行 Ready/merge，不自动开 P3，不勾选整个 Task 11。
