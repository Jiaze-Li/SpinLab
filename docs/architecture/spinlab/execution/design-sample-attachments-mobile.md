# Sample Attachments — 科研语义、文件基础设施与 Mobile 联动

> Status: Design Draft — independent audit required. 本 PR 只提出设计与审计问题，不授权代码实施、数据迁移、R2 创建、生产部署或改变 Measurement 合同。
> 基线：SpinLab main `c5bf65d126665b1d1b4bd9bcf7fc130643e78f3b`（Phase 3 #262 merge）；Web-Library main 的 Phase 1–3 合同及 #3 merge `8fff97b`。静态核查，不代表运行验证。

## 1. 产品决定与范围

本决策来自 Jack（2026-12-04）：新增独立 Attachment 管理类型，首版服务于 Sample 照片；Mobile 可 Take Photo、选择相册，Desktop 可导入与浏览，照片关联同一个 Sample。Measurement 在物理存储层也是文件，但科研语义与 Attachment 不同；应审计已有公共文件能力，能复用则复用，不为照片重构整个 Measurement。底层允许扩展，首版不提前实现其他类型。

| 对象 | 科研语义 | 归属与使用 |
|---|---|---|
| Source / Measurement | 已确认的测量来源，含测量条件、通道、来源、可能产出 Dataset | 按 K5–K7 与 Task 11 合同；不改变现有归属、解析及分析 |
| Attachment | 人工确认归属 Sample 的辅助记录文件，首版为照片 | 多张独立记录，默认不解析、不自动进入 Workbench、不产生 Result |
| Result | 已确认的科研数值 | 不受 Attachment 写入影响 |
| Note | Sample 的自由文本 | 不把照片塞入 Note 或其 metadata |

文件扩展名不能决定科研类型：手机拍摄的 AFM 屏幕是 Attachment，正式 AFM 原始数据属于 Measurement。Source-only 仍是测量来源，不等同于 Attachment。允许同一文件内容被用户分别登记为不同记录；内容相同不自动合并科研对象。

首版范围建议（待审计确认）：现有 Sample 详情增加 Attachments / Photos 区域，多张照片、拍照、相册/桌面导入、缩略图、查看原图（Desktop）、简短可选说明、删除/恢复、可靠回执；不加入视频、OCR、AI识别、图像标注、测量文件移动端上传、任意 PDF/Office 解析、共享图库或跨 Sample 归属编辑。New Sample 创建时拍照是否允许，单独决定；默认先创建 Sample，再添加照片，不假定未入库的 UID 已存在。

## 2. 现状静态证据与必做复用审计

- [SKELETON.md](SKELETON.md) K1–K7/K13：V2 资产按稳定 ID 定位；SQLite 集中管理 Source—Sample、Dataset—Source、Plot—Dataset 的直接关系，不能以文件目录或 sample.json 复制现有资产归属权威。
- [LibraryAssetModels.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetModels.swift)：已有 AssetFileEntry（sha256、size）、AssetHashing、AssetRecord、恢复与删除模型。
- [LibraryAssetService+SourceIngest.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService+SourceIngest.swift)：已有请求 hash、staging row、恢复意图、原始文件写入及校验、ready 状态、读取时 size/hash 核对；其中 Source ingest 还含测量上下文、通道及归属，不能直接用虚构的 workflow 将照片伪装为 Source。
- [LibraryAssetService+Deletion.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService+Deletion.swift)：已有引用闭包、Trash 检查、删除计划/指纹/操作记录；新增种类必须显式审计其删除与依赖语义，不假定自动兼容。
- [LibraryStore+Measurements.swift](../../../../Sources/SpinLabApp/Library/LibraryStore+Measurements.swift)：仍存在传统 Measurement 文件复制、sidecar 读取入口；不得为 Attachment 批量迁移 V1 文件或建立长期 V1 双轨。
- [LibraryDomainModels.swift](../../../../Sources/SpinLabApp/Library/Domain/LibraryDomainModels.swift)：当前 Sample 有 Results、Notes、运行期 Measurement 投影和 appliedPhoneOps；未发现独立 Attachment 字段。不要据此默认增加新的 sample.json 文件资产权威。
- [mobile-store.js](../../../../Resources/WebLibraryTemplate/mobile-store.js)：已有 IndexedDB draft/outbox、事务确认、operation ID/hash、重试和回执；当前是结构化操作，不等同于已实现 Blob 持久化。
- Web-Library [ops.js](https://github.com/Jiaze-Li/SpinLab-Web-Library/blob/8fff97b/functions/api/ops.js) 限制 JSON body 64 KiB；[wrangler.toml](https://github.com/Jiaze-Li/SpinLab-Web-Library/blob/8fff97b/wrangler.toml) 已有 D1 binding，未见 R2 binding。现有 Web chart assets 导出器（`scripts/web_library_export/chart_assets.py`）有发布资产、大小阈值及路径策略，可审计复用缩略图发布能力。

独立审计须给出可核查的复用矩阵：能力、现有符号/路径、实际适用条件、直接复用/窄抽取/不复用的原因。尤其核查 LibraryAssetDatabase schema、asset kind/关系约束、文件路径解析、恢复事务与删除闭包、Task 11 V2 实际启用条件及发布流程。禁止仅因名称相似而认定可复用。

## 3. 候选架构（不是已批准 schema）

建议优先验证 A，若需要大范围重构则比较 B，独立审计后选定唯一实现，不同时做两套。

| 方案 | 内容 | 收益与风险 |
|---|---|---|
| A（优先审计） | V2 现有 Asset 存储与恢复基础中新增明确的 Attachment kind、唯一 Sample 归属及照片业务元数据 | 复用已存在的文件事务、完整性与生命周期；须审计数据库约束、Source/Dataset/Plot 查询及删除是否可无回归扩展 |
| B | 独立 Attachment 业务登记；复用现有可独立调用的文件写入、hash、路径、lease、恢复原语 | 如果现有 Asset schema 严格绑定测量，改动可能更局部；须证明没有复制文件身份/归属权威、重复文件仓库或绕过删除/备份 |
| 不推荐 | 照片注册成 Measurement Source / 伪造 workflow；在 Sample JSON 内嵌 Base64；为照片统一改造所有 Measurement | 混淆科研语义、增加发布体积与迁移风险 |

候选记录含稳定 Attachment ID（不以文件名/内容 hash 定义科研身份）、Sample UID、原始文件名、可信实际媒体类型、字节数、SHA-256、创建时间、可选拍摄时间及简短说明、原始文件定位与派生缩略图。Library ID 为跨库运输约束。原图不可原地改写；缩略图可重新生成。字段命名、ID 格式、正式登记位置和元数据编辑方式待审计。避免以同一内容 hash 自动去重或重新归属。

## 4. Mobile 二进制传输设计候选

HTML file input / capture 为候选拍照入口，另保留相册选择；iOS Safari 真机能力须验证，不承诺网页永远能够直接调用摄像头。客户端必须先持久化原图 Blob、目标与请求，再显示已保存在手机；不得把手机浏览器暂存当绝对不会被系统清除的保证。提供导出原文件及关联元数据救援，存储不足时明确失败。

建议 D1 保留统一 operation 状态与小型 manifest，R2 private bucket 暂存照片字节；现有 /api/ops 继续只接受小型 JSON，新增候选 operation kind `attachmentAdd`（名称待审计），绑定 Library ID、Sample UID、Attachment ID、原始字节数和 SHA-256。独立鉴权上传/下载路径由 Web-Library 提供，不发公开长期 URL。严禁把大图 Base64 塞入 D1 或 /api/ops。不得将 R2 定为科研档案权威。

候选流程：手机 Blob + draft 原子确认 → 上传文件（重试同一 ID/对象，校验内容不可替换）→ 云端验证对象及 manifest 绑定后接受 operation → Desktop 拉取 → 下载与实际字节校验 → Library 正式提交（文件 durable + 登记/永久回执，恢复后可判定）→ ACK applied → 手机确认 Saved in SpinLab。

关键边界：D1 与 R2 不存在天然跨系统原子事务；须明确上传未入队、入队未下载、下载中断、文件写入后登记前崩溃、登记后 ACK 丢失的恢复状态。不允许 accepted/applied 假成功。未完成/held 的云端与手机文件不按时间自动删除；只在确认正式入库并可靠终态后才允许清理临时对象，保留必要永久幂等身份。清理孤立对象须有可验证规则及测试，不先删唯一副本。多次独立拍照各有 ID，重复提交同一次不产生重复记录；同 ID 异 hash 明确冲突。

## 5. Desktop / Mobile 读取与生命周期

Desktop 直接导入与 Mobile pickup 共用正式 Attachment 写入服务及 LibraryWriteLease，使用稳定 Sample UID、不可变原始字节及校验。文件写入与权威登记必须具备可恢复的提交协议；不照搬 Result/Note 单个 sample.json 原子写入的假设。人工编辑说明不得重写原图，不能覆盖别的 Sample 信息。缺失/损坏文件须显式报告，不能当成空列表。

Mobile 正式照片列表来自 Desktop 发布快照，未入库照片显示在本地待收区域，区分“手机已保存”“云端已收到”“正式入库”。首版建议仅发布受保护的缩略图与最小元数据，原图由 Desktop Library 保管；是否需要 Mobile 查看原图、分辨率/压缩/大小上限、HEIC/JPEG/PNG 格式与 EXIF/GPS 隐私策略、缩略图发布预算、云端配额和清理窗口均需审计后确定。任何压缩不得悄悄替换用户确认的原图；若产品决定拍摄时压缩，须明确哪份是原始记录。

Sample Trash/Restore 同步反映 Attachment，永久删除需显式计划、租约、引用安全及幂等保护；旧请求不得复活已删除样品。第一版 Mobile 是否允许删除已正式入库的照片待确认；默认倾向 Desktop 管理正式删除，Mobile 仅取消未确认草稿/管理自己待收项，禁止静默丢弃确认过的文件。V1 不伪造 UID，不为 Mobile Attachment 建长期 V1 兼容；Task 11 迁移是否已具备前提须核实。

## 6. 独立审计的决策清单

1. A/B 选择及真实公共文件能力复用范围；明确 Measurement 既有语义、DB schema/资产操作是否需要增量扩展；拒绝无关重构。
2. Attachment 权威登记、唯一归属、ID、原图/派生图、恢复提交和永久回执合同；是否支持正式删除、归属修正、说明修改及其权限。
3. Mobile 拍照/相册、何时确认、未入库 Sample 的处理、草稿与文件救援、跨端缩略图/原图读取、实际 iOS Safari 存储及摄像头能力。
4. D1/R2 传输协议、鉴权、对象隔离、上传大小限制、SHA-256、重试/终态清理、部署/回滚、云端成本与发布预算。先以当前实际平台约束为准，不将候选 R2 视作已经开通。
5. V2 前提及 Task 11、已有生产 Phase 1–3 部署验收的依赖；设计、实现、生产开通分开授权。给出最小可交付路径、变更范围、主要风险与相对工作量，不为未来任意文件类型提前造平台。

## 7. 后续实现验收原则（待合同收敛）

- Desktop 与 Mobile 从同一 Sample 添加多张照片；同名文件、相同字节、中文文件名、改名与重启后 ID/归属正确；Measurement/Result/Growth/Note 原有行为回归。
- 在隔离合成 V2 Library + 测试 D1/R2（可先用受控等效环境，明确替代边界）完成真实浏览器 → HTTP 上传 → Swift 正式下载/入库 → 重新读取原图/hash/归属 → 手机回执。验证 Desktop 导入后的 Mobile 发布缩略图；真实 iOS 拍照、相册、断网关闭重开及生产访问权限另行实机验收。
- 故障注入：空间不足、离线、Blob 事务失败、网络响应丢失、上传中断、重复操作、同 ID 异 hash、截断/损坏/伪装媒体类型、路径穿越、跨库/错 Sample、切库租约、Trash/永久删除、云端对象缺失、写入各中断点、ACK 丢失、终态清理与回滚；没有错误成功、没有复活、未完成数据可恢复。
- 守卫：全量 Swift/Python/Web 回归、原有资产事务/删除与迁移测试、隔离 GUI 和真实端到端；明确测试替代环境、已知并行租约竞争与未验证项。
- 交付分支可按设计结论拆为主仓库实现与配套 Web-Library PR，但当前只开启本设计 PR。不得在独立审计通过之前实现、合并、改生产数据或设置。

## 8. 本轮工作量判断

相对于 Phase 1 的基础设施，照片方案可复用大量身份、传输状态与回执机制；新增工作主要是二进制持久化、云端文件暂存、原图的事务提交/恢复、资产生命周期和实机验证。初步为中等偏大，较 Result/Note 更复杂；尚不承诺工期或定量估算，待 §2 与 §6 审计后再收敛。最重要的是最小复用而不是重构 Measurement。
