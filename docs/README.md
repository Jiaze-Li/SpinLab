# SpinLab documentation

This page is a **navigation index**, not a new contract or progress board. Read the smallest useful set of current documents. Historical designs do not override current task requirements.

## Start from the work you are doing

| Work | Read first | Then, as needed |
|---|---|---|
| New Sample-centred feature | [Data model](../specs/03_DATA_MODEL.md) → relevant brief in [execution/](architecture/spinlab/execution/README.md) | [Library](architecture/library/INDEX.md) and [Inbox](architecture/inbox/INDEX.md) architecture, actual code |
| Existing bug / refactor | [Architecture index](architecture/INDEX.md) → owning region | Relevant specs and tests |
| Workbench / plots | [Workbench index](architecture/workbench/INDEX.md) | [UI rules](../specs/04_UI_RULES.md), [plot rules](../specs/05_PLOT_RULES.md), [controls](../specs/06_WORKBENCH_CONTROLS_UI.md) |
| Inbox / archive behavior | [Product rules](../specs/01_PRODUCT_RULES.md), [Inbox index](architecture/inbox/INDEX.md) | [Library index](architecture/library/INDEX.md), [data model](../specs/03_DATA_MODEL.md) |
| Agent engineering / tests | [AGENTS.md](../AGENTS.md) | [Test strategy](architecture/TESTING_STRATEGY.md) and owning module |
| Web variants and export | [Ecosystem boundaries](ecosystem.md) | [Web Library](web_library.md), [design notes](WebLibraryDesignPrinciples.md) |

## One maintained owner per subject

| Subject | Source of truth | Scope |
|---|---|---|
| Approved new Sample-centred data model and safeguards | [specs/03_DATA_MODEL.md](../specs/03_DATA_MODEL.md) | Target for new work; not proof of current implementation |
| Sample task requirements, order and dependencies | [Execution README / briefs](architecture/spinlab/execution/README.md) | One brief per task; task progress is elsewhere |
| Task order, progress and technical debt | [GitHub issues](https://github.com/Jiaze-Li/SpinLab/issues); pinned [roadmap #323](https://github.com/Jiaze-Li/SpinLab/issues/323) | No progress or debt tracker in repository files |
| Current implemented architecture | [Architecture index](architecture/INDEX.md) and region documents | Verify against actual Swift when touching code |
| UI and figures | [specs](../specs/) | Global UI, plot typography and Workbench controls have separate owners |
| Common Agent rules | [AGENTS.md](../AGENTS.md) | [CLAUDE.md](../CLAUDE.md) is a compatibility pointer |
| Scientific research and past design rationale | [Historical design index](architecture/spinlab/README.md) | Reference, not an implementation mandate |

## History and task material

[D2/D4/D5 decision drafts](architecture/spinlab/README.md) preserve scientific examples and domain reasoning, but are not automatically binding on current implementation. Task briefs, designs, audits, evidence and handoffs live in PRs and GitHub issues, not in the working tree (see [AGENTS.md](../AGENTS.md) › Documentation); older ones are in Git history.

Further reference: [developer philosophy](philosophy.md).
