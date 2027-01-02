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

### Research Topics as a working record (target)

> **Target, not current behaviour.** The section below records the intended design for Research Topics. Current implemented commands and web pages are described in [research commands](architecture/inbox/AGENT_CLI.md#research-topics-spinlabresearch-savev1) and [the website](WEB_LIBRARY.md#research-topic-pages).

**Product target.** Build a research workflow that sustains one topic across months and multiple batches, rather than a one-off analysis of a batch of samples (samples serve as material to validate the structure). Final acceptance scenario: months later, reading the Topic page alone should explain why the question is studied, what was found, what was tried, what was ruled out, what is believed now, what the paper still lacks, and what to do in the lab next.

**Fix both ends, leave the middle open.** The format the researcher reads on the website and the format an AI agent submits are one shared contract: the agent submits items and changes, SpinLab checks and stores them, and the website renders those same items. Models, number of agents, analysis methods and discussion styles in the middle remain open to experiment without changing the contract. Work starts from the terminal using subscription agents calling existing CLI commands (no model API required); the terminal finishes with a single sentence stating what changed plus the Topic page link. In-page web chat is not built for now.

**Long-lived topic checklist (target).** Each topic maintains one long-lived numbered checklist: `Q` questions, `O` observations, `H` hypotheses, `M` experiments or troubleshooting (tagged as measurement, growth, or analysis troubleshooting), `C` conclusions and `F` planned manuscript figures. Evidence reuses existing `evidence` records, cited as `updateID + evidenceID` within the same topic; when an item's text is unchanged old evidence carries over automatically, and when text changes the AI must state which old evidence still applies. SpinLab assigns permanent non-reused IDs on save, resolving temporary names used to link new items within the same submission. Each AI update submits only new or changed items (carrying the read version for edits so concurrent edits to the same item are rejected while edits to different items are preserved); SpinLab merges them under the write lock into the next immutable update and generates the legacy `synthesis`. A partially overturned item splits into two: the old item is withdrawn with a reason and the still-valid part becomes a new item linked to it. The Research Plan remains one per Library and holds only background, goals and scope. Figure outlines (`F`) exist from the first day with missing data marked, allowing negative results, topic pivots, blanks and "cannot be decided yet".

**Initial scope.** Commit first to 3ω and its required controls (1ω X, 2ω Y, 3ω X). Any quantity SpinLab cannot compute and verify automatically stays explicitly marked as entered by the agent and unverified. Device angles stay recorded as written (for example `0deg`, `30deg`); AI drafts do not call them crystal axes. Automatic PPT or paper generation is not built for now, and SpinLab builds no second computation, plotting, publish or write-back channel.

| Reading order on the Topic page (target) | What the researcher needs |
|---|---|
| Overview | Single main question, why study it, current answer (from `C` answering the main question) and what changed last |
| Findings | Observations (`O`) with evidence and counterexamples; withdrawn items collapsed and linked to their replacements |
| Discussion | Hypotheses (`H`) with supporting evidence, contrary evidence, falsification conditions and a separate "Ruled out" section, plus conclusions (`C`) |
| Experiments | Split into "Lab work" (approved measurements and growths first, then proposed items in AI-suggested order labeled as such; the first item is the next lab action) and "Analysis troubleshooting" (listed separately, not taking the lab-action slot); completed and failed items stay collapsed |
| Manuscript | Planned figures (`F`) with used `O`/`C` and missing `M` |
| History | Which items each update changed and why, with past reports collected here |

Missing legacy content displays "not in original record" or "to be added". Every ID links to its related items. In the target layout, the Research page opens Topics by default, past reports sit inside `History`, `News` moves to a secondary entry, and no "research stage" field is added.

**Enforcement target.** The scientific guide advises methods; SpinLab checks presence, references and allowed state transitions only—never whether evidence is physically sufficient (the researcher decides that):
- **Evidence**: established `O`/`C` and supported `H` must cite evidence; conflicting items must cite both supporting and contrary evidence; ruled-out `H` must cite contrary evidence with a one-sentence explanation of why it meets the falsification condition.
- **Falsification**: new `H` must state what result would overturn it; a legacy migrated `H` missing one is marked to-be-added and cannot be ruled out until filled.
- **Approval and completion**: approval applies only to measurement and growth (not analysis troubleshooting) and comes only from the researcher on the web, carrying the viewed version and recorded as a single-item update authored by the researcher. CLI submissions cannot write `approved`, AI cannot cancel an approved experiment, and editing an approved experiment's substance reverts it to `proposed`. Until the web approval entry ships, `approved` is unavailable and other states work normally. Unapproved measurements/growths (and analysis troubleshooting) can still be marked `completed` with a Dataset (measurement), Sample (growth) or update carrying results (analysis troubleshooting).
- **Concurrency and migration**: SpinLab enforces lock-protected delta merges and per-item baseline rejection. Old updates stay readable unchanged; first migration must account for every item in the latest synthesis/next list and every earlier revised, overturned or withdrawn claim (mapped to an item or given a non-migration reason), and any free-text "approved" in old records becomes `proposed` with a note.

See [research commands](architecture/inbox/AGENT_CLI.md#research-topics-spinlabresearch-savev1) and [the website](WEB_LIBRARY.md#research-topic-pages) for current capabilities.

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
