# SpinLab Overview

This is SpinLab's overview for people: what SpinLab is, how data flows, what each screen does, and pointers to the authoritative document for each topic. This page defines no new rules; rules live in `specs/`, and where the two disagree, `specs/` wins. For the overall layers and what each one owns, start with [specs/02_STRUCTURE.md](../specs/02_STRUCTURE.md).

## 1. What SpinLab Is

A macOS research app: it takes in measurement files, confirms which sample each belongs to, archives them into the Library, and then lets you view plots, analyse and save results. The central object is the **Sample**.

Typical use: after measuring 3ω for a batch of samples on the PPMS, bring the data to the Mac; SpinLab puts each file on the right sample and device, then you view plots for the whole batch and for single samples and compute results such as α and β.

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
2. **Import**: drag files or folders into the Inbox. SpinLab reads Sample, Device and measurement type from the file name and folder names, in the order file name > nearest folder > farther folders (currently up to the grandparent folder, see specs/01).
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
| Workbench | Analyse, plot and compute results from this data | [Workbench architecture](architecture/workbench/INDEX.md) |
| Publish | Publish selected data to the Web Library | [Web Library](WEB_LIBRARY.md) |

Screen rules: [UI](../specs/04_UI_RULES.md), [plots](../specs/05_PLOT_RULES.md), [Workbench controls](../specs/06_WORKBENCH_CONTROLS_UI.md).

## 5. Fixed Principles

The key rules are written in one place only, [CLAUDE.md](../CLAUDE.md), and each points to the document that owns it.

## 6. Automation and Direction

### Now: finish the analysis first

At this stage, finish the analysis for each measurement type in the Workbench, and split the computation into standalone compute entry points per [specs/02](../specs/02_STRUCTURE.md). How it is called automatically is the usage pipeline once SpinLab is built, and comes later.

### Later: automatic plotting and analysis

Automation is not a second plotting pipeline but another caller of the compute entry point: after archiving, it uses the preset the user saved in the Workbench to call the same computation and plotting used for manual analysis, then saves the Plot into the Library through the same entry point. Basis: [D5 decision draft](HISTORY.md#early-research-decision-drafts) §0.1–0.2, §4 (a reference draft, not a spec). AFM already works this way (`Sources/SpinLabApp/Workbench/Workflows/AFM/Logic/Automation/AFMAutoPlotService.swift`); once the compute entry points of the other types are done, one automatic run framework shared by all types will be built ([#452](https://github.com/Jiaze-Li/SpinLab/issues/452)).

Intended use: after data is copied from the lab computer to the Mac, with no command needed, SpinLab's scripts process, plot and publish it automatically, and a few minutes later the plots can be viewed on the web with the AI's analysis suggestions already written. The fixed parts use scripts and explicit rules rather than leaving them to the AI, so results do not drift, can be rechecked and save tokens; the AI only writes suggestions on top. Manual analysis is still possible when needed.

Saving plots automatically does not mean adopting results automatically: Sample Results such as α and β are still confirmed by the user.

### Decided (target, not implemented yet)

- Sample and device are read only from the file name and folder names, not written separately in the CSV.
- The 3ω SR830 CSV mapping should read the PPMS's full CSV (the `_full.csv` in `details/`); this is a small change to the mapping and import.

### Interface direction (target, not approved)

- The main path is Batch-centred: import a batch → files placed on each sample automatically → view the whole batch's plots directly; a single sample goes through its Sample page.
- The Inbox states Ready, needs confirmation or skipped for each file, with the reason; after archiving it jumps straight to this batch's plots.
- Analysis starts from a plot; saving has only one entry point and states clearly where it saves and what it replaces.
- Settings such as the Library path, backup, Rules and publishing move off the main path.

## 7. Document Map

| Topic | Authoritative document | Notes |
|---|---|---|
| Overall structure | [specs/02_STRUCTURE.md](../specs/02_STRUCTURE.md) | Six layers, the contract for each measurement type, which types do not match yet |
| Product rules | [specs/01_PRODUCT_RULES.md](../specs/01_PRODUCT_RULES.md) | Import, confirmation and archive behaviour |
| Data model | [specs/03_DATA_MODEL.md](../specs/03_DATA_MODEL.md) | Target model for new work; not all of it is implemented |
| UI, plots, Workbench controls | [04](../specs/04_UI_RULES.md), [05](../specs/05_PLOT_RULES.md), [06](../specs/06_WORKBENCH_CONTROLS_UI.md) | Each has one owning document |
| Standard table format | [specs/07_MEASUREMENT_TABLE_FORMAT.md](../specs/07_MEASUREMENT_TABLE_FORMAT.md) | Dataset format for all table-type measurements |
| How the code is organised | [architecture/INDEX.md](architecture/INDEX.md) | Then each region: Inbox, Library, Rules, Workbench |
| AI entry point and key rules | [CLAUDE.md](../CLAUDE.md) | Read automatically when an AI opens the repository; engineering rules are in [AGENTS.md](../AGENTS.md), loaded with it |
| Task order and progress | [GitHub issues](https://github.com/Jiaze-Li/SpinLab/issues), pinned [roadmap #323](https://github.com/Jiaze-Li/SpinLab/issues/323) | Progress is not recorded in repository files |
| Web version and export | [ECOSYSTEM.md](ECOSYSTEM.md), [WEB_LIBRARY.md](WEB_LIBRARY.md) | |
| Jack's development habits | [PHILOSOPHY.md](PHILOSOPHY.md) | Reasons, not rules |
| History and reference | [HISTORY.md](HISTORY.md) | Fixed links to old audits and decision drafts; reference only, they do not constrain the current implementation |

Task material (briefs, designs, audits, evidence, handoffs) belongs in PRs and issues, not in the repository (see [AGENTS.md](../AGENTS.md) › Documentation).
