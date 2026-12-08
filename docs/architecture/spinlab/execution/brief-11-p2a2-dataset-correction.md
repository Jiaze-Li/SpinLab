# Task 11 P2a-2 — Dataset 安全更正与恢复（实施）

## 授权、基线与合同

本决策来自 Jack（2026-12-04）：#260 已合并，启动独立 P2a-2 实施 Draft PR，完成公共 Dataset 安全更正、事务恢复、原 Inbox 重试收口及最小可用人工更正入口；继承已经批准的设计，不重新开启总体设计，不提前接入真实 RT Mapping。

基线 main `a569bb176305cab163f0a5a46e89c8159c2e44f2`（v6.19.1；#260 merge `be6a5cab` 已包含）。执行 [P2 设计](design-11-p2-measurement-semantics.md) §5.1–5.2、§8、§9 P2a-2 与 [P2a 实施合同](brief-11-p2a-measurement-foundation.md) 留存的全部更正验收；继承 [Task 11 §4.4](design-11-v2-migration-readiness.md)、[WP1–WP4](design-11-wp1-source-ingest.md)、[03_DATA_MODEL](../../../../specs/03_DATA_MODEL.md) K4/K5/K7/K10–K13、[README](README.md)、AGENTS、Deliver 及当前 Testing Strategy。以实际 main 源码核对实现，不以历史设计中的旧行号或状态替代事实。#263 附件设计为独立任务，不改其合同。

**本轮目标：** 允许在合成 V2 库中安全修正已生成 Dataset 的科研解释，同时完整保留 Source、身份、依赖和人工事实；一个操作或者整体提交，或者不改变旧成果。生产 Mapping 启用集合仍为空，真实 V1 Library 和真实 Rules Book 不写入、不迁移。真实 Profile/实验接线待 P2b 逐项确认。

## 开工评估后的决定（2026-12-04，本决策来自 Jack）

- **选错通道属于可更正（选项 A）：** Sample 不变、独立信号组数不变，且用户明确确认换通道/源列时允许；Dataset ID 不变、revision +1，审计记录新旧通道与源数据列。据此收窄设计 §5.2 的“同一物理信号集合”表述。基于错误通道的 Snapshot 与人工确认 Result 保留旧值、不自动修改，界面提示用户自行复核。
- **补充 1（测试启用开关）：** 允许仅在隔离测试启动（[ISOLATED_LAUNCH](../../ISOLATED_LAUNCH.md)）下由其隔离配置目录启用合成 Mapping；普通启动一律无效，须有测试证明。
- **补充 2（更正后的旧任务重放）：** 已完成的首次标准化在更正后被原任务重放时返回原回执，注明已被后续版本取代；不重复生成、不覆盖新版本。
- 本轮不再拆分 PR。

## 实施范围

### A. 统一科研更正入口

- 保留 Source-only 的 `amendSourceContext` 补录未知/推断事实；保持 #260 已有 Dataset 的统一科研字段锁定，不重新引入短期 Codec v1/v2 补录兼容分支。测量时间维持 #260 已验收的独立补录规则（不纳入 Mapping digest）。
- 实现设计规定的 `correctSourceAndReviseDataset(sourceID:expectedRevision:contextCorrection:mappingProfile:operationID:rootURL:)` 或语义等价的类型化接口。明确目标 Source、Dataset、Sample 归属、起始 revision、预期旧上下文和本次明确确认的修改内容/适用 Profile；从现有记录建立候选上下文，.fallback 不视为已确认科研事实。不得让一般补录、普通 revise、standardize、直接修改上下文等路径绕过此合同。
- 复用 Selector 适用性、Mapping Book 校验、Parser、Standardizer 和语义 Codec；以保存的 Source 字节重新标准化，不直接手改已转换数值。候选 Mapping/上下文、归属/有效通道、必要信号、单位、谐波、完整性与布局必须全部通过；失败保留原成果并明确原因。规则本变化不触发自动更正。
- 同一 Source、同一科研测量对象与独立信号分组的更正保留 Dataset ID，revision 递增；可明确修正原来的错误解释/归属通道，但不得把另一 Sample 的信号作为本 Sample 的数据，或通过更正改变 Sample 所有权、拆分/合并独立 Dataset、隐藏必要信号缺失。用实际源列/通道与已确认上下文校验身份，不把标签名相同当作物理身份相同。不能可靠判断是否同一科研对象时明确拒绝并报告需决策项。
- 对开发期未映射 Codec v1 表格 Dataset（包括旧 workflow 未确认）验证同一显式入口的兼容边界：有足够确认事实及适用、已授权启用的 Profile 才能安全升级到 Codec v2；否则继续保留原 Dataset 与明确暂不可更正原因，不退回猜测式补录、不静默升级。使用隔离测试启用集合证明此路径；不据此为真实未迁入 Workflow 启用 Mapping。AFM/RSM 等不属于本轮语义映射路线，保持现有非表格修订、删除及消费行为；其不适用的更正条件明确提示，涉及最终上线的缺口单列，不另造通用迁移引擎。

### B. 一致提交、重放与恢复

- 复用现有 `reviseDataset` 的写租约、commitLock、staging/校验/原子 publish、asset_operations 和注册文件清理/恢复机制。抽取必要的内部共同提交步骤，不嵌套调用会自行提交的公共 revise API，不增加第二套文件事务系统。
- 在同一正式 SQLite 提交点原子更新 SourceContext、有效通道关联、更正审计（before/after）、Dataset 版本/文件指针/hash、standardization_outcome（mapping ID/hash、contextDigest、deviceScope、时间）、依赖状态和操作回执。保存实际采用的 Profile 与上下文快照；旧 revision 在正式提交前仍有效；提交后清理只处理本操作登记的文件，遵守既有 Snapshot 保留合同。
- 更正操作持久绑定请求（目标身份、起始 revision、确认修改、原请求有效上下文、实际 Profile 快照/哈希及相关 adapter）；同 operationID 同请求重放返回原回执，不再次修订，不重读可变规则本替换原意图；异请求拒绝，包括不同 Source/Dataset、revision、上下文或 Mapping。已提交操作的历史回执与当前 revision 区分。并发/晚到、已删除/历史归属、失效目标或已改变的上下文在正式写入前拒绝。保留旧操作载荷与既有 AFM/未映射 revise 兼容和恢复，必要时版本化扩展现有 payload/schema，按现行迁移链测试。
- 所有失败（解析/校验/归属/冲突/写盘/发布/提交中断）不得把旧 Dataset 标成新 Mapping 成果、不得将原 standardized outcome 降级为 not_standardized、不得生成第二个正式 Dataset。恢复须区分未提交回滚与已提交收尾，重启后恢复同一一致状态并可重试；原 Source 字节、mtime/原始文件名、归属保全。
- 成功更正后 Catalog/Resolver/正式 Plot 校验基于一致的当前 revision、确认上下文与通道投影；映射快照与索引同步，不将 .fallback 作为已确认事实。关联 Live Plot 标为 stale，不自动重算/发布；Snapshot 与人工确认 Sample Result 不自动覆盖、删除或改值。保留 revision/删除恢复/旧依赖保护。

### C. 收口 #260 已披露的入口与重试缺口

- 修复“原 Inbox 标准化中断，随后从 Library 显式重新标准化成功，原 Inbox 重试报 request mismatch”的具体路径。区分同请求重放、已被后续操作取代且已安全处理的旧任务、真实异请求/旧版本冲突；沿用既有协调层与回执，不复活旧 Mapping、不重复 Source/Dataset/自动出图、不把另一设置或旧 revision 当成本次成果。真实冲突明确显示并给出可完成/退出的处理方式，不让队列永久卡在不可成功的自动重试。
- 归档复用同一 Source 时，如新填写的科研上下文与已保存值不同，不得静默忽略；使用安全补录/显式更正入口或拒绝并告知。核对 “Store as a new Source” 的使用边界：不能作为修改既有 Dataset 的默认替代方法或绕过更正锁定；保留确属独立科研记录/合法不同 Sample 的 Source 入库与 K5 唯一归属，不建立全库 hash 唯一约束、不跨样品合并、不清理历史重复文件。若需要改变独立新 Source 的产品语义，提出最小决策，不擅自全局禁用。
- 仅处理与本更正合同和 #260 披露的中断/重试、上下文静默丢失直接相关的入口；不扩大至全库归档、Inbox 重构或历史去重。

### D. 最小人工操作入口

在已有 Library Source/Dataset 详情及科研信息补录界面复用现有控件，提供明确的“更正科研信息/Mapping”路径：展示当前已确认上下文、有效通道及实际 Mapping（v1 明确未映射），让用户输入/选择候选修正与适用 Profile，确认后调用唯一服务入口；提示会更新同一 Dataset 的 revision 并使依赖 Live Plot 过期。成功显示实际结果，失败/不适用/缺 Profile/版本变化明确告知且保留原记录。Source-only 补录、独立测量时间补录不变。使用测试用合成 Profile 完成真实 UI 操作；生产未启用的工作流不偷偷开启映射，不能假装可用。遵循现有 UI Rules，不做复杂可视化 Mapping 编辑器、批量更正、自动更正或历史版本浏览平台。

## 验收（隔离合成库、临时 Rules Book；逐项证据）

| ID | 必验 |
|---|---|
| AC1 安全更正闭环 | 实际导入 DAT/LVM → 正式 mapped Dataset → 修改已确认的科研上下文或 Profile → 重新从 Source 规范化 → 同 ID、revision +1 → 重开后检查 Source 字节与身份不变，内容、单位、快照、审计、索引、通道和 outcome 一致。覆盖改变已确认值、补录缺失事实、开发期 v1→v2 的受控路径与不具备事实时的拒绝；不启用真实 Workflow。 |
| AC2 拒绝与回滚 | 缺 Source、无/不适用/损坏 Profile、必要信号/有效通道缺失、错单位/谐波、归属或信号拆并冲突、旧 revision/上下文、Trash/已删除目标、无写租约。拒绝后对照原 SourceContext、Dataset/revision/文件、outcome、依赖、审计及人工值不变；普通 revise/补录/重复标准化不得绕过。 |
| AC3 操作绑定与恢复 | 同请求同 ID 重放、异请求拒绝、两次更正及晚到重放、配置修改/消失后的原请求恢复、重启后回执一致；staging、publish、正式提交前后、cleanup 故障注入覆盖旧状态/新状态原子一致及重试。使用实际持久化和重开服务，不只测内存函数；进程强制中断测试若无法执行，明确披露模拟边界。验证既有操作 payload、恢复与删除安全。 |
| AC4 依赖与读取 | 实际依赖的 Live Plot 由 fresh→stale；Snapshot 和人工 Sample Result 保持，未依赖的成果不变；新 revision 下读数/搜索/正式 Plot 输入正确，旧 revision/错通道或错归属拒绝。确认 Catalog 与 Resolver 的科研事实一致，不恢复 fallback 猜测。 |
| AC5 入口和重试 | 覆盖原 Inbox 中断→新操作成功→原任务重试（相同意图与真实冲突分别测试）、重复重试/旧 followup/新版本修订，不重复正式成果；归档复用显著处理上下文不一致，保留合法独立 Source 与跨 Sample 多目标入库。按 spinlab-gui-validation 用最终交付 HEAD 的隔离测试 App 操作更正成功、拒绝且旧记录保持、Source-only 补录及更正前后反馈，证明用户有实际可用入口；不以单测代替 GUI。 |
| AC6 回归交付 | #260 的 AC1–AC5 与 #257 Parser 保真护栏回归；V1 RT/AHE/XY/3ω/IV、V2 AFM/AHE/RSM、Sample/Growth/Result/Note、归属、删除恢复及 MR Source-only 维持合同。按现行 Testing Strategy 对 Swift/持久化改动先定向后全量 swift test，执行相关 guard、AGENTS 的 required-actions/build/version 检查及 Deliver 交付；不把 P2b 真实配置/科研事实验证写为通过。 |

## 禁止范围与交付

- 生产 Mapping 启用集合必须为空；不编写真实 RT/AHE/XY/3ω/IV Profile，不修改真实 Rules Book/Library，不预演或执行 WP0/WP8/WP9 真实迁移，不提前切换 Workbench；不决定 Q2a/Q2b/Q6a/Q7/Q8 等尚未确认的科学事实。Q1/Q4/Q6d 既有决策保留；不恢复未知信号、补值或把参考通道当目标。无需本轮处理全部 Q2–Q12，复杂更正 UI 另行决定。
- 不增加无关平台、重写分析算法、修改移动端/照片、全库去重或改写历史 Result；不勾选整个 Task 11；不得用删除重入作为正常更正。真实数据/规则/样品身份不上传。
- Worker 按最新 main、AGENTS 和 Deliver 处理实施、审查、版本及交付记录。major 须另行授权；版本按实际变更决定。若发现必须改变已批准科研/产品边界的事项，给具体影响和最小选项；技术细节在合同内收敛，不重新启动总体设计。保留实际 HEAD 的 AC 证据、故障恢复与 GUI 证据、required-actions/build 结果、未验证项与仍需 P2b 处理的缺口；用户报告采用当前 Deliver 格式。
- 实施完成保持 Draft 等待验收，不自行 Ready/merge，不自动开始 P2b。P2a-2 通过及可用安全修改入口是启用任何真实 Mapping 的硬性前提。
