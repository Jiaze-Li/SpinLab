# Analysis Tools

When an AI agent uses a SpinLab analysis tool, which data it feeds it and how it reports the answer. How to call a tool and what its answer means is the tool's own help, which is always up to date: `SpinLab --inbox-agent tool <name> --help` (binary: `/Applications/SpinLab.app/Contents/MacOS/SpinLab`).

| The researcher asks | Tool |
|---|---|
| How many-fold an angle dependence is, which rotation or mirror symmetry it shows (几重, 对称性, 对折轴, mirror), for AHE of any order, an xy rotation or anything else measured over angle | `symmetry` |
| Which samples show something | not a tool here: [the screening engine](SCIENCE_OPERATIONS.md#which-samples) |

**These answers come from the tool and from nothing else.** Never fit, count folds or judge a symmetry by eye, with a script or in your head, also when the researcher does not name the tool. When the tool cannot run, say so and stop. Tools do not call each other: you pass the output of one to the next.

## Symmetry

1. **Get the values from SpinLab.** For a named sample: its uid from `samples --query <name>`, then `analyze run --sample <uid>` ([how](SCIENCE_OPERATIONS.md#numbers-come-from-spinlab)). Values a person gives you directly are used as given; say that they were not read from the Library.
2. **Feed one curve at a time:** one sample, one quantity (for example R_AHE of 3ω), one method (HFE, the primary one, unless asked otherwise), one temperature, current and frequency. Each Dataset is one point, with its id as `source`. Include every repeat and every value you doubt: the tool finds the ones that do not fit, and choosing beforehand can create a symmetry. Leave a value out only when its measurement is unfinished or has no value, and say so.
3. **Errors:** give one only when it was measured or the researcher states it. Otherwise leave it out. Never estimate one to get a conclusion.
4. Each temperature or harmonic is its own call with its own id.

**Report in two parts, always marked:**

```
【SpinLab 计算】 sym-1a2b3c4d
<the lines of `summary`, unchanged>

【AI 分析】 <your name, date>
<what it may mean, what you doubt, what to do next>
```

The first part is the tool's answer and nothing else. The second is yours: interpret, disagree, suggest. A symmetry without a `sym-` id was not calculated by SpinLab.

**In a research update** put the id into the draft (`"toolResults": ["sym-1a2b3c4d"]`) and your reading of it into the summary and the claims; a claim cites the result by the same id in `evidence`. SpinLab calculates the result again, checks every point against its Dataset and writes the block marked `SpinLab Computed` itself; your text stands under `AI Analysis`. It refuses a point without `source`, a value that is not the R_AHE of that Dataset, and mixed conditions. Anything else, such as values a person gave you, belongs in your text, with its id.

**Do not claim:**

- a symmetry as found when `state` is `leaning`, `candidate` or `cannotJudge`: say that it cannot be judged yet, what is likeliest and which angles to measure;
- an exact symmetry: a conclusion leaves small parts open (`mayHide`), and one that rests on the given errors (`restsOnErrors`) is as good as those errors;
- a crystal symmetry, point group, space group or inversion from the curve: the curve has the symmetry, the crystal may have another one;
- a mirror plane because one fold order has mirror axes (`mirror.alwaysThere`);
- that a suspect is a bad measurement: it is suspected until it is repeated or the same device shows it in another temperature or harmonic.

## Adding a Tool

A tool is a folder of its own under `Sources/SpinLabApp/Workbench/AnalysisTools/` with one entry, one input and one report. It uses no other part of SpinLab, so it reads no Library, publishes nothing and has no page; the same input gives the same answer with the same id (`AnalysisToolCommandTests` checks the independence). It brings its own help and an exam of made-up data with known answers and traps (`SymmetryExamTests`). `AnalysisToolCommand` runs it and `AnalysisTools/Results/` keeps the answers by id; both are SpinLab's side, not the tool's. Add one line to the table above; rules whose omission would give a wrong answer belong in the tool, not on this page.
