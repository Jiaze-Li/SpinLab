# Delivery validation scheduling — Option A

**本决策来自 Jack（2026-12-05）：** #287 已合并，按已确认路线先实施 A，A 合并后再开展 P2 GUI Harness 工程化。B（Deliver 启发式护栏）和 P3（测试/构建架构）暂缓，P4（PRBot）不改动。无需再次评估路线。

依据：[已合并的审计与决策报告](test-run-cost-2026-12-04/DELIVERY_PERFORMANCE_ROADMAP.md)、[Testing Strategy](TESTING_STRATEGY.md)、AGENTS.md、当前适用的 [Deliver](https://github.com/Jiaze-Li/agent-delivery/blob/main/skill/deliver.md)。起始 main `5b277987`，开工时核对最新 main 与本 PR。

## 目标与范围

消除 Testing Strategy 中“GUI 前 push 以并行 CI”的默认建议与 Deliver 每次 push 前必须通过精确 HEAD 检查之间的实际调度冲突，避免 #280 式 GUI 调试期间反复进行昂贵的交付验收。只收敛现有规范，不建立新流程、命令、硬门禁或额外状态。

1. 修改 `docs/architecture/TESTING_STRATEGY.md` 的 Test Selection Rule 与 Test efficiency 相关条款（尤其当前约 298–301 行的 GUI/CI 顺序），保证各处一致：
   - Stage 1：按现有要求预先确定并完整登记必需的 Deliver 验收检查（包括适用的全量 Swift 测试）；预检 GUI 环境。不以延迟注册、遗漏检查或解除门禁提速。
   - Stage 2–3：本地开发、窄测试/编译、GUI 调试、必要独立审查及修复；默认不因调试或提前启动 CI 而 push，不把 `delivery.js check` 当诊断命令。已有“影响不确定、风险控制、真实失败定位或明确验收要求”需要更广验证的例外仍保留，必要全量诊断直接运行并说明原因。候选收敛前处理必要的 main 同步和版本冲突，不强制每轮追最新 main，不改变合并规则。
   - Stage 4：完成编辑并提交收敛候选；所需 GUI 最终验收针对同一精确 HEAD 的真实隔离测试包（可先行完成且有效的证据不重做）。执行已登记的必需 Deliver 检查，正常只需一轮完整验收，再 push。若 HEAD、有效输入或证据改变，按现有要求重验，不把“一次”作为上限。不得以调试版本的 GUI 结果冒充最终 HEAD 证据。
   - Draft handoff：push 后读取精确 HEAD 的 CI 状态一次，允许按 Deliver 规则在 CI pending 时交付（明确未最终验证、不可合并）；不为普通 Draft 同步运行 `gh pr checks --watch`。远端独占的必需验收证据、已知失败、Ready/merge 与其他明确要求仍按 Deliver 处理。可并行独立有用工作，但不新增 builder。
2. 检查 AGENTS.md 及关联活跃规范是否存在相反指示；仅必要时作最小对齐，Testing Strategy 保持 SpinLab 的唯一测试策略入口。历史性能报告仍为 dated evidence，不重写历史结果；仅在确有必要时作简短现行策略指引。
3. 在既有共享 TASK_BOARD 性能条目记录实际进展（若可用），不建立新 tracker。沿用 #287 的 2–3 个 GUI 密集任务 + 2 个非 GUI 任务评估口径；后续 P2 应采用新的验证顺序。把全量检查次数、重复原因、GUI 轮次、净执行关键路径、逃逸缺陷作为观察指标，不设新的逐 PR gate。

## 边界

纯文档、no-release。不得修改 Deliver/PRBot/CI、测试或产品代码、GUI Harness、版本、验收范围和精确 HEAD 证据要求。P2 单独实施，不混入本 PR。既有规则中必要的早期全量检查、失败重验、真实数据保护、独立审查和人工授权均不削弱。无需引入额外的独立审查门槛；遵循 Deliver 对本任务实际交付物的适用要求。

## 验收

- 对照已合并 #287 的 Option A 与当前 Deliver §3/§4/ops，确认没有早 push 与未登记验收的路径，也没有机械禁止必要重验。
- 用两个简短的桌面 GUI/非 GUI 任务流程例子核对规则是否清晰；重点核查 GUI 发现问题、main 更新、CI pending/失败/remote-only 的处理。例子仅用于文档语义检查，不新增测试框架，不冒充运行验证。
- 检查相互引用、diff 与适用文档/项目检查。依据 Closeout Scope，纯文档不跑全量 Swift 测试；如果发现文档是测试的有效输入则按现有规则执行对应检查。报告精确 HEAD 与保留行为。
- 保持 Draft 交付，等待人工验收，不自行 Ready/merge。A 合并后另开 P2，后续以实测判断是否需要再议 B/P3。
