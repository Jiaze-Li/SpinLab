# SpinLab Mobile — unified write-back and durable field records (draft)

2026-12-03. 本决策来自 Jack：HTML 定位为 SpinLab 的移动入口；增加 Sample Result 手填；消除 Notes 的独立科研数据权威；实验现场记录必须可靠保留，不能因传输失败或稍后桌面未入库而遗失。以下具体机制为候审建议，不代表用户已批准实现或迁移。继承 Growth C3、Task 4、Task 8、K1–K13、桌面单写者及现有 Deliver 流程。

## 1. 证据与边界

- SpinLab main：`docs/phone_writeback_contract.md` §1/3 明确 `/api/note` 的 D1 sample_notes 不写入本地 Library；Web-Library main `functions/api/note.js` 独立 upsert 文本，按 sample_id 覆盖。
- `Resources/WebLibraryTemplate/new-sample.js`、`growth.js` 网络失败时只提示当前表单重试；`growth-form.js` 本地只记最近 20 个提交摘要，非完整持久 outbox。刷新、页面回收或提交未确认可能丢输入；尚未实际复现手机故障。
- Web-Library main `functions/api/samples.js` INSERT OR IGNORE 保留首条 payload、GET 仅未收、PUT 标记 received；同 ID 不同内容没有冲突报告；待收列表中消失不能作为正式入库证明。现有 Growth 请求复用旧 New Sample 必填字段的兼容占位。
- Desktop `Library/PhoneSamplePickup.swift` 正式成功后才 ACK；Growth 支持 held、重放；`LibraryResultService.setValue` 为 Result 唯一写权威。#254 已合并但真实 Web 发布/真实库迁移不在其验收范围。
- 不建设多写者数据库、通用工作流引擎、原生 App，不把浏览器本地存储或 D1 当作正式科研权威，不自动迁移生产数据。

## 2. 目标合同

C1 Desktop/Mobile 同产品不同交互；共享 Sample UID、Result Definition ID、字段语义与领域服务。手机不维护第二份 Result Catalog；读取桌面发布的标准投影，标明版本/发布时间。
C2 所有手机科研写操作统一运输合同与待收/回执生命周期；按业务类型路由至已有领域提交服务，不强行合并 Growth/Result/Notes 的业务逻辑。可沿用 D1 作为耐久传输层；不要求相同 HTTP 路径或立即重命名旧端点，兼容性方案由设计审查决定。
C3 先在手机持久保存完整输入草稿，再发送；Confirm 时在本地事务内固化请求和唯一 operation ID（包括目标、类型、原始输入、基线与必要 schema 版本）。无网络也可确认保存在手机；重新打开可见、可恢复、可重试，不依赖当前网页或后台一直运行。建议 IndexedDB，需验证 iOS Safari/PWA 限制、存储失败提示及可选导出救援；不能保证浏览器数据被清空或设备遗失时仍可恢复未上传记录。
C4 云端成功须有完整 payload 的耐久接收回执；同 ID 同内容重试幂等，同 ID 不同内容拒绝并显式保留冲突。已确认请求不可隐式改变；更正生成新操作。不能仅凭 HTTP 成功或 pending 消失判定正式保存。不得截断有效实验数据而不提示。
C5 Desktop 单写者拉取，核对目标身份、基线、权限、schema 与业务语义，持久写入成功后才 ACK。持久操作回执或等效机制须证明写入后 ACK 前崩溃、重复拉取、后续人工改值均不会重复应用或覆盖新值；操作完成/冲突/拒绝/明确放弃必须可区分，失败保留原始输入与原因。未入库不得静默删除；保留策略不得清除未解决记录。
C6 手机与桌面确认同等权威。正常操作无二次人工确认；过期编辑、目标失效、定义语义变化等冲突保留等待人工决定，不按到达时间或设备时钟猜测。手机可看到自己的未提交、已本地保存、已云端接收、待桌面处理、正式入库、需确认状态；桌面显示未处理项和失败原因。正式入库状态来自明确的提交回执，而非重新发布的快照或列表缺席。保留未完成草稿和请求；已应用记录的清理/保留策略须明定。
C7 Result：发布既有 Catalog 与 Sample 当前值；手机从同一 Definition 录入有限数值，显示名称、单位、限定、当前值，确认写入/覆盖/清空，经 Sample UID + Definition ID 和基线值、定义语义核查，复用 LibraryResultService.setValue；不复制物理量定义、不引入第二个当前值或 Result 历史系统。
C8 Notes：审计本地 creation note、Sample notes、编辑、发布及 D1 sample_notes 的关系，明确同一语义的唯一正式 Library 权威；手机与桌面使用同一写入规则。旧云 Notes 逐条导出备份、按身份对账、冲突保留双方原文由用户决定，不覆盖本地不同内容，不丢孤立记录。切换先验证迁移、处理切换期间在途写入与回退，再停用独立 Notes 写权威；不直接删除历史 D1。
C9 New Sample/Add Layer/Edit 保持现有科研合同；在未正式入库的新 Sample 上追加 Result/Note 是可选后续能力，如纳入须明确依赖与确定性 UID，不误写同名 Sample；首期至少显示待同步并允许恢复输入。
C10 访问控制核查云端 phone/desktop 操作权限（手机不能伪造正式入库 ACK）；旧客户端/旧队列版本兼容、切换与回滚策略须覆盖两个仓库；不绕过 Access，不把敏感令牌写入网页。

## 3. 实施建议与审查要求

先独立 design review：核查两个仓库实际主分支、部署契约、Notes 现有本地模型、Result 投影、ACK 与 outbox 恢复方案及操作级幂等。评估旧 /api/samples 的真实兼容边界，不直接把 Result/Note 塞入旧 growth 必填字段。技术实现优先复用现有设施，避免单独建一个与 Library 平行的 Mobile 数据库。

建议先完成可独立验收的可靠运输与 New Sample/Growth 保护，再接 Result 和 Notes（分批或同 PR 由设计审查确定）。Notes 真实数据迁移、生产发布、真实 Library 操作须单独授权；与 Task 11 WP8/WP9 协调，不提前切换 V2。无授权不自动 merge、不改生产代码。

## 4. 最低验收（隔离合成库 + 测试 Web/D1）

- 飞行模式输入完整生长数据并确认、刷新/关闭/重开页面，数据和 operation ID 不变；恢复网络重试，云端仅一条。浏览器写失败、配额不足时明确告警，不声称保存。
- 网络请求成功但回执丢失、重复发送相同内容、同 ID 不同内容、超过长度限制：不丢记录，不产生重复样品，不虚假成功。
- Desktop 关闭期间云端耐久保留；正式提交失败、冲突、提交后 ACK 前崩溃、ACK 重试、后续桌面修改后旧请求重放；保持数据一致和可恢复状态。
- 手机状态不依赖快照更新/缺席推断；能查看所有未解决记录及原因，重新确认或放弃明确可见。
- 同一 Result 从手机及桌面写入同一 Sample 槽位，重启读回、0/空、过期定义、错 UID、覆盖/清空、重复重放后不改新值；现有 AHE 路径保持。
- D1 Notes 与本地不同文本、未知样品、空字符串/清空、旧 pending、并发编辑与迁移中断均有明确处理；逐条对账无静默丢失。隔离验证旧客户端与两个仓库部署顺序。
- 实际 iOS/Safari 测试或明确环境限制；桌面 GUI 与 Web 端到端、故障注入、全量回归和 Deliver 独立审查。合成测试不能冒充生产部署或真机验收。
