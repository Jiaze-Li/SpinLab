# SpinLab Overview

This is SpinLab's overview for people: what SpinLab is, how data flows, what each screen does, and pointers to the authoritative document for each topic. Apart from the product principles in §5, this page defines no rules; rules live in `specs/`, and where the two disagree, `specs/` wins. For the overall layers and what each one owns, start with [specs/02_STRUCTURE.md](../specs/02_STRUCTURE.md).

## 1. What SpinLab Is

A macOS research app: it takes in measurement files, confirms which sample each belongs to, archives them into the Library, and then lets you view plots, analyse and save results. The central object is the **Sample**.

Typical use: after measuring 3ω for a batch of samples on the PPMS, bring the data to the Mac; SpinLab puts each file on the right sample and device, then you view plots for the whole batch and for single samples and compute results such as α and β. You can also ask an AI agent in this repository what the batch shows and what to measure next (§6).

## 2. Core Objects

Details and invariants (K1–K13) are in [specs/03_DATA_MODEL.md](../specs/03_DATA_MODEL.md).

| Object | Example | In one sentence |
|---|---|---|
| Batch | PN120 | One growth |
| Sample | PN120 - b STO(001) | Batch + substrate (treatment, material, orientation); its ID never changes |
| Device | 0deg, 30deg | A device on a Sample |
| Source | One original file | Stored as is, never rewritten |
| Dataset | One standardised table | Each Dataset has exactly one Source; one Source can be cut into several by test condition (format in [specs/07](../specs/07_MEASUREMENT_TABLE_FORMAT.md)) |
| Plot | RAHE · 0deg | A formal plot saved into the Library |
| Sample Result | α, β, Hc | Each result definition has only one current confirmed value |

## 3. How Data Flows

Import → confirm → archive → view plots → analyse → save (product rules in [specs/01_PRODUCT_RULES.md](../specs/01_PRODUCT_RULES.md)). This maps to the six layers: read, confirm and archive, compute, render, callers, save; see [specs/02_STRUCTURE.md](../specs/02_STRUCTURE.md).

1. **Measure**: the PPMS (a Windows program in another repository) writes one folder per run, with CSV files and logs.
2. **Import**: drag files or folders into the Inbox. SpinLab reads Sample, Device and measurement type from the file name and the folder names above it, never from inside the data file; the nearest level that states a value decides (order of precedence in specs/01).
3. **Confirm**: values read this way are only suggestions and count only after the user confirms them. When a value cannot be read or conflicts, the user chooses; nothing is guessed.
4. **Archive**: confirmed files are stored in the Library as Sources, then standardised into Datasets by measurement type.
5. **View and analyse**: view a sample's data and plots in the Library and analyse in the Workbench; results are saved as Plots or Sample Results.

### Adapters and Mappings

Each file format has an **adapter** that reads the file: `.ibw` (AFM), `.dat` (PPMS), `.lvm` (lock-in), `.txt` (RSM), `.csv` (generic delimited text); see `Sources/SpinLabApp/Library/Assets/MeasurementTableAdapters.swift`. What each instrument's columns mean is described by a **mapping** in the Rules Book (for example 3ω's SR830 CSV); the default mappings are in [docs/architecture/spinlab/rules/](architecture/spinlab/rules/README.md). A new instrument format adds only an adapter and a mapping and does not change the standard table format.

## 4. Screens and What They Are For

| Screen | What question it answers | Details |
|---|---|---|
| Inbox | Which sample does each of these files belong to? Which ones need my confirmation? | [Inbox architecture](architecture/inbox/INDEX.md) |
| Rules (separate window, opened from the Inbox) | How file names are split, which workflow a file belongs to, units and mappings | [Rules architecture](architecture/rules/INDEX.md) |
| Library | What was measured for this Batch / Sample, and which plots and results does it have? | [Library architecture](architecture/library/INDEX.md) |
| Workbench | Analyse, plot and compute results from this data by hand (kept as a fallback; new analysis features go to the agent command line, [specs/02](../specs/02_STRUCTURE.md) §6) | [Workbench architecture](architecture/workbench/INDEX.md) |
| Publish | Publish selected data to the Web Library | [Publish architecture](architecture/publish/INDEX.md) |

Screen rules: [UI](../specs/04_UI_RULES.md), [plots](../specs/05_PLOT_RULES.md), [Workbench controls](../specs/06_WORKBENCH_CONTROLS_UI.md).

## 5. Product Principles

The key rules are listed once in [CLAUDE.md](../CLAUDE.md), each pointing to the document that owns it. Jack's standing product principles behind them:

- SpinLab is a research tool: information density over decoration, and as few clicks as safety allows.
- What you see is what the app is set to: every rule, including rarely changed ones, is visible and editable in the app; no hidden configuration.
- No silent behaviour: when SpinLab decides something, the user can see why.

## 6. Automation

Finish the analysis of each measurement type first (one compute entry point per type, [specs/02](../specs/02_STRUCTURE.md) §3 and §5); automation builds on it.

Automation is not a second plotting pipeline but another caller of the compute entry point ([specs/02](../specs/02_STRUCTURE.md) §2): after an import commits, it uses the preset the user saved in the Workbench to call the same computation and plotting as manual analysis, then saves the Plot into the Library through the same entry point. One runner, `Sources/SpinLabApp/Workbench/Shell/Logic/AutoPlotRunner.swift`, serves every workflow that plugs in; AFM and 3ω do. Saving plots automatically does not mean adopting results automatically: Sample Results such as α and β are still confirmed by the user.

Intended use: the researcher asks an AI agent started in this repository (Claude, Codex or another) a research question, for example "analyse the latest 3ω batch and tell me what to measure next", and first gets a local judgment with the evidence that could change it. How an agent does this is in [Scientific Operations](SCIENCE_OPERATIONS.md); extending it beyond 3ω is a target. SpinLab supplies identity, reading, units, formulas and deterministic plots, so numbers do not drift and can be rechecked; the agent chooses what to look at and explains; the researcher decides scientific meaning and what is adopted. What each agent command writes, and what may leave this Mac, is listed once in [Scientific Operations](SCIENCE_OPERATIONS.md#boundaries). In short: an AI research draft syncs to the private site without asking each time only inside the site, audience and data scope the researcher authorized beforehand, and stays on this Mac otherwise; every other write keeps its own confirmation, and adopting a finding is the researcher's. The judgment is delivered locally either way. The automatic plots above and the Web Library keeping the phone in step with the desktop ([Web Library](WEB_LIBRARY.md)) still run on their own. Manual analysis in the Workbench stays possible: the desktop app keeps its current screens as a fallback, and new analysis features are added to the agent command line instead ([specs/02](../specs/02_STRUCTURE.md) §6).

### Research Topics as a working record

**Product target.** Start a study from the terminal and return to one Research Topic on the private Web Library for the same physical question across batches. One lead agent interprets the evidence and coordinates any other analysis. The researcher should never have to relay messages or move reports. The Research Plan gives the question and intended scope. The Topic gives the current answer. Each substantive update preserves the evidence and reasoning available at the time. A new session should be able to explain what changed without chat history.

A study can start with a surprising **observation** or a **question**. Compare competing **hypotheses** against the strongest supporting and contrary **evidence**. Propose the **experiment** whose possible outcomes would most change the answer. State the narrowest defensible **conclusion**, including when the data cannot decide. A counterexample can reopen the question. These concepts can share existing records and need no fixed sequence of agents.

**Initial scope.** Start with 3ω analysis and its required controls (1ω X, 2ω Y, 3ω X). Any quantity that SpinLab cannot compute and verify automatically must stay explicitly marked as entered by the agent and unverified. Without crystallographic axis mapping evidence, conclusions remain limited to device-direction differences rather than crystal anisotropy.

| Reading order on the Topic page | What the researcher needs |
|---|---|
| Overview | Current answer, its scope, what changed and the main open question |
| Findings | Decisive raw and processed plots, counterexamples, provenance and gaps in coverage |
| Discussion | Alternative explanations, their predictions and what remains unresolved |
| Experiments | The most useful next measurement, how each outcome matters and which proposals the researcher has approved |

Group meeting slides and the paper remain long-term deliverables drawn from the same evidence. Maintain working figure outlines (`Manuscript` material) in existing Markdown or research records for now; a standalone Manuscript page, automatic PPT generation and paper generation wait until two rounds of real scientific analysis are evaluated. Keep planned figures distinct from measurements and exploratory trials separate from the standing synthesis.

**Enforcement target.** The scientific guide can suggest methods. SpinLab must enforce scope, input accounting, evidence provenance, optimistic baseline checks against concurrent overwrites, program-verifiable human approvals (an agent cannot produce a valid approval by text alone), carry-over or explicit closure of open experiments, adoption and publication at the entry points that perform those actions, even if a caller ignores the guide. Scripts may coordinate calls and verify outcomes. Distinguish data processed by software, evidence cited by the agent and findings adopted by the researcher. A successful save alone cannot establish that the page and its plots are readable. See [research commands](architecture/inbox/AGENT_CLI.md#research-topics-spinlabresearch-savev1) and [the website](WEB_LIBRARY.md#research-topic-pages) for current capabilities.

## 7. Document Map

| Topic | Authoritative document | Notes |
|---|---|---|
| Overall structure | [specs/02_STRUCTURE.md](../specs/02_STRUCTURE.md) | Six layers, the contract for each measurement type, which types do not match yet |
| Product rules | [specs/01_PRODUCT_RULES.md](../specs/01_PRODUCT_RULES.md) | Import, confirmation and archive behaviour |
| Data model | [specs/03_DATA_MODEL.md](../specs/03_DATA_MODEL.md) | Target model for new work; not all of it is implemented |
| UI, plots, Workbench controls | [04](../specs/04_UI_RULES.md), [05](../specs/05_PLOT_RULES.md), [06](../specs/06_WORKBENCH_CONTROLS_UI.md) | Each has one owning document |
| Standard table format | [specs/07_MEASUREMENT_TABLE_FORMAT.md](../specs/07_MEASUREMENT_TABLE_FORMAT.md) | Dataset format for all table-type measurements |
| How the code is organised | [architecture/INDEX.md](architecture/INDEX.md) | Then each region: Inbox, Library, Rules, Workbench, Publish |
| Answering research questions with an AI | [SCIENCE_OPERATIONS.md](SCIENCE_OPERATIONS.md) | Shared by Claude, Codex and AGY |
| AI entry point and key rules | [CLAUDE.md](../CLAUDE.md) | Read automatically when an AI opens the repository; engineering rules are in [AGENTS.md](../AGENTS.md), loaded with it |
| Task order and progress | [GitHub issues](https://github.com/Jiaze-Li/SpinLab/issues), pinned [roadmap #323](https://github.com/Jiaze-Li/SpinLab/issues/323) | Progress is not recorded in repository files |
| Repositories and web products | [ECOSYSTEM.md](ECOSYSTEM.md) | SpinLab, Web Library, Web Tools |
| Web Library | [WEB_LIBRARY.md](WEB_LIBRARY.md) | Templates, publishing, design principles |
| Phone write-back | [PHONE_WRITEBACK_CONTRACT.md](PHONE_WRITEBACK_CONTRACT.md) | Operation queue and field contract |
| History and reference | [HISTORY.md](HISTORY.md) | Fixed links to old material; reference only |
| Every document's job and the code it describes | [DOCS_MAP.md](DOCS_MAP.md) | Checked in CI; a code change brings up the documents that describe it |
