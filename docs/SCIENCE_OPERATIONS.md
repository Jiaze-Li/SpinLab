# Scientific Operations

How an AI agent (Claude, Codex, AGY or another) answers a research question about measurement data with SpinLab, for example "analyse the latest batch of 3ω data and tell me what to measure next". It covers 3ω. It is for research use, not for changing the code (that is [AGENTS.md](../AGENTS.md)). Everything needed is in this repository: do not rely on a personal skill, private memory or an earlier chat.

## Sources of Truth

This page says how to work. The science and the data rules live in their own documents; read the ones the question touches and never restate or re-derive a formula.

| Question | Document |
|---|---|
| What the 3ω analysis computes, AHE methods, scaling law, current convention | [3ω physics](architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md) |
| Inputs, channels, harmonics, RT, devices, warnings, saved results | [3ω assembly](architecture/workbench/workflows/three-omega/ASSEMBLY.md) |
| What Batch, Sample and Device mean; unknowns; confirmed writes | [specs/03](../specs/03_DATA_MODEL.md) |
| How names and folders are read; warnings and refusals | [specs/01](../specs/01_PRODUCT_RULES.md) |
| Labels and display units | [specs/05](../specs/05_PLOT_RULES.md#axis-labels-and-units) |
| Commands an agent can run inside the app | [Agent command line](architecture/inbox/AGENT_CLI.md) |

## Boundaries

- **Read only by default.** Never run a command that writes as a way to look at data. The table below is the one list of what each agent command does and whether anything may leave this Mac; `scripts/check_agent_command_effects.py` fails when a command of the [agent command line](architecture/inbox/AGENT_CLI.md) is missing from it.

| Kind of action | Commands | Writes | May leave this Mac |
|---|---|---|---|
| Read data | `preview`, `samples`, `trial status`, `archive-folders list`, `topics list`, `topics show`, `topics publish-scope show`, `growths check` | nothing | no |
| Temporary analysis | `analyze list`, `analyze options`, `analyze run`, `analyze figures`, `analyze extract`, `analyze recompute` | only a new `--out` file or folder, never the Library; nothing is kept | no |
| Library write (the researcher confirms each one) | `apply` (can also move input files to the Trash; `--clean-input` deletes them), `run` (the same, after its own confirmation step), `plot`, `archive-folders set`, `archive-folders remove`, `trial reset`, `growths convert` | Library, settings or trial state | no |
| Research draft | `topics save`, `topics submit` | one immutable update under `records/research/` of the Library (Notes, Sample Results and raw data are never touched); `submit` also draws the standard figures first | when a matching authorization exists and the draft is not marked `localOnly`, SpinLab syncs the update after the save completes |
| Check the latest pushed update | `topics publish --verify-only <update-id> --topic <id>` | local sync status only | requests the published data and pages from the authorized site, without publishing |
| Sync to the private site | `topics publish` (and post-save sync of `topics save` / `topics submit`) | `public/research/` of the authorized site, through the authorized remote only | yes, only inside the authorized remote, branch, site, audience and topics; without a matching authorization or with `localOnly: true` nothing leaves (`localOnly` / `savedHere`) |
| The researcher's authorization | `topics publish-scope set`, `topics publish-scope clear`, `topics publish-scope confirm-isolated` | the pending request or the one authorization record (`confirm-isolated` is allowed in isolated launches only) | no; `set` only leaves a waiting request, and only a person confirming it inside SpinLab's Publish page allows sending |

Adopting a finding (a Sample Result, a Note, a confirmed value) is done by the researcher in the app and is no agent command: a draft or a synced page never adopts anything, and every page says AI draft, not adopted.

- **What needs no confirmation (decided 2026-12-20).** Inside a site, audience and data scope the researcher authorized beforehand, an AI research draft syncs without asking each time once saved. Without a matching confirmed authorization, or when the draft sets `"localOnly": true`, SpinLab keeps the update on this Mac (`localOnly` / `savedHere`) and says why, and a later publish of the same topic will not carry that held-back update out. Only a person can release a held-back update, from SpinLab's Publish page. **Syncing is the default.** Leave `localOnly` out of a draft, corrections included, and set it only when the researcher asks to keep that update on this Mac; an agent that has a doubt about the content states it in the claim's limits. A held-back update also stops every later update of its topic from syncing until a person releases it, so say so when setting it. Every other write above keeps its own confirmation, and one confirmation does not cover the next. An agent never confirms, widens or suggests values for the authorization; `topics publish-scope set` only leaves a waiting request for a person to confirm in SpinLab's Publish page, and the first real activation of a site needs the researcher.
- **Three examples.** Matching authorization: `topics submit` saves, syncs and ends in `pageVerified` (`syncState: "pageReadable"` when the rendered page and key figures are verified online, or `"onlineDataMatches"` with `pageReadable: "notReadable" | "notVerified"` otherwise). No authorization: it saves, syncs nothing and ends in `localOnly` with the reason. Local only: set `"localOnly": true` in the draft and it saves and stays on this Mac (`savedHere`), even when an authorization exists.
- A Rules Book change needs the researcher's explicit confirmation for that action.
- Real file paths, sample IDs, values, plots and conclusions stay on the researcher's machine: never in a commit, issue, PR or other public place.

## Numbers Come From SpinLab

Fits, background removal, HFE, window averages and α/β come from SpinLab's computation. Do not reimplement them in a script or by hand on the raw file.

Use the read-only `analyze` entry ([Agent command line](architecture/inbox/AGENT_CLI.md#read-only-3ω-analysis-spinlabinbox-agentanalyzev1)) on a V2 Library:

```sh
SpinLab --inbox-agent analyze list [--library <folder>] [--out <list.json>]
SpinLab --inbox-agent analyze options [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] \
        [--library <folder>] [--out <options.json>]
SpinLab --inbox-agent analyze run [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] \
        [--library <folder>] [--out <analysis.json>]
```

- `analyze list` (`spinlab.inbox-agent.analyze-list/v1`) lists stored 3ω `datasets` (with `batchID`, `sample`, `sampleUID`, `measuredAt`, confirmed `conditions`) and `sourcesWithoutDataset` (3ω Sources without a standardized Dataset, with `state`). Use it to discover candidates before choosing a batch. It searches by the archive name; `otherDatasets` counts the measurement tables it leaves out.
- `analyze options` (`spinlab.inbox-agent.analyze-options/v1`) says what each selected Dataset can be analysed for. **The columns decide, not the workflow name**, which serves only archiving and search. Each entry of `analyses` is `available` (with `signals`), `missing` (the data lacks what `missing` names) or `needsConfirmation` (a person has to settle what `toConfirm` names, such as an unconfirmed channel; never call that a missing measurement). Run it when a file has another name or none, or before telling the researcher that an analysis is not possible.
- **Gate before `analyze run`:** if the user asks for the "latest" batch and `analyze list` returns more than one candidate batch (in `datasets` or `sourcesWithoutDataset`), **stop after `analyze list` and do not run `analyze run` yet** — `analyze list` does not include import or growth dates, so `measuredAt` alone never settles which batch is "latest". Complete Step 1 first.
- `analyze run` (`spinlab.inbox-agent.analyze/v1`) requires an explicit `--dataset`, `--source` or `--sample` selection; it takes no Library lease, reads no plot settings, and writes nothing except `--out`.
- Read `counts` (`selected = analyzed + excluded + failed`), `inputs` (`status`, `reasons`, `declaredHarmonics`, `analyzedHarmonics`, `channels` with `X`/`Y` and `canonicalUnit`), `sweeps` (`rahe1omegaHFEOhm`/`rahe1omegaWAOhm`, `vAHEHFEVolt`/`vAHEWAVolt`, `raheHFEOhm`/`raheWAOhm`, `hcT`, `unavailable`, `warnings`), and `comparisons` (`complete`, `comparableGroups`, `notComparableGroups`, `excludedFromAngleView`, `missingFits`, `noComparisonReason`).
- To see the loops, `SpinLab --inbox-agent analyze figures --sample <uid,…> --out <new folder>` (same selection words, same read-only rules) draws the 0° device against every other device per temperature and harmonic (raw, processed, fit) and R_AHE / Hc against temperature, and lists in `report.json` `coverage` why any Sample × temperature × harmonic × device was not drawn. Read `coverage` before saying a measurement is missing: `readFailure` and `ambiguous` are not missing measurements ([details](architecture/inbox/AGENT_CLI.md#standard-3ω-figure-set-analyze-figures-spinlabinbox-agentanalyze-figuresv1)).
- For numbers only, `SpinLab --inbox-agent analyze extract --sample <uid,…> --out <new table.csv> [--only hfe,wa,hc]` gives R_AHE by HFE, R_AHE by WA and Hc for every Dataset, harmonic and device, as one table file (value, unit, or the reason there is none) and a short summary; it draws and saves nothing, and HFE never stands in for WA ([details](architecture/inbox/AGENT_CLI.md#hfe-wa-and-hc-as-separate-tools-analyze-extract-spinlabthree-omegaextractionsv1)).
- Before building on numbers from an earlier saved update, `SpinLab --inbox-agent analyze recompute --topic <id>` recomputes them from the Datasets it recorded and lists every number that changed, every Dataset revised or gone since, and what it could not compare ([details](architecture/inbox/AGENT_CLI.md#recomputing-a-saved-update-analyze-recompute-spinlabresearch-recomputev1)). A change marked `sameRevision` means the computation changed, or, where its `note` says so, that the number was copied wrong: say so instead of quoting the old number. `mismatches` lists units and conditions that were recorded wrong.
- Check `scaling` (`state: "notComputed"`): `analyze run` does not compute α/β because they need an explicitly chosen RT Dataset and the device's dimensions. Say so when α/β are asked for; `preview` reports how an input folder would be imported and is not an analysis.

## Steps

1. **Choose the batch in the open.** "Latest" can mean the newest measurement, import or growth, and these can differ (and `analyze list` does not record import or growth dates). Whenever more than one candidate batch exists (including `sourcesWithoutDataset`) and the request does not explicitly name one, stop before `analyze run`, list the candidates with what makes each one "latest" (and any missing date dimension), and ask once. Never pick silently.
2. **Establish what was measured.** Names are hints. Check for each input the Sample and device, the actual harmonic, the X or Y component, units, excitation current, frequency, temperature, field sweep and where each came from. Keep an unfamiliar label as written. An ambiguous channel or harmonic stays unknown.
3. **Separate this batch's circumstances from rules.** A wiring or connection label (for example `isolated`) or a repeated number describes this run until the researcher says what it means. An unmarked file does not thereby have the opposite wiring, and the number of connected instruments does not say which harmonic was recorded. An explanation holds for this batch only; it becomes a rule only if the researcher asks for one.
4. **Account for every input.** Inputs equal used plus excluded plus failed, each exclusion with its reason. A file that could not be read is not a missing measurement. An HFE value that does not exist is not replaced by a window average ([physics §3](architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md#3-ahe-value-of-one-loop)).
5. **Compare only comparable things:** same harmonic and component, excitation, phase, temperature, sweep direction and extraction method. Across devices or orientations, say what else differs; if wiring or another factor changed together with the one of interest, the result is confounded. Use 1ω as the control for 2ω and 3ω. The signal is X for 1ω and 3ω and Y for 2ω ([physics §1](architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md)); the other component is a phase diagnostic only and never replaces a missing signal.
6. **Look for what argues against the answer:** a local sign reversal under a similar overall shape, repeats that disagree, one temperature that breaks a trend. Not detecting a difference does not show two things are equal.

## The Brief

By default answer in this order, short enough to read at once:

1. **Judgment**, with the scope it applies to. "Cannot be decided yet" is a valid judgment.
2. **Key evidence:** only what changes the reader's understanding, ranked by effect on the experiment, strength and novelty. Zero plots is fine. Mark a weak lead as to be verified.
3. **Next action:** what to measure or check next, and what it would settle.

Never compress away an exclusion that could reverse the conclusion, a read failure, an incomparable set, a method fallback, contradicting evidence or an empty set of valid comparisons; say why something is incomparable or empty. Give the full accounting, files and curves when asked. Stop when more evidence would change neither the judgment nor the action.

## Research Topics

A research request that should leave a lasting, readable result (a finding with its figures, kept per physical question) goes through one command, `SpinLab --inbox-agent topics submit` ([details](architecture/inbox/AGENT_CLI.md#one-entry-for-a-research-request-topics-submit-spinlabresearch-submitv1)). It computes the standard figures and the coverage of an explicit selection, saves the update and publishes it when the researcher has authorized that. The agent supplies only the draft. What each topics command writes and whether anything may leave this Mac is in [Boundaries](#boundaries).

1. **Choose the topic by the research question, not by Sample or date.** Run `topics list` first and read each topic's `question`. A new batch of Samples that answers the same question is an update of that topic (`topic.id`); the same Sample under another question is a new topic (Samples are shared, never copied). Say in the reply which topic was chosen and why. Ask the researcher once only when the question really fits two topics or none; never choose silently between them.
2. **Lead with the result.** Write a short English title naming the observation. In the summary give the decisive comparison and the one limitation that affects interpretation. Keep acquisition settings in scope and order the findings and their cited figures by importance. **Write the draft from SpinLab's numbers** (`analyze run`), never from a guess. In the evidence only select: Dataset, harmonic, `quantity` (`R_AHE` with `method` `HFE` or `WA`, or `Hc`); SpinLab fills value, unit and conditions when it saves, and refuses a stated one that disagrees ([details](architecture/inbox/AGENT_CLI.md#research-topics-spinlabresearch-savev1)). Read the refusal and correct the selection or the text; never drop a number only to get past it. A quantity SpinLab does not compute is stored as "entered by the agent, not verified": say so in the claim's limits. Write one claim per finding with its scope, limits and evidence; a claim that revises or overturns an earlier one names it in `against`. Put a counterexample in the claims, not only in a figure. **The topic page opens with the latest update's synthesis**, so every update, a judgement-only one too, carries the topic's standing synthesis forward (earlier claims by `updateID` and `claimID`, with what is still uncertain, in conflict and next): an update whose synthesis names only its own claims makes the topic home say that little is known. **A claim that a later update revises is not repeated unchanged as known**: state the narrowed claim instead, with its limit (which Samples agree, which one does not), and put the exception under conflicts. The page also marks an earlier claim that a later claim revises or overturns with "Revised later" and a link to it, but that is a safety net, not a replacement for writing the narrowed claim. Samples measured under other conditions (current, frequency, temperature, method) are reported as not comparable, with the condition that differs, and not compared.
3. **Keep the curated findings apart from the full coverage.** The claims and the evidence are the reading; the coverage that `submit` returns is the full account of every Sample × temperature × harmonic × device, with a figure or a reason. Do not trim the coverage to the findings, and do not call a `readFailure` or `ambiguous` row a missing measurement.
   For a harmonic batch report, select the measured devices and temperatures together in the same update. Include all measured angles, including any new device at 60°. Workbench groups matching conditions and supplies 1ω X, 2ω Y and 3ω X. Never substitute X for missing Y. Cite the relevant datasets for each Sample-specific finding so it can appear with that Sample in Details. Submit a new update for additional measurements and keep previous News entries intact.
4. **Leave `localOnly` out** unless the researcher asked to keep this update on this Mac ([Boundaries](#boundaries)).
5. **Judgement only is allowed.** Without a selection `submit` saves the judgement with no figures. An uncertain claim names its limit.
6. **Never set or widen the publish authorization.** `topics publish-scope set` is the researcher's own decision (remote, branch, site, audience, topics); an agent does not run it, and does not suggest values to make a publish possible. Without a matching authorization `submit` returns `localOnly` with the reason: report that, and the researcher decides. Every page says AI draft, not adopted; nothing is adopted, no Sample Result or Note is written.
7. **Say what the result is.** Give the two links, the coverage counts with every combination that has no figure and why, and the state: `pageVerified`, or what is unfinished (`pushed`, `savedLocally`, `localOnly`) and that running the same command again finishes it without a second update.

## Saving and Publishing

A finding is kept as the Sample's Note, plus an existing saved Plot only when one chart decides it. Prose never goes into a Sample Result, and saving a finding adopts nothing. Put it above the existing Note text (never replace that text), and do not add it again if the Note already holds it. Write it in this order: judgment, limits, next action, measured values, then how they were obtained (analyze schema, SpinLab version, harmonic, component, extraction method, temperature, current, Dataset IDs with revisions, Plot ID), and last who wrote it and whether the researcher has confirmed the judgment. No agent command writes a Note: the researcher pastes the previewed text into the Note editor and saves it. The Web Library shows a noted Sample's Note before its charts on a phone.

When asked to save or publish, first show a preview: what would be written or published, from which inputs, to where (including that the Web Library shows the Note to everyone who can open the site), and the doubts that go with it. Then wait for confirmation. A Library change can start the app's automatic publish, so say so in the preview. Publishing and local export are described in [Publish architecture](architecture/publish/INDEX.md) and [Web Library](WEB_LIBRARY.md). The brief does not depend on any of this: without authorization it is still delivered locally.

The cases used to check an agent's answers are in [curation acceptance](architecture/workbench/workflows/three-omega/CURATION_ACCEPTANCE.md).
