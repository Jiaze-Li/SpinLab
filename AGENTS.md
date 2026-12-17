# Agent Instructions

Purpose: make repository-wide engineering constraints automatically discoverable for Claude, Codex, and other agents working in this repository.

Start with [CLAUDE.md](CLAUDE.md): one page with SpinLab's structure and key rules, each pointing to the document that owns it (Claude loads it automatically, and it loads this file). This file holds the engineering mechanics: where code goes, checks, tests, docs and versioning. Product and data requirements belong to the owning specs; task requirements belong to the task's PR or issue.

## Default delivery

For a clear request to implement, fix or deliver a change, explicitly invoke the `deliver` skill by default, even when the user omits its name. This includes an approved goal that authorizes implementation. A dispatched worker stays in its assigned role and never starts a second controller. If the skill is unavailable, report the blocker and do not silently switch workflows.

Respect the user's scope, stage and opt-outs. Questions, feasibility checks, design discussions and read-only investigations alone never authorize implementation. An explicit Draft-only request stops at the Draft.

## Workbench controls

- Every measurement type follows the layers and the per-type contract in `specs/02_STRUCTURE.md`: its calculation is one page-independent computation entry in `Workbench/Workflows/<Type>/Logic/` (like `AFMPlotComputation`), and the Workbench page only calls it, with a parity test.
- Any change to Workbench controls (Common / Plot / Workflow Specific, responsive layout, adding a workflow or Plot Mode) must follow `specs/06_WORKBENCH_CONTROLS_UI.md`. Run `./scripts/check_controls_contract.sh`; do not re-implement Common/Plot controls inside a workflow.

## UI changes

- Before adding or changing any screen, sheet, dialog or control, read `specs/04_UI_RULES.md` (spacing scale, text roles, sheet sizing). Use `AppSpacing` tokens and `WorkbenchUIStyle`/`AppFontScale` text roles; reuse `AdaptiveSheet` for form sheets and `CollapsibleSectionHeader` for section disclosures instead of writing new height logic or `DisclosureGroup`; never bare numeric spacing, `.caption`/`.footnote`/`.subheadline` readable text, or a fixed sheet height.
- Run `./scripts/check_ui_rules.sh`. It scans the UI directories listed in `UI_SCOPE` of `scripts/ui_rules_check.py` and compares them with the recorded baseline in `scripts/ui_rules_baseline.json`: a count may only go down. Never raise the baseline to make it pass. After cleaning old code, tighten it with `./scripts/check_ui_rules.sh --update-baseline`.

## Feature and architecture work

- For **Sample-centred new-model work**, read `specs/03_DATA_MODEL.md` (the data model) and the task's issue/PR. For unrelated fixes, use `docs/architecture/INDEX.md` and the owning region instead.
- The current task's PR/issue defines its authorized scope, stage, domain constraints and acceptance. A design PR does not authorize feature implementation; unresolved product/scientific choices must remain explicit and unapproved. Deliver owns the common task workflow, review, delivery mechanics and user-facing reporting. SpinLab defines project-specific checks and acceptance evidence, not a parallel reporting policy. Historical ReviewLoop commands in old briefs are not current tool requirements or approval gates.
- New-model rules describe an approved target, not proof of current Swift implementation. Check existing behavior before changing legacy storage or compatibility.
- Task order, progress and status live only in GitHub issues; the pinned [roadmap issue #323](https://github.com/Jiaze-Li/SpinLab/issues/323) lists the order. Do not start a task whose prerequisite issues are still open.
- Every PR description names its issue: `Closes #N` when the PR finishes issue N (GitHub closes it on merge), `Refs #N` when it is only part of it. Docs Guard fails a PR that names none (`scripts/check_pr_issue_link.py`; editing the description re-runs it), so work without an issue gets one first. When a `Refs` PR turns out to finish the issue, or a PR fixes another issue in passing, close that issue with a one-line reason. Update the roadmap issue if the order changes. If the work changes a data-model rule, change `specs/03_DATA_MODEL.md` in the same PR.
- Anything found but not fixed in the current PR (bug, risk, tech debt, follow-up task) gets its own GitHub issue (`bug`, `tech-debt` or `enhancement`) before handover, linked from the PR; never leave it only in chat, a PR comment or a doc. A new task goes into the roadmap issue in its place. Agents open these issues and update the roadmap without asking; ask Jack only when the order or scope changes product direction. `scripts/check_roadmap.py` (Roadmap Guard workflow) labels any open issue that is neither in the roadmap nor `tech-debt` as `未排期` until it is added.
- Old audits, the D2/D4/D5 decision drafts, and the completed task 11 execution pack are listed in [docs/HISTORY.md](docs/HISTORY.md) as permalinks: scientific and historical reference only, never current constraints. Where they disagree with a spec, the spec wins.

## Adding Swift code

The directory is the owner: a file belongs to the area whose folder it is in. `scripts/architecture_rules.json` is the only record of areas, allowed sub-folders, layer order and workflows; `python3 scripts/check_architecture.py` enforces it and its messages say how to fix a failure.

1. Put the file in the owning area's folder (`UI/`, `State/`, `Logic/`, `Storage/` as the area allows); a file named after a workflow goes under `Workbench/Workflows/<Workflow>/`. A lasting new folder or workflow is added to the rules file in the same PR. Adding or removing an area or changing the layer order needs the `architecture-approved` label, which, like `major-approved`, is added only with Jack's explicit say-so in the current conversation.
2. Dependencies point downwards (`Shared/Core` → `Shared/Domain`, `Shared/UI` → `Rules` → `Library` → `Inbox` → `Workbench` → `Publish` → `App`). There are no reverse dependencies: the rules record `governance_complete: true`, and the reverse-dependency baseline `scripts/architecture_baseline.json` and the rules' exceptions are empty and stay empty (the check fails otherwise). When the check reports an upward use, move the type down to the layer that owns its data or grammar, or invert the dependency with a protocol declared in the using area; never add a baseline entry or exception.
   An area that needs something from App declares it in its own `<Area>AppContext` protocol (for example `Sources/SpinLabApp/Library/UI/LibraryAppContext.swift`), which `Sources/SpinLabApp/App/SpinLabAppState+AreaContexts.swift` implements; views read it with `@AppContext private var appState: any <Area>AppContext`. Area code never names `SpinLabAppState` or other App types.
   Inside an area the same holds between layers: UI → State → Logic → Storage (over the layers the area has): no reversed layer, and no skipped layer for a type that does work: a class, actor or protocol, or a struct or enum whose name ends in Service/Store/Resolver/Loader/Parser/Coordinator/Manager/Scanner/Writer/Reader/Importer/Exporter (other structs and enums of a lower layer are data and may be passed up). Every folder of an area declares its layer in the rules (`sublayers`, `workflow_sublayers`), or is a `shared_dirs` folder with a reason (it sits below every layer of its area and uses none of them); an area with no such layers gives an `unlayered_reason`. A new folder without a layer fails the check. Existing in-area violations are in `scripts/architecture_layer_baseline.json`, which only shrinks; when the check reports one, call through the in-between layer's entry point, move the code to the right layer, or invert the dependency with a protocol. Changing an existing folder's layer needs the `architecture-approved` label.
   `Shared/Core` and `Shared/Domain` are the SwiftPM modules `Sources/SpinLabCore` and `Sources/SpinLabDomain`, so the compiler also refuses any dependency of theirs on a higher layer. A declaration in them that another module uses is `package`, a struct that another module constructs needs an explicit `package init`, and a file that uses them imports the module (`@testable import` in tests).
3. The Architecture Guard workflow runs `main`'s copy of the check on every PR and is a required check on `main`, so a change cannot relax the check applied to itself. Install the local pre-commit hook with `./scripts/install_git_hooks.sh`; it runs this check and the Workbench Code Map check on the staged snapshot.
4. When adding/removing/renaming `Sources/SpinLabApp/Workbench/{Shell,Workflows}/**/*.swift`, update `docs/architecture/workbench/SHELL_BLOCKS.md` under `## Code Map` (one backticked source path and one short stable responsibility per entry) and run `./scripts/verify_architecture_code_coverage.sh`.

## Architecture rules

The seven project-wide rules are listed in `docs/architecture/INDEX.md` under **Architecture Rules**. Every row there has exactly one status: **Enforced** (the named checks run in CI), **Planned** (an open issue on roadmap #323 says when it is done) or **Checkup** (no automated check; only the periodic checkup looks). `scripts/check_docs.py` verifies this: an Enforced check must exist and be run by a workflow, and a Planned issue must exist and be open (in CI through the GitHub API; offline it says it skipped this). When a Planned check is built, mark its row Enforced and close the issue in the same PR; a Planned issue closed any other way fails every PR's Docs Guard until the row is fixed.

- **Before building a feature, look for an existing implementation** of the same behaviour and use it through its entry point. When the same thing appears a second time, converge it into one place in that PR instead of copying it.
- **A new feature starts as its own block** (rule 3): its own folder (and, once issue #341 is done, its own SwiftPM module), using existing parts only through their entry points. Do not grow an existing large file or store to hold it; a small extension of an existing feature stays in that feature's folder. `python3 scripts/check_file_size.py` (run by the Architecture check) enforces the size part: a Swift file, or a type counted as its main file plus all its Type+Xxx extension files, over 800 lines may only shrink; never add or raise an entry in `scripts/file_size_baseline.json`, and after shrinking one run `--update-baseline`.
- **No leftovers** (rule 6a). `python3 scripts/check_unused_code.py` (macOS, needs Periphery: `brew install periphery`; run in CI by Controls Contract Guard) reports types, functions and properties that no product code uses; code that only tests call counts as unused. Delete it, with whatever only it used, in the same PR; never add an entry to `scripts/unused_code_baseline.json`, and after deleting a recorded one run `--update-baseline`. Periphery cannot see code that only a script reads as text; such declarations are in `scripts/unused_code_allowlist.json` with a reason, a list that only shrinks.
- **Every baseline has an owner issue** (rule 6). Each "only shrinks" baseline (every `scripts/*baseline*.json` and the docs guard's grandfathered list) is listed in `BASELINE_OWNERS` in `scripts/check_docs.py` with the issue that clears it to zero. Docs Guard fails when a baseline file is not listed, and when a non-empty baseline's issue is missing or closed (in CI through the GitHub API; offline it says it skipped this). A PR that adds a baseline adds its entry and opens that issue; the checkup's numbers table names each owner.
- **Periodic checkup.** The Architecture Checkup workflow (`scripts/architecture_checkup.py`) opens an `architecture-checkup` issue after every 15 PRs merged into `main`, with the current baseline numbers and a list of open issues that may be stale (a PR merged since the previous checkup mentions them, or they have been idle 14 days; the roadmap and the issues Docs Guard keeps open are left out). Whoever takes it works in a fresh context from a whole-project view, compares the numbers with the previous checkup, verifies each listed issue against `HEAD` and closes the stale ones with a one-line reason (a duplicate points to the issue it repeats; ask Jack only where closing changes product direction), posts the report as a comment (naming what was closed), opens one `tech-debt` issue per problem found, and closes the checkup issue. An open checkup issue comes before every other task and needs no roadmap entry; while it is open no new one is opened, and once it has been open for 7 days Docs Guard fails on every PR until it is closed (the checkup itself needs no PR). Any open issue carrying `<!-- review-after-merges: N -->` is also reminded once and labelled `review-due` after `N` PRs merge into `main`, and fails Docs Guard if still open more than 7 days after being marked due.
- **How rules change.** The global rules cover new areas automatically; a new area needs no new list or document. Area-specific rules grow from problems, not in advance: when the checkup keeps finding the same kind of problem in an area, or one serious bug happens, ask "what check would have caught it?" and add a row to that area's `INDEX.md` under `## Area Rules` (same table and statuses, at most 5 per area; an area without problems has none). Delete rules that no longer catch anything. All rule rows together stay on one page (`check_docs.py` caps them). Adding, removing or rewording a rule needs Jack's approval of the list; how it is checked is the AI's call.
- **Division of work.** Jack states requirements and the properties to keep in product language, approves the rule list, reads checkup reports, and decides data/scientific meaning and product direction. The AI implements to those requirements without Jack prescribing paths, turns properties into checks, runs the checkups and proposes convergence. CI runs the checks and ratchets, so nothing depends on anyone remembering. Known limit: the rules cover code structure; whether the UI is pleasant to use still rests on Jack's acceptance (and issue #325).

## Testing

For real desktop GUI acceptance (screenshots, clicks, UI checks), use the shared `spinlab-gui-validation` skill from any agent harness. Its default backend is the Cua Driver CLI running in the background on the host, against a test bundle built from the delivered HEAD and the isolated synthetic fixture ([isolated launch](docs/architecture/ISOLATED_LAUNCH.md)); the repo harness lives in `scripts/gui_validation/` (use `scripts/gui_validation/replay.sh` and `scripts/gui_validation/verify_replay.py` for deterministic pure-scripted replay and objective verification, keeping screenshots organized for independent visual review). The UTM VM is a fallback only on Jack's explicit say-so and is never started automatically. Non-GUI work does not use Cua. The entry must not depend on Claude-specific instructions.

When adding, changing, moving or removing tests, or changing product behavior or contracts, follow the [Test Suite Lifecycle](docs/architecture/TESTING_STRATEGY.md#test-suite-lifecycle) rules. Review affected existing coverage and references in the same PR; do not accumulate obsolete checks or silently pass unverified tests.

Before fixing tests or changing test expectations:

- Read `docs/architecture/TESTING_STRATEGY.md`.
- Classify the failure before editing code.
- Identify the failure category, owner module, and test tier.
- Prefer targeted tests before full `swift test`.
- Do not turn test failures into broad architecture work.
- For Rules-dependent tests, prefer `RulesTestHarness` helpers:
  - `withBundledRules`
  - `withTempRulesBook`
  - `withTempRulesDirectory`
  - `withUnconfiguredRules`
- Treat full `swift test` (via `./scripts/run_full_tests.sh`, which wraps `swift test` with external hang diagnostics) as closeout, not first diagnostics, unless explicitly requested.

## Technical debt governance

- Technical debt lives only in GitHub issues labelled `tech-debt`, one issue per debt, each with an explicit trigger for reconsideration (for example: a third consumer appears, or a shared behavioral change requires synchronized edits).
- Before acting on a recorded debt, verify that it still exists against the current `HEAD`. Close or correct a stale issue rather than implementing it mechanically.
- Docs, source comments and PRs may describe architecture, invariants, rationale and findings, and may reference a debt issue. They must **not** keep their own debt status (Open, Deferred, priority, planned migration, Resolved). Persistent source `TODO` comments are implementation-local notes; when they represent tracked debt, reference the issue.
- When code resolves, supersedes or invalidates a debt, close or update its issue in the same change and repair any doc prose that became factually stale.

## Documentation

`scripts/check_docs.py` (CI: Docs Guard) enforces the location, link and path rules below and the architecture-rule statuses above; run `python3 scripts/check_docs.py` after changing docs or renaming/deleting files.

- **Task material stays out of the repository.** Briefs, designs, plans, audits, evidence, review notes and cross-agent handoffs go in the PR description, PR comments or a GitHub issue. A one-off prompt for another agent goes directly in the reply. The repository is public: no private chat, credentials or unpublished data there either.
- **Repository docs state current rules and architecture only**: `specs/` (product, data and UI rules), `docs/architecture/` (how the code is organised), this file (agent rules). Mark a rule as implemented or as a target; progress, dates and PR history do not belong in it.
- **Markdown lives only in the allowed locations** listed in `scripts/check_docs.py`. Prefer extending an existing document. A new file needs a sentence in the PR description saying what kind of document it is and why no existing one fits; widen the allowed locations only for a lasting new kind of document. The script's exception list only shrinks.
- **Links and code paths must be real.** When code renames or deletes a file, fix the docs that name it in the same PR. Name a removed file by its type or a commit permalink, not by its old path.
- **Deleting obsolete docs is pre-authorized.** Within the task scope, delete or merge completed briefs, audits, superseded designs and stale sections without asking, and fix the links to them (a commit permalink when the history still matters). A change to the *meaning* of a rule in `specs/` (scientific or data semantics) needs Jack to see the diff.

## Change closeout

Before running checks for any change, use [Test Selection Rule](docs/architecture/TESTING_STRATEGY.md#test-selection-rule) to plan diagnostics, review and final verification, and [Closeout Scope](docs/architecture/TESTING_STRATEGY.md#closeout-scope) to choose required acceptance (including whether full `swift test` is required). Deliver owns exact-HEAD check registration and delivery gates.

After any code change:

- Always run `./scripts/check_required_actions.sh`. It also runs `python3 scripts/check_unused_code.py` (Periphery) whenever `Sources/` or unused-code inputs change, and fails with `未运行` if Periphery is missing.
- If the output requires `./scripts/build_desktop_app.sh debug`, run that command; otherwise do not rebuild or reinstall. `scripts/app_build_state.sh` decides from the inputs that go into the app bundle, so docs, test and CI-only branches need no install. A new file or resource that the build compiles or copies must be added to its input list.
- The build refuses to replace an installed app that this checkout would roll back or cannot place (older state, another branch without the latest `main`, unknown source, higher major version). Update from `main` and retry. `SPINLAB_FORCE_INSTALL=1` needs Jack's explicit say-so; automatic steps never set it.
- If `Resources/WebLibraryTemplate/` or `scripts/export_static_library.py` changed, run `./scripts/publish_web_library.sh` within the applicable publication authorization and validation boundaries. If both desktop and web changes require actions, complete both.
- The real app is `/Applications/SpinLab.app`; no Desktop `SpinLab.app` bundle, symlink, or alias should exist.
- Retain the exact check output, changed areas, required actions and their completion status, installed app version and `CFBundleVersion`, Desktop-copy status, and applicable site result as traceable evidence in existing authorized records. Keep private paths and sensitive output out of public evidence; disclose missing verification.
- User-facing reporting follows [Deliver §6](https://github.com/Jiaze-Li/agent-delivery/blob/main/skill/deliver.md). Evidence requirements in task briefs and historical closeout checklists do not create a second mandatory chat-report format.

### Lightweight independent review pilot (#546)

From adoption on main until the next `architecture-checkup` after #524 opens or 30 days elapse, whichever comes first, the Deliver controller initiates one advisory review per user task, including tests and tooling. Start at the first usable result before merge, earlier if a step could mislead research, lose data or falsely pass acceptance. Check existing task and PR evidence first on resume. Reuse an equivalent independent review. Keep every PR's required checks and approvals unchanged.

- Give a fresh read-only reviewer only the original goal and constraints first. Before seeing the implementation, checklist or delivery report, state one consequential scenario and the expected observable result, including what happens next after success or failure.
- Then inspect up to three relevant excerpts from the candidate SHA or its evidence. Stop when sufficient. Only a concrete contradiction warrants one focused follow-up. No new GUI run or full rerun for this probe.
- Record the task, SHA, scenario, evidence, result, any manual handoff, extra wait, model calls and measured tokens (unknown if unavailable) in existing PR evidence. Distinguish defects from missing evidence. Zero findings are fine. Mark unavailable reviews as not run.
- Route confirmed defects through normal repair and recheck the failing scenario on the revised SHA. Across PRs, verify the complete user journey on the final candidate before closing the task. Recheck affected assumptions only, without restarting this review for each push or refactor.

At the next checkup compare all eligible tasks with completed and missed reviews, confirmed new findings, known misses, manual handoffs, rework and cost. Recommend keeping, narrowing or dropping the pilot. No automatic renewal.

## Versioning

This section is the single source of the version rules. Other places (version file comment, Version Guard messages) only point here.

- The app version lives in one place: `Sources/SpinLabCore/AppVersion.swift`. `build_desktop_app.sh` reads it; branch names never carry version meaning.
- **A PR never edits `AppVersion.swift`.** Main is bumped after each merge by the Version Bump workflow (`scripts/bump_version_after_merge.sh`), which also tags `main` with the same `vX.Y.Z`. So open PRs never conflict on the version. Docs/CI-only PRs use the `no-release` label and are not bumped.
- **Patch and minor are the AI's call; Jack does not decide them.** Patch = fixes only. Minor = a new user-visible capability (the workflow resets patch to 0). Mixed PR → highest level, bumped once. Ordinary UI changes or new features, however large, only bump the minor digit.
- **Every PR without `no-release` must contain one line** `Version: patch - <why>` (or `minor` / `major`) in its description; a `no-release` PR has no such line. Version Guard checks both and rejects an edited version file. The workflow reads the line from the merged PR, so fix the description before merging.
- The workflow pushes the bump with the version-bump deploy key, the only bypass besides admins on the `main` ruleset; its private key is the `VERSION_BUMP_KEY` secret of the `version-bump` environment, which only `main` may use. Without the key, the workflow fails and main keeps its version.
- **Major (first digit) needs Jack's explicit confirmation, every time.** It only moves when (1) a Library data-format change needs migration, or (2) the product gains a whole new way of being used. Before asking, state in one plain sentence what this major version is. The PR must then say `Version: major - <why>` and carry the `major-approved` label; without the label Version Guard fails and the workflow does not bump. The AI uses Jack's GitHub account, so the label cannot prove approval by itself: never add it without Jack's explicit say-so in the current conversation.
- Versions before v5.6.0 are historical and inconsistent; do not rewrite them.

## Usage assumptions

- SpinLab is used by a single person, so concurrent writers to the same Library (two people editing one batch at once) are out of scope. Do not add locking or cross-writer conflict handling for it.
- **Exception to the no-locking rule above:** the existing **same-machine, same-Library process write lease** (`LibraryWriteLease`, Task 3) that makes a second SpinLab instance read-only is intentional. It is not multi-user conflict coordination; keep it.
- A Batch ID is never reused for a different batch: once a batch number such as PN100 has been used, it is not created again later. Review findings that depend on a reused or colliding Batch ID are out of scope.
- Keep the existing data-safety guards (path containment, fail-closed on unreadable Library, rollback on failed writes); these assumptions only remove the need for new multi-writer or batch-reuse handling.
