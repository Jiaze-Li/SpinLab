# SpinLab agent instructions

SpinLab is a macOS research app. A Sample connects raw measurements, standardized data, analysis and results. Find rule owners in the [document map](docs/DOCS_MAP.md). Follow global personal restrictions and any stricter project limits.

## Scope and permissions

- Respect the user's scope, stage and opt-outs. Questions, feasibility checks, design discussions and read-only investigations alone never authorize implementation. Design PRs grant no implementation authority, even after merge. Mark unresolved product or scientific choices as unapproved. An explicit Draft-only request stops at the Draft.
- Jack decides product direction, scientific definitions, scientific or data semantics in specs and changes to architecture rules. Get explicit approval for these, official Library writes (including existing growth conditions), changes to the real Rules Book, major releases and the `architecture-approved` label. Never edit Library files directly. Use the [Rules workflow](docs/architecture/rules/RULES_AUTHORING.md).
- For an authorized implementation, fix or delivery, the lead handles edits through PR, review fixes and gated merge unless scope limits it. Keep one writer per change. Delegates never merge. Check the issue, dependencies, acceptance and linked findings first. Wait for prerequisites. Track work in issues, creating one if absent. Jack sets priorities on [#323](https://github.com/Jiaze-Li/SpinLab/issues/323). Aim to keep process work within 20% of effort. Prioritize it only for delivery blockers, scientific correctness or data safety.
- Fix and verify small related problems in scope. Link each deferred finding and trigger in both the PR and receiving issue. The originating lead remains responsible until pickup is confirmed or a concrete blocker is reported. A link or launch alone leaves work pending. On trigger, check HEAD, fix within scope, retest and update both records.
- Track each debt as a separate `tech-debt` issue with a reconsideration trigger. Keep status, priority and migration progress there alone. Link debt-related TODOs to their issue. Verify against HEAD, update or close resolved issues and correct stale docs in the same change.

## Scientific work

Read [Scientific Operations](docs/SCIENCE_OPERATIONS.md) for measured data, next measurements and topic work. Respect its [write and sync limits](docs/SCIENCE_OPERATIONS.md#boundaries).

- Before analyzing measured data run `SpinLab --inbox-agent tool list`. Use the matching [analysis tool](docs/ANALYSIS_TOOLS.md) even when unnamed. Never substitute your own calculation, fit or visual judgment for a covered result. If unavailable, disclose that and stop. Only analyze independently when no tool covers the question. Separate 【SpinLab 计算】 with result ID and tool wording from 【AI 分析】 with your interpretation.
- For “which samples?” use [screening](docs/SCIENCE_OPERATIONS.md#which-samples) through `SpinLab --inbox-agent analyze screen`. Never select by eye, file inspection or a custom script. Include the `screen-…` run ID. Name missing conditions and stop. For a topic use `topics show` and its exact `screeningTasks` with `topics screen`. Review before joint approval and submission via `topics submit --draft … --approve <label>`.

## Architecture rules

Follow the [six layers](specs/02_STRUCTURE.md) and [area boundaries](docs/architecture/INDEX.md). Keep data flowing forward. See the [project overview](docs/README.md) for product context.

1. **Read.** [Inbox](docs/architecture/inbox/INDEX.md) suggests identities from filename, nearest folder, then outer folders. Leave unknowns blank. Show conflicts under [product rules](specs/01_PRODUCT_RULES.md). Preconfirmation never expands agent permissions.
2. **Archive.** Preserve original bytes and stable IDs. Store confirmed Sources, standardize eligible Datasets without scientific processing, retain Source-only cases per [data rules K1–K13](specs/03_DATA_MODEL.md). Reject legacy or mixed libraries without writing or migrating. Add formats via adapters and mappings under the [table contract](specs/07_MEASUREMENT_TABLE_FORMAT.md). Check active revisions and actual behavior in the [Library](docs/architecture/library/INDEX.md) before changing storage.
3. **Compute.** One independent calculation per measurement type. No UI state or last-used defaults. Use the [analysis package](Analysis/README.md) for new tools.
4. **Plot.** Keep values intact. Use the shared pipeline and [plot rules](specs/05_PLOT_RULES.md).
5. **Call.** CLI, Workbench and automation share computation and drawing. Check parity. Add new analysis through [agent commands](docs/architecture/inbox/AGENT_CLI.md). Keep the existing [Workbench](docs/architecture/workbench/INDEX.md) for verification and adoption. Follow [workflow guidance](docs/architecture/workbench/ADDING_WORKFLOW.md) where applicable.
6. **Save.** One save path per result. Saving plots never adopts results. Require user confirmation.

## Adding Swift code

- Reuse existing entry points. Consolidate behavior on its second occurrence. Give new features their own folders. Keep small extensions with their owner. Extract SwiftPM modules only for cross-program reuse.
- Follow `scripts/architecture_rules.json`. Register new folders and workflows in the same PR. Area additions or removals, layer reordering and folder layer changes require `architecture-approved` with explicit consent in this conversation. Keep reverse dependencies and rule exceptions empty. Access App only through `<Area>AppContext` protocols implemented in App. Keep `SpinLabScreening` dependency-free. Expose cross-module declarations with `package` and give externally constructed structs an explicit `package init`. Keep dependencies downward through available UI → State → Logic → Storage layers. Describe each new file's responsibility in one line. Run `python3 scripts/check_architecture.py` and `python3 scripts/check_file_size.py`. Files and types over 800 lines may only shrink.
- Delete unused declarations and their exclusive dependencies together. Test-only references count as unused. Run `python3 scripts/check_unused_code.py` on macOS. Never weaken checks. Baselines, grandfathered docs and the unused-code allowlist may only shrink. Tighten after cleanup. Keep Planned issues open until the PR that marks each check Enforced. Premature closure fails Docs Guard across the repo. Register baselines and their issues targeting zero with Docs Guard.
- For UI changes read [UI rules](specs/04_UI_RULES.md) and use `AppSpacing`, shared text roles, `AdaptiveSheet` and `CollapsibleSectionHeader`. Run `./scripts/check_ui_rules.sh`. For [Workbench controls](specs/06_WORKBENCH_CONTROLS_UI.md) run `./scripts/check_controls_contract.sh`. Keep common and plot controls out of workflow-specific code.
- During fixes and checkups look for errors that vigilance alone prevents. Prefer removing the failure mode, then deterministic checks, guidance and manual review in that order. Reuse existing checks. This grants no extra authority. Use `python3 scripts/architecture_checkup.py --status` and follow the checkup issue, including [GUI replay](scripts/gui_validation/README.md#replay-of-the-three-required-flows-at-each-checkup).

## Architecture checkups

Keep product work first except for safety issues. Docs Guard blocks every PR when a checkup has been open or a review marked due for more than seven days.

Use a fresh context. Trace one real flow end to end, or two for batches over 30 PRs. Recover missed and unclaimed triggered work, audit missed merge gates and resolve stale issues against HEAD. Compare baselines and rework after first Ready across batches. Investigate repeated causes and unexpected full reviews. Compare time and weighted tokens only on the same basis. Treat unavailable records as unverified. Report with `<!-- checkup-report -->`, open a debt issue per finding and close the checkup. Reserve new area rules for recurring or serious failures. Identify a preventive check and obtain approval before changing rule lists.

## Testing

For a new feature or a bug fix, write the test from the requirement first and see it fail, then implement. Before merging a change that reads, moves or plots data, run it on copies of real files and compare the outcome with the original values. Leave the originals untouched and keep the data out of public PRs. Wording and layout changes are exempt from both.

Follow the [test lifecycle](docs/architecture/TESTING_STRATEGY.md#test-suite-lifecycle) before changing tests. Identify failure category, owner and tier. Use [test selection](docs/architecture/TESTING_STRATEGY.md#test-selection-rule) and [closeout scope](docs/architecture/TESTING_STRATEGY.md#closeout-scope) to decide checks. Run focused tests during development.

Skip GUI automation for non-GUI tasks. Use [GUI acceptance](scripts/gui_validation/README.md#choosing-the-minimum-sufficient-verification) for changed release or publishing authorization, result adoption and irreversible deletion steps. Run `spinlab-gui-validation` through enqueue, run and check with the candidate bundle and [isolated Tart guest](docs/architecture/ISOLATED_LAUNCH.md) with synthetic fixtures. Keep blocked jobs queued. Never fall back to the host or create a host authorization record. Disclose untested desktop interactions.

## Documentation

Keep `CLAUDE.md` as a one-line import of this file. Give each rule one home.

| Rule | Where it belongs |
|---|---|
| Violations the system can prevent or detect | Code, CI or tests |
| Knowledge specific to a task | Topic docs, including product, data and UI specs and area architecture docs |
| Permissions, intent and responsibilities agents cannot infer | `AGENTS.md` |

Separate targets from implementation. Write in English. Keep task records in issues or PRs and historical references in [History](docs/HISTORY.md). Never publish personal chats, credentials or unpublished data.

Update affected docs and links with changes. Run `python3 scripts/check_docs.py` for docs, renames and deletions. Follow the [map](docs/DOCS_MAP.md) for affected code, documenting each unchanged file's reason. Before Ready run `python3 scripts/check_docs_map.py --pr NUMBER` with complete history on clean pushed HEAD. Repeat after changes to head, base or description. A static pass alone cannot verify a PR. Keep goals, acceptance, scientific constraints and behavior changes outside `pr-bot:report`. Put reasons and timings inside it but outside `pr-bot:verification`. Register new docs in the map and justify why existing docs cannot serve.

## Default delivery

1. Obtain independent read-only review for designs, substantive proposals, explicit review requests and established projects without a review bot. Record reviewer, revision, findings, decisions and conclusion. Repeat for substantive changes, up to three rounds unless authorized. An absent run of a configured bot still requires bot review. Missing review stays incomplete.
2. Use `python3 scripts/open_pr.py --title TITLE --body-file FILE` for a Draft. Never bypass it with `gh pr create`. Include `Closes #N` or `Refs #N` and follow [versioning](#versioning). Before Ready verify scope, quick evidence, docs and pushed CI. List pending slow checks. Check description edits with `--check` before applying them. Known failures block Ready.
3. Address all review findings and record dispositions. Repeat affected checks and review after new commits. Run required full suites once after review. Preserve commands, inputs, environment, outputs, skips and evidence for the exact SHA.
4. Before merging, verify the open Ready PR head equals the clean verified commit. Require pr-bot `READY` for that SHA, all required checks passing, and Jack's confirmation for reserved decisions and user-assigned acceptance. Audit actual outputs. Post the [acceptance map](docs/architecture/TESTING_STRATEGY.md#evidence-of-required-tests) starting with `<!-- agent-delivery:acceptance-map head=<full SHA> -->`. Require `python3 scripts/delivery_evidence.py NUMBER` to exit 0. Stop for changed head or missing, stale or unverifiable evidence. Never bypass protections.
5. Squash each PR in dependency order so the updater sees one merged commit per PR. Never stack multiple dependent large cleanup PRs. Merge main into dependent branches after their base lands. Close issues finished by a `Refs` PR or incidental fix with a one-line reason and remove completed roadmap entries.

## Change closeout

Keep bundle inputs in `scripts/app_build_state.sh` aligned with everything the build compiles or copies. Test decision changes with `bash scripts/test_app_build_state.sh --closeout`.

After code changes run `./scripts/check_required_actions.sh`. Build the isolated debug bundle only when required. Agents never install the app, repeat local cleanup or publish the website from a checkout. Never trigger update jobs or set owner or force-install variables. Verify the merge without waiting for or rerunning CI on main. Leave installation to local jobs. Distinguish merged, installed and published states. A merge or build difference alone proves neither installation nor failure. For update questions check the installed version, source commit and both `spinlab-update.log` and `spinlab-closeout.log` under `~/Library/Logs/`. Report usable results, gaps, material risks, [held updates](docs/WEB_LIBRARY.md#held-updates) and actions only Jack can take. Preserve exact outputs in authorized records. Record installed version and build or pending or inapplicable status. Omit private paths and sensitive output from public evidence.

## Versioning

Keep version rules here. Branch names have no version meaning. Never rewrite historical versions before v5.6.0. Only main may use the `version-bump` environment. Its deploy key is the only non-admin bypass of main protections.

Never edit `AppVersion.swift` in a PR. For docs/CI-only changes use `--label no-release` and omit the version line. Otherwise include exactly one `Version: patch - <why>` line, choosing the highest applicable level. Fixes use patch and new visible capabilities use minor. Reserve major for required Library migrations or fundamentally new use. Summarize it in one sentence and obtain Jack's explicit approval in this conversation plus `major-approved`. A label alone cannot establish consent. The release workflow bumps and tags main.
