# Sample Attachments — 科研语义、文件基础设施与 Mobile 联动

> Status: Revised Design Draft — 产品范围已确认，技术合同待独立审计。本 PR 仅设计，不授权实现、真实数据迁移、R2 创建或生产部署。
> 基线：SpinLab main `c5bf65d126665b1d1b4bd9bcf7fc130643e78f3b`（Phase 3 #262 merge）；Web-Library main Phase 1–3 / #3 merge `8fff97b`。静态核查，不代表运行验证。

## 1. 已确认的产品决定（2026-12-04）

本决策来自 Jack：Attachment 是独立 Sample 管理能力，不是 New Sample 表单的附属功能。实验工作流通常先记录生长参数并创建 Sample，之后（可能次日）再拍照。首版先做好 SpinLab Desktop 基础，再做 Mobile 拍照接入。追求最小实现、可增量扩展，不为了未来可能的需求提前建设通用文件平台或重构 Measurement。

| 对象 | 科研语义 | 归属与使用 |
|---|---|---|
| Source / Measurement | 已确认的测量来源，含测量条件、通道、来源，可能产出 Dataset | 按 K5–K7 与 Task 11；不改变现有归属、解析及分析 |
| Attachment | 人工确认归属 Sample 的辅助记录文件，首版仅照片 | 多张独立记录，默认不解析、不进入 Workbench、不产生 Result |
| Result | 已确认的科研数值 | 不受 Attachment 写入影响 |
| Note | Sample 自由文本 | 与照片自身的可选说明区分，不内嵌文件 |

文件扩展名不决定科研类型：手机拍摄 AFM 屏幕为 Attachment，正式 AFM 原始数据为 Measurement。Source-only 仍为测量来源；相同内容不自动合并科研对象。两者可共享文件基础设施，不能因此合并业务语义。

### 分两阶段独立交付

| 功能 | Phase 1 — Desktop | Phase 2 — Mobile |
|---|---|---|
| 已存在 Sample 添加多张照片 | 导入、查看原图 | Take Photo / 相册；Edit 已有 Sample 时添加 |
| 照片说明（Caption） | 可选填写、随时编辑；不改写原始字节 | 上传时可选填写，不阻塞上传 |
| 删除、恢复、同库跨 Sample 移动 | 支持，统一生命周期与归属写入 | 暂不实现 |
| New Sample 未正式创建时拍照 | 不要求 | 暂不实现；先创建并正式入库，待可选择该 Sample 后再添加 |
| 在线上传、失败提示与重试、正式入库回执 | 提供共用入库服务 | 支持 |
| 断网或关闭网页后恢复未上传照片 | 不适用 | 不要求；可先用系统相机保存在手机图库，有网再传 |
| 历史照片列表、缩略图/原图云端发布 | Desktop 本地查看即可 | 暂不实现；仅本次上传预览与操作状态 |

Desktop 不建设摄像头调用。新增照片入口应独立于 Growth / Result 等表单的保存动作；Edit 已有 Sample 必须可添加，若 Detail 另设快捷入口则复用同一组件/服务，不设计不同业务通路。以后支持 New 时可以复用该能力并补充创建依赖，本期不做未创建 Sample 的暂存/联合事务。照片说明是每张照片的可选自由文本，不等同于 Sample Note；不建设标签、分类、标注或 AI 识别。Mobile 首版不编辑已正式入库照片的说明。

不做视频、OCR、AI 识别、图像标注、移动端测量文件上传、任意 PDF/Office 解析、共享图库、完整双向照片同步。首版媒体类型验证仅支持经审计确认的照片格式；数据模型保持可扩展，不提前实现其它类型的解析器、UI 或传输能力。

## 2. 全局失败处理合同

本决策来自 Jack（2026-12-04）：任何时候不能隐秘失败，包括既有 New Sample、Result 改写等；显著失败可以接受。新增通用规则见 [SKELETON.md](SKELETON.md) K14。

- 用户可见操作应区分进行中、失败、结果未确认、已达对应提交阶段。明确失败及时提示并给出可行后续操作；不能吞异常、悄悄丢弃，或把未知结果说成成功/确定失败。
- Mobile “云端已收到”仅表示云端已可靠保管完整数据及目标/操作关联；“Saved in SpinLab”仅在 Desktop 正式 durable commit 后、可靠回执可核验时显示。未收到 ACK 不等于未入库。
- 不强制实现离线、浏览器关闭后的未上传文件恢复、自动无限重试。保留既有结构化操作可靠性能力，不降级其草稿/队列/回执；本期不是全系统改造。审计若发现既有静默失败缺陷，应留证据，单独安排修复，不在照片 PR 顺手重构无关业务。

## 3. 静态证据与最小复用审计

基线核查：

| 能力 | 现有证据 | 复用判断 |
|---|---|---|
| 资产登记与身份 | [LibraryAssetDatabase.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetDatabase.swift) L349–383；`assets.kind` 为 TEXT，`sample_asset_links` 有 source-only trigger | Asset 登记可优先复用；归属需增量扩展，不能直接插入 Attachment |
| Hash/文件清单 | [LibraryAssetModels.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetModels.swift)：AssetFileEntry / AssetHashing / AssetRecord | 直接复用，避免以 hash 作科研身份 |
| 文件存储 | [LibraryAssetService.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService.swift)：storageURL / writeFiles / verifyFiles / removeRegisteredFiles / requireWritable / operation | 优先直接复用，审计实际 durable 保证；不抽取无消费者的通用框架 |
| 正式提交 | [LibraryAssetService+SourceIngest.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService+SourceIngest.swift) L46–166：pending + staging、写入/校验、事务登记/回执 | 复用原语和事务模式；独立 Attachment 写入，禁止伪造 Source/workflow 或重构 Source ingest |
| 恢复和删除 | [LibraryAssetService+Deletion.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetService+Deletion.swift)：computePlan L63–167，recoverPending L524–584 | 现有恢复按操作类型分派，删除含 Source/Dataset/Plot 语义；新增窄分支并审计闭包/Trash/恢复 |
| V2/旧库 | [LibraryAssetDatabase.swift](../../../../Sources/SpinLabApp/Library/Assets/LibraryAssetDatabase.swift) schema 3、2→3 upgrade；[LibraryStore+Measurements.swift](../../../../Sources/SpinLabApp/Library/LibraryStore+Measurements.swift) 旧 Measurement 路径；[SKELETON.md](SKELETON.md) K1–K7/K13 | 审计 schema 升级、历史库与 Task 11 实际启用条件，不为照片迁移 V1 或长期双轨 |
| Mobile | [mobile-store.js](../../../../Resources/WebLibraryTemplate/mobile-store.js) 既有 IndexedDB draft/outbox、operation ID/hash、重试、回执 | 复用结构化 manifest、状态与回执；不把它当成 Blob 持久化已存在，不要求新增持久化 Blob |
| 云端 | [ops.js](https://github.com/Jiaze-Li/SpinLab-Web-Library/blob/8fff97b/functions/api/ops.js) JSON 64 KiB；[wrangler.toml](https://github.com/Jiaze-Li/SpinLab-Web-Library/blob/8fff97b/wrangler.toml) D1 binding、未见 R2 binding | D1 复用；二进制通路新增，候选 private R2；不改大 JSON 限制，不提前建设发布照片的反向通路 |

独立审计须补齐调用点与适用条件、直接复用/窄扩展/不复用的理由；特别核查 source-only 归属查询、删除、依赖约束、恢复、升级与备份，不能仅因符号名称相似认定兼容。

## 4. Phase 1 — Desktop Attachment Foundation（技术路线待审计）

优先 A；只有证明 A 会引起不成比例的 Measurement 回归或重构，才考虑 B。最终选一条路线，不同时实现两套。

| 方案 | 内容 |
|---|---|
| A（优先） | V2 Asset 新增明确的 Attachment kind，独立照片业务元数据与唯一 Sample 归属；复用已存在的文件事务、操作记录和生命周期能力 |
| B（备选） | 独立 Attachment 业务登记，仍复用现有公共文件原语；须证明不复制身份/归属权威、不另建平行文件仓库、不绕过删除和备份 |
| 禁止 | 伪造 Measurement Source/workflow、Sample JSON 内嵌 Base64、为照片重构全部 Measurement |

候选记录：稳定 `att_` ID（沿用 SKELETON 预留；具体生成合同待审计）、Sample UID、原始文件名、实际媒体类型、字节数、SHA-256、创建时间、可选拍摄时间、可选说明、原始文件定位。Library ID 是跨库运输约束。原始字节不可原地改写；本地预览可派生/重建，不是另一份权威。底层可表达未来附件类型，但不提前开发对应功能。正式登记位置、schema 与媒体上限等由审计决定。

Desktop 导入及以后 Mobile pickup 调用同一正式 Attachment 写入服务，遵守 LibraryWriteLease；文件 durable 写入、实际 hash/size 校验、权威登记和永久幂等回执构成可恢复的提交协议。不得照搬单个 sample.json 原子写入假设。照片说明编辑不改原图、不覆盖其他 Sample 字段。缺失/损坏须明确报错。

Desktop 完整管理：已有 Sample 导入多张照片、查看原图、编辑可选说明、删除、恢复、同库人工更正归属（移动到另一个已存在且有效 Sample）。移动保持 Attachment ID、原始字节/hash 与存储位置，原 Sample 关系解除、目标关系建立在同一受保护的正式提交中；不得出现同时两个有效归属或无归属，不能跨库移动。删除与恢复须纳入既有 Trash/恢复及永久删除合同；具体软删除元数据与 UI 由审计选择，永久删除须明确确认、租约、范围检查与安全清理。Sample Trash/Restore 同步影响其 Attachment，永久删除不能遗漏 Attachment 或删除已移至其他 Sample 的文件。重复/延迟导入或 ACK 重放不得撤销移动、复活已删除对象或改写新状态。无需为照片修改 Source 归属业务规则。

Phase 1 独立实现和验收，仅测试 Library；不新建 R2、不改 Mobile 云端、不以 Phase 2 部署为前提。核实真实库 V2/Task 11 前提，未满足则明示功能启用受限，不擅自迁移。

## 5. Phase 2 — Mobile 在线拍照与上传（依赖 Phase 1）

Mobile 为接入渠道，复用 Phase 1 正式入库服务。HTML file input / capture 与相册选择为候选，需真实 iOS Safari 验证。首版只针对已正式创建并可定位的 Sample；不依赖还没入库的 New Sample operation。可选 Caption 与本次照片一同提交。用户选择照片后可查看本次预览，不建设历史照片读取。

**不要求完整离线文件队列。** 网页内可保留本次选择并重试；若断网、无法读文件、关闭网页或系统回收未上传 Blob，不保证恢复该 Blob。上传前/进行中不宣称已保存到 SpinLab 或图库；失败时明确提示重试，或先用系统相机保存至图库后重新选择。尽量复用已有小型 operation manifest/outbox 以便查询和确认状态，不要求 IndexedDB 持久化照片本体或实现文件导出救援系统。即使客户端关闭，已经被云端可靠接收的照片不能依赖手机继续在线才能被 Desktop 取回。

建议 D1 维护 operation 状态与小型 manifest，private R2 仅暂存照片字节；独立鉴权上传/下载路径，不发公开长期 URL，不把 Base64 塞入 D1 或 /api/ops，不使用 R2 作为科研档案权威。候选 `attachmentAdd` operation 绑定 Library ID、Sample UID、Attachment ID、字节数、SHA-256 及可选说明。媒体校验、每文件大小上限、配额、鉴权与对象 key 隔离待审计；超限明确拒绝。不做分块上传/断点续传。

最小流程：确认已有 Sample 和本次 operation → 上传照片 → 云端核验完整字节和 manifest、登记可领取的 operation → Desktop 拉取/下载并校验 → Phase 1 正式写入服务提交 → ACK applied → Mobile 显示 Saved in SpinLab（在线时或后续查到回执）。重复传输同一次 operation 不产生重复 Attachment，同 ID 异内容/目标须拒绝；多次独立添加即使字节相同也各自登记。

D1/R2 无天然跨系统原子性：技术审计要明确先行 intent 或等效的可恢复绑定方式、对象已写但入队/响应失败、入队后 Desktop 离线、下载中断、Desktop 提交中断及 ACK 丢失的处理。云端一旦实际保存照片，不因手机关闭、上传响应丢失、队列 held、超时或 Desktop 离线而丢掉照片；保留可追溯的目标/操作与数据，至少到 Desktop 正式提交且可靠终态可核验。未正式入库的对象不得按 TTL/Lifecycle 自动删除或覆盖；确需处理无法完成的记录须显式人工处置，不能静默丢失。终态后可安全清理临时文件，保留必要幂等记录。孤立对象最小化、可识别和安全清理是审计项，不提前建立复杂自动垃圾回收平台。

Mobile 使用显著状态区分：未提交/上传中、确定失败（可重试）、结果未确认（查询原 operation，重试用同 ID）、云端已收到（等待 Desktop）、held/需要处理、正式入库。上传接口成功但 operation 未持久接受时不报告云端已收到；ACK 缺失不报告正式入库。无需手机历史图库、缩略图发布、高清原图反向下载、正式照片删除/移动或全双向同步。源照片格式及 EXIF/GPS 保留策略待审计，不悄悄压缩或替换用户选择的字节。

## 6. 独立审计与阶段验收

### Phase 1 开工前

1. 确认 A/B 唯一路线、schema 版本升级路径（含历史 schema 支持）、唯一归属与查询隔离，列出复用及必须改动的符号/文件；保护现有 Source/Measurement 行为。
2. 收敛正式写入/恢复/回执、Caption、删除恢复与同库移动合同，确保 Sample 删除计划、备份、租约和旧请求重放边界完整。明确 V2/Task 11 真实启用前提。
3. 隔离 V2 Library 验证 Desktop 同一 Sample 多张照片、同名/相同字节、中文名、重启、原图 hash、Caption 修改、删除恢复及移动后归属/ID；故障注入覆盖写入/登记中断、磁盘满、损坏、路径穿越、错误 Sample、Trash 与旧操作重放。原有 Measurement/Result/Growth/Note、资产事务/迁移与删除测试回归。失败/未知必须在用户界面可见。

### Phase 2 开工前

1. Phase 1 独立验收通过后，复用其正式服务；审计 Mobile/D1/R2 协议、鉴权、大小/配额、最小可恢复绑定、重试/终态清理及现有 Mobile Phase 1–3 生产依赖。真实配置与部署单独授权。
2. 测试真实浏览器 → HTTP 上传 → Desktop 下载/校验 → 正式服务提交 → 手机状态/回执；真实 iOS 拍照/相册验证。已有 Sample Edit 中可在创建后多次添加，Caption 可空，New 未正式创建时不提供拍照。测试已有结构化 New Sample/Result/Growth/Note 流程未回归。
3. 故障注入：断网、上传中断/响应丢失、R2 成功但 D1/响应失败、对象缺失或错 hash、重复/异 hash、超限、错库/错 Sample、切库、Desktop 离线、写入中断、ACK 丢失、重放、终态清理。验收云端已收到的照片不丢、不重复、不复活、无隐秘失败或虚假成功；不要求浏览器关闭后恢复尚未上传的 Blob。受控替代环境需说明，生产访问权限/真实 R2/真机不能以模拟冒充通过。

两个阶段分别提交、独立验收；Phase 2 可拆主仓库与 Web-Library 配套 PR。未批准技术合同与实现范围前不得开工。本设计 PR 不改版本文件、不实施、不合并、不动生产数据或云端配置。

## 7. 更新后的工作量判断

Phase 1 中低至中等，取决于 schema/归属/删除的最小扩展及 V2 前提；Phase 2 中等，核心新增二进制通路与可靠接收，不建设离线文件管理、未创建 Sample 联合事务或照片反向发布。该估计来自静态审计，不是工时承诺。优先做最小可用能力，保持未来增量扩展空间。
