# History

This page lists only old material that has been moved out of the working tree, each with a link to a fixed version of a commit where the file still exists. None of them are current rules, and new work does not need to read them; look at them only to find out why a rule was decided the way it was. For current rules, start with [AGENTS.md](../AGENTS.md) and `specs/`.

Old material does not go back into the repository: task material (briefs, designs, audits, evidence, handoffs) belongs in PRs and issues, and old versions are in Git history (see [AGENTS.md](../AGENTS.md) › Documentation). A code comment that says "(docs/HISTORY.md)" means one of the documents on this page.

## Audit Records

| Document | Content | Where the current rule is |
|---|---|---|
| [Library architecture audit](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/library-architecture-audit.md) | Library audit from the Registry/Obsidian period; §13.6/F1 covers field ownership | [03 Data model](../specs/03_DATA_MODEL.md), `LibraryFieldOwnershipRuleBook` |
| [Experiment data contract](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/experiment-data-contract.md) | Early data contract (`sampleKey` identity); the baseline of the audit above | [03 Data model](../specs/03_DATA_MODEL.md) (current identity is the `smp_` ID) |
| [AHE_LABEL_KEY_AUDIT](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/AHE_LABEL_KEY_AUDIT.md) | Coupling between AHE axis text and the data keys `"Hc"`/`"R_AHE"` | [PLOT_DISPLAY_SPEC](architecture/workbench/PLOT_DISPLAY_SPEC.md) §7 |
| [MAGNETIC_FIELD_STORAGE_AUDIT](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/MAGNETIC_FIELD_STORAGE_AUDIT.md) | How magnetic-field storage moved from Oe to Tesla | [PLOT_DISPLAY_SPEC](architecture/workbench/PLOT_DISPLAY_SPEC.md) §3 |
| [UNIT_LABEL_AUDIT](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/UNIT_LABEL_AUDIT.md) | State of plot units and labels at v5.5.5 | [05 Plot rules](../specs/05_PLOT_RULES.md#axis-labels-and-units), [PLOT_DISPLAY_SPEC](architecture/workbench/PLOT_DISPLAY_SPEC.md) |
| [WORKBENCH_LAYOUT_OWNERSHIP_AUDIT](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/WORKBENCH_LAYOUT_OWNERSHIP_AUDIT.md) | Incident record of lost split widths and an NSSplitView crash | [SHELL_BLOCKS](architecture/workbench/SHELL_BLOCKS.md) |

## Early Research Decision Drafts

Research examples and domain reasoning; reference only, they do not constrain the implementation.

| Document | Content |
|---|---|
| [D2 Data intake v0.1](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/spinlab/decisions/SpinLab_D2_数据接入决策稿_v0.1.md) | PPMS/LVM channels and experimental interpretation, unknown information and source rules |
| [D4 Shared analysis capabilities v0.1](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/spinlab/decisions/SpinLab_D4_共享分析能力决策稿_v0.1.md) | AFM/AHE computation inputs, methods, effective configuration and the Workbench boundary |
| [D5 Automation v0.2](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/spinlab/decisions/SpinLab_D5_自动化与_Spin_Cat_决策稿_v0.2.md) | Automation flow, keeping candidates separate from formal results, Spin Cat |

Earlier designs (D6-A/B, G0, G1-01, new database v0.2) are no longer in the working tree and are not current constraints either.

## Background Removed From the Rule Files

[specs/ before it was trimmed](https://github.com/Jiaze-Li/SpinLab/tree/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/specs): the version annotations, before/after migration tables and historical notes of that time.

## Completed Task Execution Packs

| Document | Content | Where the current rule is |
|---|---|---|
| [Task 11 (V2 migration, #322) execution pack](https://github.com/Jiaze-Li/SpinLab/tree/b9a6d8f40a267768e9e1a87fcdfc7efb201ccc66/docs/architecture/spinlab/execution) | V2 migration, Growth data contract, P2/P3/P5 designs and audit material (pinned to `b9a6d8f4`, before deletion) | [03 Data model](../specs/03_DATA_MODEL.md), [07 Standard table format](../specs/07_MEASUREMENT_TABLE_FORMAT.md) |

## Retired Guidance

| Document | Content | Where the current rule is |
|---|---|---|
| [Development philosophy](https://github.com/Jiaze-Li/SpinLab/blob/28621f2/docs/PHILOSOPHY.md) | Jack's early development habits, the shell-and-composition rationale and a Claude ↔ Codex cross-review protocol, superseded by the deliver workflow | [docs/README.md](README.md) §5 (product principles), [architecture rules](architecture/INDEX.md), [Default delivery](../AGENTS.md#default-delivery), [Scope and permissions](../AGENTS.md#scope-and-permissions) |
