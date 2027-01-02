# Analysis Tools

When an AI agent uses a SpinLab analysis, which data it feeds it and how it reports the answer. Which analyses there are and what each answers: `SpinLab --inbox-agent tool list` (binary: `/Applications/SpinLab.app/Contents/MacOS/SpinLab`). How to call one, the table it takes, what its answer means and where its method comes from: `tool <name> --help`. Both come from the analyses themselves and are always up to date. Which samples show something is not an analysis but [the screening engine](SCIENCE_OPERATIONS.md#which-samples).

**What an analysis answers comes from the analysis and from nothing else.** Look at the list first. Never calculate such an answer by eye, with a script or in your head, also when the researcher does not name the analysis. When it cannot run, say so and stop. What no analysis answers you may look into yourself, marked `【AI 分析】`. Analyses do not call each other: you read the results of several side by side.

## Use

**For a Sample or a topic, one command does it:** `tool <name> --sample <name, uid or batch>` or `--topic <id>`, where needed with `--harmonic`, `--temperature` or `--method WA`. SpinLab reads the values, keeps apart what was measured differently (temperature, current and frequency by the tolerances of the sample comparison; a current or frequency is the same one at every temperature of the Sample), and lists in `leftOut` what is in no result and why. Do not export, group or type values yourself. Report `leftOut` and `doubts` when they bear on the answer.

**When somebody asks whether the data of a Sample can be trusted**, run every analysis whose title begins with 数据体检 and read their reports together: each looks for one fault and knows nothing of the others, so one that finds nothing does not clear the data. They read whole sweeps as they were measured, give numbers and draw no line. Which sweeps are set aside is your judgement or the researcher's, and is said with its reason; no data is changed or deleted.

**For values that are not in the Library** (a person gave them) write the table that `--help` describes, use `--in`, and say that they were not read from the Library. Give every repeat and every value you doubt; leave one out only when its measurement is unfinished, and say so. Give an error only when it was measured or the researcher states it. Never guess a unit or a condition: ask.

**Report in two parts, always marked:**

```
【SpinLab 计算】 sym-1a2b3c4d
<the lines of `summary`, unchanged>

【AI 分析】 <your name, date>
<what it may mean, what you doubt>
```

The first part is the answer of the analysis and nothing else. The second is yours: interpret, disagree, suggest. A number without an id was not calculated by SpinLab.

**In a research update** put the id into the draft (`"toolResults": ["sym-1a2b3c4d"]`) and your reading of it into the summary and the claims; a claim cites the result by the same id in `evidence`. SpinLab runs the analysis on the Library again and writes the block marked `SpinLab Computed` itself; your text stands under `AI Analysis`. It refuses a result that does not come out again and one from a table somebody typed: that belongs in your text, with its source.

**Only the result, without a judgement:** `topics submit --topic <id> --tool-result <id,…>` adds it to an existing topic as it is, also when it says that nothing can be judged. Write no draft for it and repeat no conclusion or open point: they stay as they are. Publishing follows the same authorization as every update.

**A result stays on the Mac that calculated it.** On another Mac its id is unknown: run `tool <name> --sample` there; the same values give the same id in the same version of SpinLab.

**Do not claim:**

- as found what `state` does not call a conclusion: say what is likeliest, what stays open and which measurement would settle it, as a fact and not as an order;
- an exact symmetry: a conclusion leaves small parts open, and one that rests on the given errors is as good as those errors;
- a 2-fold axis of the crystal from a 2-fold curve of 1ω or 3ω: half a turn is the same measurement there, so every such curve is at least 2-fold;
- an angle dependence of the material while each direction has one device: devices that differ look the same;
- a crystal symmetry, point group, space group or inversion from a curve: the curve has the symmetry, the crystal may have another one;
- a mirror plane because one fold order has mirror axes;
- that a suspect is a bad measurement: it is suspected until it is repeated or the same device shows it in another temperature or harmonic.

## Compare

**For Samples or a topic:** `SpinLab --inbox-agent analyze compare --sample <name, uid or batch,…> | --topic <id> --by <variable>` (e.g. `frontEnergy`, `oxygenPressure`, `temperature`), optionally with `--harmonic`, `--method HFE|WA`, `--quantity R_AHE|Hc`, `--temperature <K>`, `--device <name>`, and `--figures <folder>`. SpinLab verifies comparability (same substrate, harmonic, excitation current and frequency, and temperature when comparing a growth variable), computes deterministic group summaries, pairwise differences and trends with a stable `cmp-…` id, and lists what was excluded in `leftOut`.

**For values outside the Library:** use `--in <compare.json>` or re-check a kept result with `--result <cmp-id>`. Publish a Library-backed result through `toolResults` or `topics submit --tool-result <cmp-…> --topic <id>`; SpinLab recalculates it and verifies every point against its Dataset before showing it under `SpinLab Computed` in the Research `Analyses` tab.

It is the one calculation that is not in `Analysis/` yet ([#1175](https://github.com/Jiaze-Li/SpinLab/issues/1175)): it has its own input and command, and the same way out as every analysis.

## Adding a Tool

An analysis is a folder in `Analysis/Tools/`, made by `python3 Analysis/analysis.py new <Name>`; [Analysis/README.md](../Analysis/README.md) says what goes in. `Analysis/` is a package of its own that knows nothing of SpinLab: the compiler keeps SpinLab and every other analysis out of a calculation, and `Analysis/analysis.py` checks the rest in every pull request and runs each analysis without SpinLab and without the others.

Nothing in SpinLab changes for it: `AnalysisToolCommand` runs every analysis, `AnalysisOfSamples` and `AnalysisToolPublication` keep and publish its results, and the topic page shows them, all from what the analysis says about itself. Only when it needs something the Library table does not have yet, `AnalysisLibraryTable` gets that column.

`Workbench/AnalysisTools/` in SpinLab takes no new file, and the comparison there may only shrink (`closed_folders` in `scripts/architecture_rules.json`).
