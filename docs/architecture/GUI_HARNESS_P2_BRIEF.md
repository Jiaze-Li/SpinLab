# GUI Harness P2 — reusable fixtures and reliable acceptance

**本决策来自 Jack（2026-12-05）：** #287 审计与路线、#289 Option A 已合并，开始实施 P2。目标是降低 GUI 验收的准备与返工成本，保留真实 GUI 验收与数据安全；不再评估 A/B 路线。B（Deliver 护栏）、P3（测试/构建架构）继续暂缓，P4（PRBot）不改动。

依据：[已批准路线](test-run-cost-2026-12-04/DELIVERY_PERFORMANCE_ROADMAP.md)、[Testing Strategy](TESTING_STRATEGY.md)（#289 新顺序）、[Isolated Launch](ISOLATED_LAUNCH.md)、AGENTS.md、现有共享 `spinlab-gui-validation` skill 与 `scripts/gui_validation/`。起始 main 包含 #289（`306cda1f`）；开工时核对实际最新 main。#280 是审计案例，尚未合并时不得把其未合并功能作为 P2 依赖或提前启用其 Mapping。

## 1. 交付范围

在现有 harness 内收口，不新建通用 UI 框架或并行 skill。

1. **预设夹具。** 扩展现有 `prepare_fixture.sh`，保持原空夹具入口兼容；提供可选择、可重复生成的最小预设：现行 bundled Rules Book（来自当前 checkout 的唯一权威）、合成 Library/Sample 和按已支持 Workflow 需要的测量/映射数据。优先实现一个公共 Library 场景及一个有实际后续复用价值的 Workbench 场景（优先 RT；若当前 main 尚不具备相应语义能力，选已有真实入口，不引入 #280 的未合并代码或假装支持）。不要求一次覆盖全部 Workflow；新场景应能低成本沿用同一入口。预设为确定性的测试输入，不能复制用户真实数据或真实 Rules Book；缺失、无效或不兼容的必要夹具必须显式失败。
2. **前置自检与生命周期。** 利用现有 launch/selftest、权限、GUI lock、run record/finish、生产指纹机制，提供简明可复用的预检入口，提前发现缺少规则、配置/样品/映射、环境权限或已有活动 run 等阻塞。区分任务级可复用的生成输入/脚本与每次独立的可变 run 数据。使用受控、稳定的任务级测试工作目录（不依赖会在额度暂停期间被回收的临时目录；不使用生产路径），支持暂停/恢复、按需重新生成、明确结束和安全清理；不得复用另一任务的可变状态。路径验证应在创建/写入之前完成，拒绝符号链接、越界/重叠、非自有目录和未知状态。清理仅限可证明由 harness 创建且不被活动 run 使用的目录，不能宽泛删除或自动杀死其他实例。保留现有 lock、PID/进程身份、fail-closed 隔离和前后指纹比较；无法建立安全边界时明确失败。无需建立 daemon、全局数据库或长期缓存管理服务。
3. **稳定 GUI 场景。** 将必要的可复用操作/断言放入现有 harness，利用 Cua 背景操作；使用现有稳定 AX 标识，确有必要时只在涉及的 Workbench/Library 高频控件增加稳定 `accessibilityIdentifier`。避免同名控件歧义、脆弱坐标/固定 sleep；用可核实的目标状态和有界等待，失败时返回具体原因。执行前列出该场景的必要断言（入口、数据集/文件计数、分析结果、保存/重开等按场景适用），尽量一次检查完独立项，不吞掉失败；不为测试而改变用户可见产品行为。至少一条可重用真实 GUI 流程能从预设直接运行，另一公共场景可用已有 flow 扩展/复用。不得将通用测试 runner、所有 Workflow 的场景矩阵或大范围控件重构纳入本 PR。
4. **接入现有工作流。** 在现有 repo harness 文档/入口说明如何选预设、预检、运行、复位/清理、诊断失败，保证不同 agent harness 都可调用；不把规则复制成多套。共享 skill 位于仓库之外；本 PR 不改外部 skill/Deliver，若需小范围外部接入变更，说明必要性和影响，另行授权。现有入口兼容优先。

## 2. 验收与安全

- 开工先读当前脚本及共享 skill，复用现有 build_test_bundle、launch/run_flow/finish、prod_fingerprint 等能力，不另起流水线。按 #289 的本地收敛 → 精确 HEAD GUI/完整检查 → push Draft 顺序执行；完整登记必需验收，诊断直接运行，非必要 CI 不同步等待。
- 验证旧空夹具入口仍可用；预设至少两次从干净状态生成（验证预期数据与规则一致），不依赖真实配置、当前活动应用或真实 Library；错误预设/必要输入缺失、越界或已有活动 run 等关键失败路径可被检测，不得误报成功。以适用的脚本回归/负例检查证明，优先利用既有测试。
- 在本机使用独立真实 GUI 测试包（精确最终 HEAD）实际运行选定场景，验证必要断言和明确失败结果；验证重新生成/暂停后复用脚本与独立 run 数据以及安全清理。不可用的 Cua 权限或其他必要环境为可见 blocker，不得以截图、mock、headless selftest 代替所需真实 GUI。保留生产指纹前后不变证据；只读核查，禁止写真实 Library、Rules Book、生产 app（正常交付需要的安装按既有 AGENTS/Deliver 和用户权限处理，GUI harness 本身不得替换真实 app）。不上传私有路径/数据或生产指纹内容。
- 构建包/证据须绑定有效输入及 HEAD；不误用旧二进制，不取消精确 HEAD 验收。按 Closeout Scope 选择检查；若修改 Swift 产品控件 ID 等实际应用输入，按项目现行版本、构建与全量测试要求执行；若仅 harness/文档且符合 no-release，保留该标签。不得用初始 brief 的 no-release 免除实际改动要求。
- 记录一次真实验收的准备、运行、返工、构建和必要最终检查时间，说明哪些步骤避免了 #280 的返工；只报告实测与合理估算，不强求达成 19–29 min 的历史情景估算。后续按 #287 的 2–3 GUI-heavy + 2 non-GUI 同口径评估净 wall time、全量次数、GUI 轮次及逃逸缺陷，记在既有共享 TASK_BOARD 性能条目/已有证据，不增加日常跟踪系统。
- 保持 Draft 等待人工验收。不得修改 Deliver、PRBot、CI 策略、测试架构、真实数据、验收标准或扩大产品范围；必要范围之外的事项只记录。若实现涉及实质性未决取舍，遵循既有 Deliver 权限边界，不重复已决定路线。独立审查按实际交付物的既有要求执行，不新增门禁。
