# Workbench-owned active-tab persistence — one shared lifecycle contract

## Scope and decision
Follow-up to [#284](https://github.com/Jiaze-Li/SpinLab/issues/284). Owner's previously confirmed architectural principle: Workbench owns common tab-state and persistence rules; workflow-specific scientific state remains independent. Baseline main includes #302 (73ef3d0c, v6.22.1).

**Revised premise (2026-12-07 static assessment, not yet App reproduction):** existing TabRenderManager already provides shared active-tab management, instantiated separately by each workflow. Persistence scheduling/debounce is also shared. The primary defect candidate is missing snapshot coverage, not five independent persistence implementations.

| Workflow | Tabs reported | Current tab in interaction snapshot | Requests save on tab switch |
| --- | ---: | --- | --- |
| XY | 2 | Yes | Yes |
| IV | 2 | No | No |
| 3ω | 9 | No | Yes, but active tab not captured |
| AHE | 1 | No meaningful choice | No |
| RT | 1 | No meaningful choice | No |

Verify these observations on current main before implementation. Do not describe runtime loss as independently reproduced until actually demonstrated.

## Product contract and implementation
1. **Remember the current tab independently per workflow across normal App restart.** IV and 3ω should behave like XY. Reuse TabRenderManager and the existing shared interaction snapshot/coordinator, not a new state management layer. Workflows declare valid tab IDs/defaults and business content, not their own persistence policy.
2. Persist active tabs by workflow through one shared capture/restore representation and one change-notification entry. A workflow-keyed snapshot representation is the preferred minimal route; preserve compatibility with the legacy XY snapshot field (read old snapshots correctly, define precedence if both representations are present, avoid two competing authoritative copies). Preserve existing analysis-pack semantics and all other persisted fields. Missing or invalid tab IDs must fall back safely to the workflow's valid default. Restoration must not emit unnecessary writes or trigger unintended analysis.
3. Consolidate the tab-switch notification/flush policy at the existing shared boundary. Remove the reported unreachable RT callback if confirmed unused; update IV's session-only comment and other outdated contracts. Do not add per-workflow flush wrappers, synchronous disk writes for every click, or a new global activeTab. Single-tab AHE/RT should remain behaviorally unchanged. Inventory RSM/AFM consumers of shared facilities and preserve their behavior; no broader redesign.
4. Verify normal shutdown including Cmd-Q with a pending debounced interaction write using an isolated profile/fixture and actual App lifecycle. App currently reportedly flushes on loss of active state, but whether that suffices for Cmd-Q is unverified. If a last-change loss is reproduced, fix it at the common lifecycle/persistence boundary within this PR. If not, report the evidence and avoid redundant hooks or speculative writes. No new crash-durability guarantee.

## Acceptance
- Trace the real existing shared state manager, capture/restore, event callback and write/flush paths; briefly report before/after ownership.
- For XY, IV and 3ω, use production selection/capture/restore paths to verify a valid non-default tab survives restart/restore, including rapid switches and independent selections for different workflows. Confirm old XY-only snapshot compatibility, missing/invalid values and precedence of any legacy/new representations. Establish an old/new discriminating regression for IV/3ω missing active-tab persistence.
- For single-tab AHE/RT, verify defaults, no regression or meaningless save requests; do not invent non-default tabs. Validate common policy once, then narrow consumer integration checks. Preserve unrelated snapshot fields, normal selection/render behavior and intentional user edits. Isolation here means active-tab state; broader chart style isolation is tracked separately.
- Record actual Cmd-Q test conditions/results, including pending-write case, and any limitations. Do not substitute static inspection for the requested shutdown check. Use authorized isolated data; never overwrite production library data.

## Out of scope and delivery
The adjacent static findings that local chart styles may be merged across workflows and that legend position persistence appears incomplete (XY/3ω vs IV/AHE/RT) are tracked separately in #284. Prioritize style isolation next, after determining which settings are explicitly global versus workflow-local. Do not change either style or legend snapshot semantics in this PR except to preserve existing unrelated fields. Keep Gallery deletion, Clear Selected, unused controls, P4 XY, and mobile attachment design #263 out of scope. Report any actual separate defect to existing #284/TASK_BOARD.

Register applicable checks up front, use targeted diagnostics and current Deliver final exact-HEAD verification. Apply product version/build and applicable user-facing acceptance policy, no-release only if applicable. Report changed behavior, compatibility evidence, shutdown evidence and limitations. Update existing TASK_BOARD; mark #284 tab item complete only after verified merge. Keep Draft until implementation acceptance. No extra management layer, broad refactor, extra approval stages or unnecessary repeated verification.
