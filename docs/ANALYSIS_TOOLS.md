# Analysis Tools

When an AI agent uses a SpinLab analysis tool, which data it feeds it and how it reports the answer. How to call a tool and what its answer means is the tool's own help, which is always up to date: `SpinLab --inbox-agent tool <name> --help` (binary: `/Applications/SpinLab.app/Contents/MacOS/SpinLab`).

| The researcher asks | Tool |
|---|---|
| How many-fold an angle dependence is, which rotation or mirror symmetry it shows (几重, 对称性, 对折轴, mirror), for AHE of any order, an xy rotation or anything else measured over angle | `symmetry` |
| How aligned samples or conditions differ across a controlled growth or measurement variable (e.g., laser energy, oxygen pressure, temperature) | `analyze compare` |
| Which samples show something | not a tool here: [the screening engine](SCIENCE_OPERATIONS.md#which-samples) |

**These answers come from the tool and from nothing else.** Never fit, count folds or judge a symmetry by eye, with a script or in your head, also when the researcher does not name the tool. When the tool cannot run, say so and stop. Tools do not call each other: you pass the output of one to the next.

## Symmetry

**For a Sample or a topic, one command does it:** `tool symmetry --sample <name, uid or batch>` or `--topic <id>`, where needed with `--harmonic`, `--temperature` or `--method WA`. SpinLab reads R_AHE, groups it by Sample, temperature, current, frequency and harmonic, sets the rule for half a turn, and lists in `leftOut` what is in no result and why. Do not export, group or type values yourself. Report `leftOut` and `doubts` when they bear on the answer.

**For values that are not in the Library** (a person gave them, or another quantity than R_AHE) use `--points` or `--in`, and say that they were not read from the Library:

1. **Feed one curve at a time:** one sample, one quantity, one method, one temperature, current and frequency. Include every repeat and every value you doubt: the tool finds the ones that do not fit, and choosing beforehand can create a symmetry. Leave a value out only when its measurement is unfinished or has no value, and say so.
2. **Say what half a turn does** (`--half-turn`, `halfTurn`) whenever you know it: for a Hall resistance whose leads turn with the current, 1ω and 3ω are `same`, 2ω is `opposite`. When you do not know it, leave it out and say that θ and θ+180° were taken as two directions. Never choose it by what the values look like.
3. **Errors:** give one only when it was measured or the researcher states it. Otherwise leave it out. Never estimate one to get a conclusion.
4. **Name the device** of each value (`device`) when you know it: a repeat of one device says how well a value repeats, another device of the same direction says how much devices differ.

**Report in two parts, always marked:**

```
【SpinLab 计算】 sym-1a2b3c4d
<the lines of `summary`, unchanged>

【AI 分析】 <your name, date>
<what it may mean, what you doubt, what to do next>
```

The first part is the tool's answer and nothing else. The second is yours: interpret, disagree, suggest. A symmetry without a `sym-` id was not calculated by SpinLab.

**In a research update** put the id into the draft (`"toolResults": ["sym-1a2b3c4d"]`) and your reading of it into the summary and the claims; a claim cites the result by the same id in `evidence`. SpinLab calculates the result again, checks every point against its Dataset and writes the block marked `SpinLab Computed` itself; your text stands under `AI Analysis`. It refuses a point without `source`, a value that is not the R_AHE of that Dataset, mixed conditions, and another rule for half a turn than the harmonic has. Anything else, such as values a person gave you, belongs in your text, with its id.

**Only the result, without a judgement:** `topics submit --topic <id> --tool-result <sym-…,…>` adds it to an existing topic as it is, also when it says that nothing can be judged. Write no draft for it and repeat no conclusion or open point: they stay as they are. Publishing follows the same authorization as every update.

**A result stays on the Mac that calculated it.** On another Mac its id is unknown: run `tool symmetry --sample` there; the same values give the same id in the same version of SpinLab.

**Do not claim:**

- a symmetry as found when `state` is `leaning`, `candidate` or `cannotJudge`: say that it cannot be judged yet, what is likeliest and which angles to measure;
- an exact symmetry: a conclusion leaves small parts open (`mayHide`), and one that rests on the given errors (`restsOnErrors`) is as good as those errors;
- a 2-fold axis of the crystal from a 2-fold curve of 1ω or 3ω: half a turn is the same measurement there, so every such curve is at least 2-fold;
- an angle dependence of the material while each direction has one device (`devices.single`): devices that differ look the same;
- a crystal symmetry, point group, space group or inversion from the curve: the curve has the symmetry, the crystal may have another one;
- a mirror plane because one fold order has mirror axes (`mirror.alwaysThere`);
- that a suspect is a bad measurement: it is suspected until it is repeated or the same device shows it in another temperature or harmonic.

## Compare

**For Samples or a topic:** `SpinLab --inbox-agent analyze compare --sample <name, uid or batch,…> | --topic <id> --by <variable>` (e.g. `frontEnergy`, `oxygenPressure`, `temperature`), optionally with `--harmonic`, `--method HFE|WA`, `--quantity R_AHE|Hc`, `--temperature <K>`, `--device <name>`, and `--figures <folder>`. SpinLab verifies comparability (same substrate, harmonic, excitation current and frequency, and temperature when comparing a growth variable), computes deterministic group summaries, pairwise differences and trends with a stable `cmp-…` id, and lists what was excluded in `leftOut`.

**For values outside the Library:** use `--in <compare.json>` or re-check a kept result with `--result <cmp-id>`. Publish a Library-backed result through `toolResults` or `topics submit --tool-result <cmp-…> --topic <id>`; SpinLab recalculates it and verifies every point against its Dataset before showing it under `SpinLab Computed` in the Research `Analyses` tab.

## Adding a Tool

A tool is a folder of its own under `Sources/SpinLabApp/Workbench/AnalysisTools/` with one entry, one input and one report. It uses no other part of SpinLab, so it reads no Library, publishes nothing and has no page; the same input gives the same answer with the same id (`AnalysisToolCommandTests` checks the independence). It brings its own help and an exam of made-up data with known answers and traps (`SymmetryExamTests`). `AnalysisToolCommand` runs it and `AnalysisTools/Results/` keeps the answers by id; both are SpinLab's side, not the tool's. To let its results into a research update, write its check there: an `AnalysisToolCheck` that calculates the kept input again and compares every value with the one SpinLab reads today from its Dataset, as strictly as `SymmetryCheck`, and one line in `AnalysisToolPublication.checks`. What it cannot compare it refuses, never lets through with a remark. How the result looks on the topic page goes into `topics-tools.js`. Add one line to the table above; rules whose omission would give a wrong answer belong in the tool, not on this page.
