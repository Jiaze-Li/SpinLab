# Isolated launch — production phone intake boundary (implementation brief)

**本决策来自 Jack（2026-12-05）：** 优先独立修复隔离 GUI 测试仍连接正式手机提交服务的问题。范围严格限定于隔离边界与相关回归，不重构手机同步、云端队列或 GUI harness。

## Incident and priority

[#280 final GUI evidence](https://github.com/Jiaze-Li/SpinLab/pull/280#issuecomment-7438459043) reports that isolated instances displayed two real pending phone submissions using production credentials. Cloud-side state changes (e.g. held) are possible but unverified; no assertion that data loss or a cloud write occurred. Existing main behavior, not introduced by #280. Baseline main `7f4f03cdd1a0192d60d560ef534e5f0e3bd76ecf`. #280 and #290 GUI acceptance must not use unpatched isolated instances until this boundary is fixed. Do not terminate another agent's processes without coordination. Do not query, acknowledge, repair or otherwise alter real submissions in this task.

## Minimal implementation

1. Trace the real app startup and all phone intake paths: credential acquisition, service creation, startup/polling, manual refresh/retry, held-submission operations, reconnect/settings/library changes. Use the already validated process-level `IsolatedLaunch.active` as the authority; no new preference, environment bypass or independent test-mode switch.
2. In an isolated launch, production phone intake is unavailable by construction. Enforce the boundary before production Keychain/token-store reads and before constructing or invoking a live transport; neither background nor manual entry points may issue production requests or mutate the real queue. Use existing dependency injection or a small disabled/no-op service or guard, whichever is simplest. Ordinary launches remain unchanged. No live token deletion, sign-out, global network setting change, credential migration or cloud backend edits. Do not treat an empty isolated config or missing credential as the safety mechanism.
3. Check existing web publishing/outbound sync guards and other reachable phone-related operations in the same startup wiring for the same isolation gap. Fix a directly shared bypass if required for the phone boundary; report unrelated issues separately rather than building a generic network sandbox. The synthetic harness may use an explicitly injected fake, never a production endpoint or credentials.
4. Update `docs/architecture/ISOLATED_LAUNCH.md` and applicable test/acceptance guidance with the actual scope of isolation and disabled behavior. Record the task in the canonical task board if the repository workflow permits; avoid competing edits with #280/#290. Use current AGENTS, test lifecycle, Deliver and version rules.

## Acceptance (all on final HEAD)

- AC1: Valid isolated launch with synthetic roots and an injected credential-store spy / transport spy proves zero production credential reads, zero list/poll/claim/hold/ack/retry/delete or other queue requests at startup, timer/manual triggers and held-submission paths, including relevant settings or root changes. No test uses actual production credentials or a production queue. An ordinary launch using fakes proves existing intake behavior preserved; no actual cloud access.
- AC2: Existing isolated launch path protection and phone submission/publish tests pass. Add focused tests for the boundary, including invalid isolation fail-closed and any alternate entry points found. Do not merely test that a UI button is hidden or that a timer is not started.
- AC3: Final unmodified build, isolated synthetic GUI launch (or existing startup self-test plus targeted GUI smoke as applicable) shows no phone queue intake; verify no production network requests with safe spies/denial instrumentation and before/after local production fingerprints. Do not use a real pending submission as a canary. If evidence cannot be obtained safely, report the blocker rather than testing against production.
- AC4: Run applicable targeted and full tests/guards/build under current project rules, report exact HEAD evidence and any limitations. No hidden test patch required to achieve phone isolation. Keep Draft for owner acceptance; no automatic Ready/merge. #280 and #290 can then independently sync the accepted fix and rerun final GUI acceptance.

## Non-goals

No historical submission repair, real account inspection, mobile protocol change, new test fixture platform, global outbound network policy, or changes to RT Mapping / Workbench business logic. Technical names and injection strategy are delegated to Worker. Escalate only if the minimal boundary cannot actually prevent live access.
