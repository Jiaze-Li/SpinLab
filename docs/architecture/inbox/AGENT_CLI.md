# Inbox Agent Command Line

> **Status**: current.
> **Source**: `Sources/SpinLabApp/App/InboxAgentCommandLine.swift`, `Sources/SpinLabApp/Inbox/Agent/`,
> `Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State/ThreeOmegaBatchPlotRun.swift`.

The local Agent organizes a folder of measurements and asks SpinLab what an import would do. SpinLab
answers in JSON from the same logic the Inbox page uses, so the Agent never reimplements parsing,
matching or duplicate checks, and never writes Library files or the database itself. Once the researcher has
confirmed a preview, `apply` runs that plan: the personal archive copy, then the Source and Dataset through the
Inbox's own apply path. `plot` then draws that batch's 3ω Plots with the Workbench's own computation and save.

## Commands

The commands run inside the app binary, with no window and no app state:

```sh
SpinLab --inbox-agent preview --input <folder> [--library <folder>] [--archive-root <folder>] \
        [--answers <answers.json>] [--out <preview.json>]
SpinLab --inbox-agent apply --plan <confirmed preview.json> --input <folder> --library <folder> \
        [--archive-root <folder>] [--answers <answers.json>] [--out <result.json>]
SpinLab --inbox-agent samples [--library <folder>] [--query <text>] [--out <samples.json>]
SpinLab --inbox-agent plot --result <result.json> --library <folder> [--out <plots.json>]
SpinLab --inbox-agent raw-plots draw --all | --sample <uid,…> | --source <id,…> --library <folder> [--out <run.json>]
SpinLab --inbox-agent raw-plots list [--sample <uid,…>] [--library <folder>] [--out <plots.json>]
SpinLab --inbox-agent raw-plots table [--sample <uid,…>] [--library <folder>] [--out <loops.csv>]
SpinLab --inbox-agent raw-plots mr-stack --sample <uid> --out <folder> [--device <name>] [--library <folder>]
SpinLab --inbox-agent library query [--sample <name, uid or batch,…>] [--workflow <id>] [--library <folder>] [--out <file.json>]
SpinLab --inbox-agent library export-table --dataset <id> --out <folder> [--library <folder>]
SpinLab --inbox-agent library raw-file --source <id> --out <file> [--library <folder>]
SpinLab --inbox-agent relay on --watch <folder> --library <folder> | off --library <folder> | status | run --folder <name> --library <folder> [--answers <answers.json>], each with [--out <file>]
SpinLab --inbox-agent archive-folders list | set --prefix <PN> --folder <folder> --library <folder> | remove --prefix <PN> --library <folder>
SpinLab --inbox-agent analyze list [--sample <name, uid or batch,…>] [--temperature <K>] [--harmonic <n>] [--topic <id>] \
        [--library <folder>] [--out <list.json>]
SpinLab --inbox-agent analyze options [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] \
        [--library <folder>] [--out <options.json>]
SpinLab --inbox-agent analyze run [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] \
        [--library <folder>] [--out <analysis.json>]
SpinLab --inbox-agent analyze screen --where '<question>' [--sample <uid,…>] | --run <id> [--detail <sample,…> [--temperature <K>]], \
        each with [--library <folder>] [--out <summary.json>]
SpinLab --inbox-agent analyze compare --sample <name, uid or batch,…> | --topic <id> --by <variable> \
        [--harmonic 1,2,3] [--method HFE|WA] [--quantity R_AHE|Hc] [--temperature <K>] [--device <name>] \
        [--figures <folder>] [--library <folder>] [--out <answer.json>]
SpinLab --inbox-agent analyze compare --in <compare.json> | --result <cmp-id>, each with [--out <report.json>]
SpinLab --inbox-agent tool list
SpinLab --inbox-agent tool <analysis> --sample <name, uid or batch,…> | --topic <id> [--harmonic 1,2,3] [--method HFE|WA] [--temperature <K>] \
        [--library <folder>] [--out <answer.json>]
SpinLab --inbox-agent tool <analysis> --in <table.csv> | --result <id>, each with [--out <report.json>]
SpinLab --inbox-agent topics list | show --topic <id> [--update <id>] | draft --topic <id> | save --draft <draft.json> [--figures <folder>] \
        | submit --draft <draft.json> [--approve <label>] [--dataset <id,…>] [--source <id,…>] [--sample <uid,…>] [--views raw,processed,fit] \
        | screen --topic <id> --task <label> [--where '<conditions>' --reason <why not the rule>] | screen --topic <id> --task <label> --detail <sample,…> [--temperature <K>] | submit --approve <label> --topic <id> \
        | publish --topic <id> [--verify-only <update-id>] | publish-scope show | clear | confirm-isolated | set --remote <git remote> --branch <name> \
        --site <https address> --audience <text> --topics all|<id,id> \
        [--library <folder>] [--out <file>]
SpinLab --inbox-agent growths check | convert --plan <plan.json> [--library <folder>] [--out <file>]
SpinLab --inbox-agent new-samples check | create --plan <plan.json> [--library <folder>] [--out <file>]
```

- **A command that writes needs `--library <folder>`** (which commands write is the table in
  [Scientific Operations](../../SCIENCE_OPERATIONS.md#boundaries)). Without it the command is refused with exit 2 and never
  works on the Library the app uses instead. `--library` must be an existing folder. `archive-folders set | remove`
  and `relay on | off` change SpinLab's own records, so there it must be the Library SpinLab uses. A command
  that only reads uses that Library when `--library` is not given.
- **Every word is checked before a command does anything.** The first word must be `--inbox-agent`. A missing action or value,
  an unknown option, a word that belongs to no option and an option given twice are refused with exit 2, wherever they
  stand. The isolated launch options may stand anywhere. `--background-intake run | status` and the backup commands follow
  the same rule; the background run always works on the Library the app uses.
- The Rules Book the app uses is read, never seeded or changed.
- Without `--archive-root` the personal archive folder of each measurement comes from the Library settings' list "batch
  prefix -> archive folder" (`archiveRootsByPrefix`; the folder's name need not match the prefix), by the prefix of the
  measurement's batch (`PN117` -> `PN`). One preview may therefore archive into several folders. `--archive-root`, when
  given, overrides the list for every measurement. The saved folders are checked again at every preview, against the
  Library and input folder of that preview: a measurement whose prefix has no folder, or whose folder is missing, inside
  or around the Library, inside the input folder, or (isolated launch) outside the isolated folders, has no archive
  location: it is reported as `noArchiveRoot` with the reason and the question `archive-root:<prefix>`, never guessed. Files that belong to no single measurement are archived
  only when all placed measurements use one folder; with several folders they stay in the input folder.
- `archive-folders` reads and edits that list without the window, for agents. It prints JSON
  (`spinlab.inbox-agent.archive-folders.v1`: `state` `ok` or `refused`, `refusal`, and `folders` with `prefix`, `path` and
  `exists`), also after an edit. `set` and `remove` save through the same entry as the Library settings screen, so the same
  checks apply (the folder must exist and may not contain or sit inside the Library; in an isolated launch it must be inside
  the isolated folders). A refused `set` changes nothing and exits 3; otherwise the exit code is 0. Prefixes are upper-cased.
- Output goes to stdout unless `--out` is given. Where the whole answer is long (`analyze list`, `analyze screen`, `topics screen`, `topics show`), stdout is always a page to read, `--out` gets the whole answer for a program, and a further option gives one Sample, temperature or update. No command keeps such a file by itself. `--out` may not point into the input folder, the archive or the Library.
- **Progress.** `analyze screen`, `topics screen` and `topics submit` say on stderr when a step starts (`SpinLab [2/4] 正在画图`) and every 20 s how far it is (`…，64/156，已 40 秒`; `AgentProgress`). Stdout holds the answer alone. `submit` also returns `stepSeconds`.
- In an isolated launch (`ISOLATED_LAUNCH.md`) `--library` must be the isolated Library, and `--out` and `--archive-root` must be inside the isolated folders (so must the settings' archive folders).
- `apply` exits with 0 when everything finished, 1 when part of it did (run it again), 3 when nothing was written (stale or refused).
- `plot` exits with 0 when every figure has a final result, 1 when a figure failed or was cancelled (run it again), 3 when nothing could be drawn.

## What a preview reuses

| Step | Shared with the Inbox page |
|---|---|
| Which files are analysis inputs | `SpinLabImportPipeline` extensions and the PPMS slim/full pairing of `InboxImportFilterService` |
| Sample, workflow, conditions | `InboxConfirmationDraftBuilder` (the page's `defaultConfirmationDraft` calls the same builder) |
| Library match and route status | `InboxRoutingState` over the active Library samples |
| Warnings | `PendingRoutePresentationBuilder`, with the Library substrate check of `InboxRoutingState` |
| Already stored in the Library | `V2DuplicateSourceCheck` (same bytes, same Sample) |

`InboxAgentPreviewTests` checks that the preview and the page suggest the same values for the same file.

## The preview file (`spinlab.inbox-agent.preview/v1`)

- **measurements**: one per analysis input, with every file of its instrument run folder (`analysisInput`,
  `slimCopy`, `companion`). Each value carries its source: `rule` (with the rule reference),
  `folder` (folder-name fallback), `default`, `answer` or `none`. A guess is never labelled `rule`.
- **status** per measurement: `ready`, `needsAnswer`, `alreadyInLibrary`, `duplicateInBatch` (same bytes as
  another file of this batch), `incomplete` (left in place for manual handling),
  `notDownloaded`, `unreadable` or `skipped`. Duplicates are judged by content, never by name.
- **personalArchive**: with `--archive-root`, every measurement whose type, sample and device are settled goes to
  `<type folder>/<batch face>/<device>/` under the archive root, whatever layout the input has. A flat file keeps its
  name: `3w/PN999 001/0deg/PN999_STO001_0deg_123w.csv`. A measurement inside an instrument output folder keeps that
  folder and everything in it (companion files, `details/`) unchanged below the device folder:
  `3w/PN999 001/0deg/PPMS_<time>/PN999_..._123w.csv`. An input already laid out as `<type>/<batch face>/<device>/…`
  (an earlier staging) keeps that layout and result. An existing file counts as archived only when its bytes match; a
  different file under the same name is a conflict, and neither file is touched. An input folder inside the archive is
  reused in place; an archive inside the input folder is refused.
- **Destination parts**: `personalArchive.segments` gives each folder with its source:
  `folder` (an existing archive folder is reused; names compare by letters and digits only, so `3W` and `3-w`
  are one), `rule` (made from the confirmed Library sample as `<batch> <face>`, or the device the Inbox rule read
  from the file name) or `answer`. A batch ID that names several identifiers, such as `PN108/SRO3`, fits an existing folder of any of them (`PN108 110`), and a new folder takes the first. The
  type folder is the workflow's ID or display name among the archive root's folders. Anything the rule and the archive cannot settle is a question (`archiveTypeFolder`,
  `archiveSampleFolder` when several folders fit, the sample shows no face or its batch ID cannot be a folder name,
  `archiveDevice`), each listing the folders that may fit, or every folder there when none does, answered with
  `{"question": "<id>", "archiveFolder": "<one folder name>"}`. Until it is settled the measurement is `pending`: no
  destination, nothing copied, nothing deleted. Existing irregular archive folders are never changed or moved.
  File names and bytes stay as they are. When a folder name and the file name read different samples, the file name
  decides and the preview warns.
- **Incomplete measurements** follow [the Inbox rule](../../../specs/01_PRODUCT_RULES.md). The plan reports the reason in `library.detail`, counts the measurement as skipped, gives it decision `skip` and gives all its files action `keep`. These skips do not block ready measurements. Only a stray log outside the personal archive can carry `discard: "strayLog"`. See the [page](CONFIRM_AND_APPLY.md#discarded-files-page).
- **inputCleanup**: for every input file, `clean` (eligible for the relay to move to the Trash after verification) or `keep`
  with the reason (skipped, waiting, conflict, not on this Mac, no separate archive, no destination, unreadable).
- **otherFiles**: files that belong to no single measurement (a `.log` at a batch or measurement folder level). They are
  archived, not imported, by the nearest rule of `specs/01_PRODUCT_RULES.md`: the nearest folder level, from the file's
  own folder upwards, that holds measurements decides. When they all go to one archive folder, the file goes there too
  (`archivePath`), keeping its name and its path below that level; a measurement's own instrument folder is kept as the
  measurement keeps it (`3w/PN999 110/0deg/PPMS_<time>/x.log`). When they go to different folders (two devices or
  samples), one has no destination yet, there are none, or two files would land on one path, the file has no
  destination (`unplacedFiles`), stays in the input folder and is `keep` with the reason. It is never archived in the
  input's own layout, unless that layout already is the archive's: when the file's first two folders are exactly the
  type folder and batch face of every measurement below them (an earlier staging), it keeps its input path.
- **unreadable**: folders and entries under the input folder that could not be read (counted in `counts.unreadable`).
  What they hold is not planned and never deleted, and the folders above them are kept.
- **questions**: each doubt once, with every measurement it affects. Its `id` (kind plus subject) stays the same
  across previews, so an answer written for one preview fits the next.
- **planDigest**: hash of the plan without its time. The same inputs give the same digest; changed input bytes change it.

Cloud placeholders (a File Provider file without its content, an iCloud `.name.icloud` stub) are listed as
`notDownloaded`. They are never read, so a preview never starts a download, and they are not treated as missing.

## Answers (`spinlab.inbox-agent.answers/v1`)

```json
{"schema": "spinlab.inbox-agent.answers/v1",
 "answers": [{"question": "sample:pn999 001", "sampleUID": "<uid from samples>"},
             {"question": "workflow:flat", "workflowID": "3w"},
             {"question": "archive-conflict:flat", "skip": true}]}
```

The Agent writes this file from the researcher's plain-language replies and runs the preview again. Answers hold
for that batch only and are never saved as rules. An answer that names no active Sample or no Rules Book workflow
keeps its question open; an answer that matches no question is listed in `unusedAnswers`.

- **Several samples in one file** (`channelSamples`, id `channel-samples:<path>`): when a file name gives its channels to
  different samples, the question lists the channels and their candidates and is answered with
  `{"question": "<id>", "channelSamples": {"ch1": "<uid>", "ch2": ""}}`; `""` says the channel belongs to no Library
  sample. Each sample then gets its own Source of the same bytes, carrying only its own channels.
- **Keep the original only**: `{"question": "workflow:<…>", "workflowID": "3w", "originalOnly": true}` stores the file as
  a Source of that type without making a standard Dataset, recorded as declined. It is for a file whose columns no mapping
  describes (such as a second-harmonic run with both lock-ins on 2ω); its raw-value plots are drawn and marked.

## Substrate written as SRO001 / SRO110

A file name `PN999_SRO110_0deg_123w` reads sample `PN999` on the substrate STO(110), and `SRO001` on STO(001): the
filename parser turns `SRO<face>` into the substrate tokens `STO` and `<face>` ([RULES_AUTHORING.md](../rules/RULES_AUTHORING.md)). The preview and
the Inbox page share this reading, so the Library match picks the sample of that batch with that face. A batch with
other faces only does not match (`sampleNotInLibrary`), and with no substrate in the name several fitting samples are
still asked.

## Several samples fit

When a file names a sample that several active Library samples fit (for example two `PN120` samples on
`o STO(001)`), the preview does not pick one. It asks `sampleSeveralInLibrary` with the fitting samples as
candidates; an answer naming one of them settles it.

## The confirmed run (`spinlab.inbox-agent.apply/v1`)

`apply` takes the preview the researcher confirmed, previews the same inputs, answers, archive and Library again, and
compares the plan digests. The digest covers what the plan decides (files and their bytes, sample, workflow,
conditions, archive destination, which measurements are stored), not how far an earlier run got.

- **stale**: something changed after the confirmation. Nothing is written; `changes` lists, measurement by
  measurement, what is different, so it can be confirmed again.
- **Personal archive** (every measurement that is not skipped, and `otherFiles`): each file is added under its
  planned path. A file already there with the same bytes counts as present; one with other bytes is a conflict and
  both stay. A copy goes to the temporary folder, is checked against the planned hash, and is then moved to its
  archive name with an atomic no-replace rename (`renamex_np` with `RENAME_EXCL`), so nothing existing is ever
  replaced. The run never changes, moves or deletes a file of the archive or the input folder; it removes only its
  own staging copy. So it also works in an archive whose access rules only allow adding files. A rename cannot reach
  another volume: for an archive there the staging copy has a hidden name in the destination folder, which such
  access rules would refuse. A run stopped between copy and rename can leave a staging copy (`.spinlab-adding-…`); it
  never gets an archive name. macOS clears the temporary folder, not the one in an archive on another volume.
- **SpinLab Library** (measurements whose plan is `apply`, a V2 Library only): the run holds the Library write lease;
  when the app holds it, the Library part reports `readOnly` and the archive part still runs. Each file is stored
  from its verified personal archive location. A missing destination or a hash mismatch blocks storage even if a name
  conflict was acknowledged. Original input names and answers determine routing and conditions. The archive path only
  supplies the bytes. In-place inputs stay in the archive. Storage goes through `InboxArchiveApplyService` with an operation ID derived from the Library, measurement, sample, bytes and
  reading, so running the same plan again answers from the stored receipt and never stores a second Source. A
  Source stored earlier by anything else is reported as `alreadyStored` and left alone. Measurements that still
  wait for an answer are archived but not stored.
- **Discard**: every file of `discarded` is moved to the Trash after the run checks that
  it is still a regular file of the input folder with the planned bytes; a changed file is kept. The result's `discard`
  reports `movedToTrash`, `kept` and `failed` per file (with the reason). It never touches the personal archive or the
  Library. A failed move makes the run `partial`. Only folders left empty or holding just `.DS_Store` by those moves
  can be removed, up to and including the input folder (`discard.removedFolders`). Unreadable entries and hidden
  folders prevent removal. The home folder, Desktop, Downloads, Documents, cloud drive roots and volume roots stay.
- **Input files**: `apply` leaves all other inputs in place. Only the [measurement relay](#measurement-relay-relay)
  moves verified inputs to the Trash after checking the archive, stored Sources and plots.
- The result reports the archive, Source and Dataset separately per measurement and keeps what succeeded.
  `partial` means part of it is missing; running the same plan again finishes it without redoing finished steps.
  If moving discarded files changed the input folder, the old plan is `stale`. Preview again and confirm the new plan.
  The new plan finds what is archived and stored already and does not add it twice.
  New auto plots are reported as `queued`; the run does not draw them.

## Batch 3ω plots (`spinlab.inbox-agent.plot/v1`)

`plot` takes the result of a confirmed run and draws the 3ω Plots of the measurements it stored (or found
already stored), Sample by Sample. It reads only the Datasets of those Sources, so earlier measurements of the
same Sample join a figure only when their Sources are in the result. The figures are those of the 3ω automatic
plots (`ThreeOmegaAutoPlotWorkflow`): the same computation, drawing and formal Plot save as the Workbench.

- **Settings**: the 3ω plot settings applied under Automatic plots in the 3ω Workbench, whether or not automatic
  plotting is switched on. They are read, never changed, and the report shows them. With none applied the state is
  `needsPreset` and nothing is drawn: there are no built-in analysis defaults.
- **Figures**: each device gets a 1ω reference field sweep and one nω field sweep per harmonic (2 or more) that its
  Datasets declare. Each harmonic gets the orientation comparison when the settings compare R_AHE(nω), or the batch
  gets one R_AHE(1ω) comparison when they compare that. A figure that cannot be drawn (a harmonic missing on a
  device, no temperature measured on two devices with a readable angle) is `skipped` with the reason, and the rest
  goes on.
- **Read failures** (#585): a Dataset that cannot be read is never treated as a missing measurement. It is listed
  under the Sample's `readFailures` with its reason and counted in `counts.readFailures`; its device's figures and
  the comparisons are `failed` and not saved, the figures of readable devices are drawn, and the state is
  `partial`. Once the Dataset can be read, running again draws only what is still missing. `nothingToPlot` means
  the batch has no standardized 3ω Dataset and none failed to read.
- **Identity**: a Plot's identity is what it shows and its Datasets at their revisions. Running again reports
  `alreadyPublished` and adds nothing; a Plot the researcher saved is never touched, and one they deleted is not
  drawn again.
- **Report**: per Sample its Datasets, harmonics, devices, warnings and read failures; per figure its kind, device, harmonic,
  method, state, Plot ID and Datasets; per harmonic the comparison's comparable and not comparable groups, missing
  fits and notes. Ingest, archive and Source results stay in the run's result; this report is about plots only.
- The run holds the Library write lease (`readOnly` when the app holds it) and writes Plots only: no Sample
  Result, nothing published.

## Read-only 3ω analysis (`spinlab.inbox-agent.analyze/v1`)

`analyze` (`ThreeOmegaReadOnlyAnalysis`) reads a SpinLab V2 Library without taking a write lease or reading plot settings, and writes nothing except `--out` (which may not point into the Library).

- `analyze list` (`AnalyzeListCommand`) prints counts and one line for each Batch, the one measured last first: its Samples, the number of Datasets, the days of measurement and the temperatures (`spinlab.inbox-agent.analyze-list-digest/v1`). With `--topic <id>`, `newToTopic` names the Datasets that no update of the topic used, drew or screened. `--sample` (name, UID or Batch), `--temperature` (within the tolerance of the sample comparison) and `--harmonic` (with one of the others, because it reads the columns) give single Datasets with their conditions and recorded harmonics, the first 40 of `found` (`spinlab.inbox-agent.analyze-list-rows/v1`); one whose columns cannot be read says so in `unread`. `--out` writes every Dataset, or those asked for (`spinlab.inbox-agent.analyze-list/v1`): stored 3ω `datasets` and `sourcesWithoutDataset` (3ω Sources without a standardized Dataset, with their standardization `state`). It searches by the confirmed workflow name; `otherDatasets` counts the measurement tables it leaves out, and `otherByType` gives every Dataset not named 3ω by its confirmed type (`unnamed` without one) with the Samples that have it.
- `analyze options` (`DatasetAnalysisOptionsRun`, `spinlab.inbox-agent.analyze-options/v1`) answers, for an explicit selection, which analyses each Dataset can be used for: 3ω field sweep, AHE and RT. The workflow name takes no part. Each analysis states its needs beside the reader that uses them (`option(_:)`), so the answer and the analysis cannot disagree. `state` is `available` (`signals`: harmonics or channels), `missing` (`missing` names everything the data lacks) or `needsConfirmation` (`toConfirm`: a signal on an unconfirmed channel, an unconfirmed harmonic, two lock-ins on one harmonic). `run` says where the analysis is done; the AHE and RT pages of the Workbench still list files by name. A 3ω field sweep needs a magnetic-field sweep axis, the transverse voltage of 2ω (Y) or a higher order (X), the excitation current and a temperature. `notJudged` lists what has no Dataset or is unknown, and `notes` what this command does not cover. A Dataset confirmed as a type whose columns have no scientific mapping (IV, rotation, RSM) has a `problem` that says so and no `analyses`; that is no failure. Exit code: 0 done, 1 something could not be read or found, 3 nothing was read.
- `analyze run`, `figures` and `extract` read a Dataset by its columns, whatever its name. With `--sample`, a Dataset named 3ω or not named is always reported, and one under another name is included when its columns are a lock-in field sweep.
- `analyze run` requires at least one of `--dataset`, `--source` or `--sample` (nothing is chosen automatically). It returns `state`: `"done"` (exit 0), `"partial"` (exit 1, at least one input failed or had an unanalyzed harmonic) or `"nothingAnalyzed"` (exit 3).
- Each selected input ends as `analyzed`, `excluded` or `failed` in `inputs[]` (`counts.selected = analyzed + excluded + failed`). `failed` means that it could not be read. Another type of measurement, or a scan that did not finish, is `excluded`. With `--sample`, `otherMeasurements[]` lists what else is stored for the Sample (RT, IV, rotation, …) with its type, confirmed conditions and why it is not analysed here; these are not inputs.
- `sweeps[]` reports the 1ω control and nω HFE/WA/Hc values with the Dataset revision, `absences` (each value that does not exist, with its reason; `unavailable` has the names only; no method stands in for another), `hfeMinusWA` and `controlHFEMinusWA`, `halfLoops` (2 is one complete loop; more were fitted as one, #380), `quality` and `controlQuality` ([noise, HFE error and even part](../workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md#3-ahe-value-of-one-loop) in ohm) and reader `warnings`. `phase` (and `controlPhase` for 1ω) compares the component that carries no signal with the signal: `state` is `notChecked` (with `reason`), `belowThreshold` or `aboveThreshold`, with the `ratio` of the two peak-to-peak swings and the `threshold` of the warning (`ThreeOmegaPhaseCheck`).
- On sweeps and comparison points, `temperatureK` is the grouping value. `temperatureEvidence.source` distinguishes `setpoint`, `measured`, `instrumentComputed` and `condition`. Only `temperatureEvidence.measured` describes thermometer readings (mean, min, max in K, finite count and source column across the entire Dataset). When missing, see `measuredUnavailable`.
- `omittedRows` gives zero-based row indices in the standardized Dataset left out of this harmonic and its paired 1ω control. A shared control counts once. When orders use different rows, the pooled 1ω comparison omits that Dataset, sets `complete` to false and names it in `notes`. Its individual controls remain in `sweeps`. Run status still describes whether inputs were analysed.
- Read phase `points` against `totalPoints` (analysed rows). Fewer than two finite orthogonal readings give `notChecked`. Comparison points carry `phasePoints`, `phaseTotalPoints` and any `phaseReason`.
- `comparisons[]` reports `complete`, `comparableGroups`, `frequencyUnconfirmedGroups` (the same temperature and current, but no recorded frequency: never confirmed as one condition), `notComparableGroups`, `excludedFromAngleView`, `missingFits` (HFE and WA alike) and `noComparisonReason`. Each point carries its Dataset, revision, grouping temperature and its source, current and frequency, field range, `halfLoops`, phase state and warnings. Each group has `largestFieldMinT` / `largestFieldMaxT` (different numbers mean different field ranges), `repeats` (lowest, highest and spread of a device measured more than once) and `differences`: for every two devices `to` − `from` over every pair of their sweeps, absolute and as a fraction of the larger magnitude, and how many pairs have opposite signs. Repeats are never averaged, and no difference is called significant or not.
- `analyze compare` (`AnalyzeCompareCommand`, `CompareOfSamples`, `CompareTool`) compares aligned samples or conditions across a controlled growth or measurement variable (`--by`), enforcing matching substrate, harmonic, excitation (current and frequency), and (for growth variables) temperature. It outputs group summaries, pairwise differences, trends, a deterministic `cmp-…` result id, `leftOut` reasons, and optional standard PNG/JSON figures (`--figures <folder>`).
- `scaling` is `notComputed` because α/β require an explicitly chosen RT Dataset and device dimensions.

## Raw-value plots (`raw-plots`)

`raw-plots draw` (`RawPlotCommand`, `RawPlotRun`) draws every selected measurement as it was recorded, whatever its type: one horizontal axis per stretch of unchanged conditions and one figure per recorded signal. The display rules are in [specs/05](../../../specs/05_PLOT_RULES.md#raw-value-plots).

- **Input.** A standard Dataset, read as every analysis reads it (`resolveMeasurementInput`). A Source that has none is read from its stored bytes by the same file reader (`StoredSourceTableReader`); its registration does not change. Columns are found by their recorded names (`RawPlotTable`). Incomplete scans (`incomplete_scan`) are skipped.
- **Cutting** (`RawPlotSplitter`). The swept quantity is the one that keeps the others still for longest. A new piece starts only where a held condition (field, temperature, angle, current, frequency, harmonic pass) leaves its tolerance; a sweep out and back stays one piece. A frequency or current that jumps for fewer than five rows does not cut.
- **No review marks** (`RawPlotFigures`). Nothing is left out for its noise and no figure carries a `待核对` review mark. Harmonics come only from the file or a confirmed mapping (never guessed from the file name or lock-in amplitude), and trailing Zurich columns (11–20) are never plotted. Each plot's `review` array is always empty (`plotsToReview` stays `0` for report compatibility).
- **Loop size** (`RawPlotLoop`). Every field sweep has `loop`: ΔR (`height`), the window average of the 3ω analysis on the loop corrected as [physics §2–3](../workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md#2-preprocessing-every-loop-derived-quantity) says, divided by the recorded current, with its sign, or `absent` with the reason; `scatter`, the standard deviation of one reading, from how far each reading lies off the line between its neighbours (1.4826 × median ÷ √6); `ratio`, the distance of the two branches (2·|ΔR|) divided by the scatter; and `centre`, the middle of the recorded values. They sort and label. No plot is left out for them.
- **Labels.** `origins` says where device, temperature, current and harmonic were read: `file` (its own columns), `mapping` (the confirmed layout), `fileName`, `rule` (the Rules Book, from a folder name or another spelling), `person` or `guess`. A label nobody stated is missing, never filled in. `measuredAt` comes with its origin.
- **Maps.** Every AFM channel is drawn without levelling, flattening or zero shift; an RSM scan is drawn in its recommended view.
- **Storage** (`RawPlotStore`, the one writer). `_spinlab/raw_plots/index/<sampleUID>/<sourceID>.json` (`spinlab.raw-plots/v1`: inputs with revisions, each figure's signal, harmonic, conditions, empty `review` array and digest, and what was not drawn and why) the pictures under `_spinlab/raw_plots/images/`, and the drawn points as numbers under `_spinlab/raw_plots/curves/` (`spinlab.raw-plot-curves/v1`, canonical units, in recorded order, ten significant digits). They are not registered Plots. A Library backup leaves pictures and curves out.
- **Repeating.** A record made from the same inputs by the same rules (`fingerprint`) with all its pictures and curves is left alone, so only new or changed measurements are drawn. Every picture and the curves file must match the SHA-256 in the record; one that does not, or a record without `curvesSHA256`, is drawn again. The stored Source and Dataset files are checked in every run. A damaged one is listed under `failed` while the plots drawn before it stay, and a verified Dataset is still drawn when only its Source is damaged. `--all` also removes the records of Sources no Sample has any more.
- **Condition groups.** Refresh each selected Sample from its whole raw plot index, including unselected Sources. When a Sample directory or record cannot be read or validated, keep its last grouping and continue with complete Samples. When the index root cannot be listed, retain all groups. The run reports `partial` and explains the scope and cause in `detail`. Draw again after repair to refresh the groups.
- `table` gives the stored loops as CSV, one row per loop with its labels, ΔR, unit, `ratio` and empty `to_review` column (kept for CSV header compatibility), for reading many at once. It computes nothing.
- `mr-stack` reads stored MR field-sweep records and curves for one `--sample` (optionally filtered by `--device`), stacks them by temperature via `MRPlotComputation` (following [specs/05 § Combined figures](../../../specs/05_PLOT_RULES.md#combined-figures), falling back to recorded resistance with a warning when `R(0)` is unavailable), and writes `<device>_mr_stack.png` and `<device>_mr_stack.pdf` into `--out`. Read-only: takes no write lease.
- `draw` takes the write lease and is refused as `readOnly` while another SpinLab holds it. The report counts `drawn` and `unchanged` and lists `excluded` (left out by rule, such as `incomplete_scan`), `failed`, `withoutPlot` and `notFound` (a selected ID that names no stored measurement), each with its reason. Exit code: 0 `done`, 1 `partial` (something in `failed` or `notFound`, or an incomplete index), 3 nothing selected or not writable. An earlier file at `--out` is removed before the work starts, so a run that was stopped leaves no result; `topics submit` does the same.

## Measurement relay (`relay`)

`MeasurementRelay` moves a measurement folder from the Download folder to the personal archive, then into the Library, then to its raw-value plots. It is off until `relay on --watch <folder> --library <folder>` names the folder to watch; `relay off` stops it and `relay status` prints its record (`measurement_relay.json` in Application Support). It adds no import logic of its own.

- **What it looks at.** Direct subfolders whose name starts with a date (`20260101_…`), once their files have stayed the same for two minutes. Nothing else in the watched folder is opened.
- **Steps.** (1) *download*: the preview, checked by `InboxAgentAutoGate` with the input kept; one doubt anywhere stops the whole folder before anything is written. (2) *archive*: the copies, then every one read back with the planned bytes. (3) *library*: the Sources and Datasets, then every stored copy read back. (4) *plots*: drawn, then every record and picture looked up. (5) *cleaned*: when all four steps passed with no skipped, left-out or unreadable file, `InboxAgentInputCleanup.Runner` checks archive bytes, Library Source and local SHA-256 again and moves each input file to the macOS Trash, then removes emptied folders up to and including the batch root. A step starts only when the one before passed; `checked` names the last that did.
- **Incomplete scans.** The relay lists the files in `leftOut` and reports the reasons in `incompleteReasons`. A folder containing only incomplete measurements needs no import. Valid measurements in a mixed folder can proceed while all inputs stay in place.
- **Input.** Stopped or waiting folders stay untouched in the watched folder, and any batch that has skipped, left-out (`leftOut`), unreadable or unplotted (`withoutPlot`) files also stays where it is. Only a fully verified batch with every file eligible for `clean` has its input files moved to the Trash (never deleted directly).
- **Folder states.** `settling`, `done`, `waiting` (the Library is open elsewhere, tried again at the next run) and `stopped` (`problems` has every reason; one notification, none at night; tried again after ten minutes, so an added Sample or archive folder is picked up). A changed folder starts over; what is archived or stored already is found and not added twice.
- **New files in the archive.** The first complete inventory for each Library and archive pair marks existing paths
  as historical. They are never imported by a scheduled scan. Later additions wait for two quiet minutes. The same
  file selection, review rules, verified ingest and plotting run in place. The scan never trashes archive inputs.
  A second name for known content requires archive and Source readback and plot verification before completion.
  The persisted inventory keeps outcomes, distinguishes companion files from unclaimed files, and retries the latter
  with the usual stopped-batch interval. An unavailable cloud companion leaves the measurement waiting.
  Known Source content is not assigned again by a second name. Changed or missing files are reported in the relay
  record and leave stored Sources untouched. Metadata scans use size and modification time, without rereading
  unchanged file contents. Files that need an answer can be reviewed with `preview` and `apply` in place.
- **Who runs it.** The open app uses its existing Library write session. When it is closed, the background run ([PHONE_WRITEBACK_CONTRACT.md](../../PHONE_WRITEBACK_CONTRACT.md#who-collects-on-the-mac)) checks intake before publishing. It also draws stored measurements that have no plot record, however they were imported. `relay run --folder <name>` moves one folder on without waiting for the next run, but never before its two quiet minutes. Exit code of `run`: 0 done, 3 waiting or settling, 4 stopped.
- **A folder that stopped with a question** goes on with `relay run --folder <name> --answers <answers.json>`, the researcher's answers in the format of `preview`. They settle only the questions they answer, a remaining doubt still stops the folder, and they are kept with the folder until its files change.

## Standard 3ω figure set (`analyze figures`, `spinlab.inbox-agent.analyze-figures/v1`)

`analyze figures` (`ThreeOmegaStandardFigureRun`, with the page-independent `ThreeOmegaStandardFigureSet`) draws, for an explicit `--dataset`, `--source` or `--sample` selection, the loops of **all devices of a Sample at the same temperature together** (1ω, 2ω, 3ω) into the new (or empty) folder `--out`, which may not be inside the Library. It takes no lease, reads no plot setting, writes nothing in the Library and reads the Datasets exactly as `analyze run` does. The data file of a processed loop figure carries `harmonicReport`, with the 1ω check of each device pair, as in a saved update. Exit code: 0 `done`, 1 `partial` (an input could not be read, or a coverage row is a `readFailure` or `ambiguous`), 3 `nothingToDraw`. The default is the processed loops and nothing else: no HFE, WA, Hc or fit is run for a loop figure. `--views raw,processed,fit` chooses the views (`fit` adds the HFE lines and runs the extraction), `--with rahe-hc` adds R_AHE(T) and Hc(T), `--offset gap` offsets the loops vertically through `SeriesVisualPlanner` (not in the `fit` view). It prints a short summary (state, counts, the inputs that were not used grouped by reason with a count and three example Dataset IDs each, coverage by state, not-drawn reasons grouped by state with one example and at most five Samples each, image count and bytes, the contact sheet paths); everything is in `<out>/report.json`, the images and curve values in `<out>/figures/<figureID>.png` and `.json`, and `<out>/contact-sheet.png` shows the first requested view of every loop figure at once (further pages `contact-sheet-2.png` … when there are more than 40).

- **Loop figures** (`kind: loopOverlay`, `devices` lists every device in it, `device` and `referenceDevice` are null): one figure for each Sample, temperature (the comparison's tolerance), harmonic and excitation condition (current and frequency within the comparison's tolerances) that has at least two devices, with all those devices together; loops at another current or frequency are never overlaid and no temperature is interpolated. The views are `raw` (as recorded), `processed` (centred, linear background removed, [physics §2](../workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md#2-preprocessing-every-loop-derived-quantity); the default) and `fit` (processed, with the high-field extrapolation lines whose intercepts make R_AHE; on request). Visual styling, repeat numbering/shading, units, framing, and raw-view offset shifting follow [specs/05_PLOT_RULES.md](../../../specs/05_PLOT_RULES.md#axis-labels-and-units); the repeat number follows the Dataset ID (not the order of measurement), so a repeat added later can change it — cite the Dataset. The caption gives the number of sweeps per device and `repeats` the largest; with `--offset gap` or a raw-view constant shift, the caption and figure data `notes` record the shift values while the stored curve values in `.json` remain as recorded. Images are 800×560 PNGs written by the render pipeline, like every other picture. Figures of the old form (one device against the 0° device, solid and dashed sweeps, `referenceDevice` set) stay readable in saved updates; recompute finds such a figure in the batch figure that shows its Datasets.
- **Long captions** on the contact sheet are wrapped to two lines and cut with "…" inside their tile.
- **Against temperature** (`raheVsT`, `hcVsT`; only with `--with rahe-hc`): one figure per Sample and harmonic with every device, through `ThreeOmegaSampleComparison`. A temperature with no HFE stays absent (listed in the figure's data `absent`); the window average is kept in the data as a cross-check and never drawn in its place.
- **Comparability** is the comparison's own: temperatures within the tolerance, current and frequency within theirs. Device angle (`30deg`) and substrate orientation are different things; only the device name is read here.
- **Coverage** has one row for every Sample × temperature × harmonic (1, 2, 3), with the `devices` measured there and a `state`: `drawn` (at least one figure; the reason lists what was left out), `missingHarmonic` (no device, or only one device, records that harmonic), `readFailure` (never reported as missing; a row with a failure draws nothing), `fitFailure` (only when the `fit` view was asked for: the other views are drawn), `notComparable` (only one device was measured there, or the devices differ in current or frequency; a Sample with one angle only is listed this way) or `ambiguous` (two columns could be the signal, #398). `missingReference` appears only in updates saved in the old form. A Dataset that could not be read and has no temperature is its own row with `temperatureK: null`.
- `inputs`, `samples`, `figures` and `coverage` are the sections of the research update contract (#666) field for field; `budget` has the actual count and bytes of images and curve files and the projection for 20 Samples × 3 temperatures × 3 harmonics.

## HFE, WA and Hc as separate tools (`analyze extract`, `spinlab.three-omega.extractions/v1`)

R_AHE by high-field extrapolation (HFE), R_AHE by window average (WA) and the coercive field (Hc) are three independent tools in `ThreeOmegaLoopExtraction`: each takes the field and one processed loop (centred, background removed) as plain values and returns a value or a plain reason, and knows no Sample, Dataset, page, figure or other tool. HFE never stands in for WA or the reverse. HFE fits only the branch that comes back from the largest field and has no value when the loop is still open there ([physics §3](../workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md#3-ahe-value-of-one-loop)). The Workbench's combined calculation (`ThreeOmegaFitUseCase`), the fit view, R_AHE(T) and Hc(T) and this command all call them; there is no other copy.

`analyze extract [--dataset|--source|--sample …] --out <table.csv> [--only hfe,wa,hc]` reads the selected Datasets exactly as `analyze figures` does, runs the tools for the chosen methods (all three by default; `--only` is a filter of the same numbers, not another calculation) and writes **one new file** `--out` (it must not exist, and may not be inside the Library): the columns `sample, device, temperature_K, harmonic, method, value, unit, dataset, reason`, one row per Dataset × harmonic (1ω control, 2ω, 3ω) × method, in Ω for R_AHE and T for Hc; a method with no value has an empty `value` and the reason in `reason`. It draws nothing, takes no lease and saves nothing to the Library. It prints a summary of at most a few kB: state, table path, rows, values and absences per method, absences grouped by method and reason with counts, and the inputs that were not used grouped by reason. Exit code: 0 `done`, 1 `partial` (an input could not be read), 3 `nothingToTabulate`.

## Screening (`analyze screen`, `spinlab.screening/v1`)

`analyze screen` (`ScreeningRun`) answers which Samples meet a question. How to ask is in [Scientific Operations](../../SCIENCE_OPERATIONS.md#which-samples). It reads every Sample with a 3ω measurement (or those of `--sample`) through `ThreeOmegaReadOnlyAnalysis`, so the values are those of `analyze run`: R_AHE of 1ω, 2ω and 3ω by HFE and by WA, each from the same tools and the 1ω one from the same sweep as the higher harmonic. It takes no lease, writes nothing in the Library and draws nothing of its own.

- **The engine stands alone.** `ScreeningEngine.report` takes the question and plain measured values and gives the report (`ScreeningReport`). It knows no Library, no kind of measurement, no figure and no limit of a condition. It is a module of its own without any dependency (`SpinLabScreening` in `Package.swift`), so the compiler refuses any use of SpinLab in it; SpinLab sees what is `package` there. `ScreeningStandsAloneTests` fails when it imports anything but Foundation, touches a file or keeps a state. It is not one of the analyses in `Analysis/`: it takes a question beside the data and compares everything measured on a Sample, while those take one table and report on one set of conditions. SpinLab's side is around it: `ScreeningRun` reads the 3ω values, gives the id and draws the figures, `ScreeningStore` keeps the run. `ScreeningReferenceTests` holds the answers over made-up data word for word.

- **One group** is what one Sample's devices gave at one temperature, current and frequency, within the tolerances of the sample comparison. Conditions see one group at a time, so 1ω and 3ω are never taken from different temperatures. A Sample matches when one group meets the whole question.
- **Three answers.** `yes`, `no` and `cannotJudge`. A harmonic that was not recorded, a loop without a value, or a limit that lies inside the repeats gives `cannotJudge`, and `and`, `or` and `not` pass it on. A Sample is a `no` only when everything needed was there and every file could be read. A group measured at one angle only does not count against a Sample that other groups decide.
- **The angle rule** (`AngleDependenceCondition`). An angle spans all its values: repeats and several devices at one angle widen it, nothing is averaged. The difference between the angles is at least the largest gap between two spans and at most the whole range, in percent of the largest magnitude. `varies` needs at least its limit, `flat` at most its limit. When an angle that was measured has no value of the harmonic, agreement of the others is not enough. The reading noise is not part of this rule: a loop lost in noise has no HFE ([physics §3](../workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md#3-ahe-value-of-one-loop)).
- **Scored higher harmonics** (`ScoreHigherCondition`, `scorehigher(2w, 3w[, strategy[, threshold]])`) keeps the structural 1ω exclusions of `HigherOnlyCondition` and delegates scoring to a replaceable `HigherOrderScoringStrategy` registered in `HigherOrderScoringStrategies.all` (default: `bottleneck` via `PhysicsBottleneckScoringStrategy`, threshold `50`). It partitions every Sample into `notMultiAngle` (at most one readable angle), `needsRemeasurement` (multiple angles with no aligned 1ω + higher-harmonic pair), or `evaluable` (scored continuously on `0...100` with optional `score`, `scoreBreakdown`, `bucket` and `strategy` fields). Existing conditions leave those fields `nil`.
- **Higher harmonics only** (`HigherOnlyCondition`, `higheronly(2w, 3w, 30%, 10%, 8)`) asks for a dependence of 2ω or 3ω without one of 1ω, on usable loops:
  - *Difference.* By the angle rule, by HFE and by WA, the higher harmonic has to reach the first limit and 1ω to stay within the second, at the same angles of one group. The HFE difference has to exceed its error.
  - *Usable.* The strongest loop of a harmonic in the group needs the signal-to-noise ratio (third limit): |WA| over the noise of a point. The angle with the largest HFE needs it too, or it is left out; a weak angle can be the small one. An open loop and one whose even part is larger than the largest |WA| are left out ([physics §3](../workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md#3-ahe-value-of-one-loop)).
  - *1ω scale.* Where the 1ω values of a group jump by a factor of 2.8 to 3.4 between angles, the side with fewer angles (the larger values when equal) is left out at every temperature of the Sample, and named in the reason. The jump is an instrument scale, not a dependence on the angle.
  - *1ω sign.* The angles whose 1ω has the opposite sign of most angles in the group are left out of that group and named in the reason; without a majority none is. In one film at one temperature the 1ω AHE does not change sign with the direction of the current, so such a device is not comparable.
  - *Answers.* `cannotJudge` only for what was not measured: a second angle, or 1ω at the angles of a difference that is there. Anything else that is not a `yes` is a `no`, also loops too poor to show a dependence.
  - *Caveats* of a match: one temperature only; weak evidence, when the largest difference is below three times its error. The finding keeps every loop it used with its quality.
- **The same current** is required, so R_AHE of 2ω and 3ω (V_AHE / I) is never compared across currents.
- **Order.** More angles first, then more repeated angles, then the name.
- **The run** (`ScreeningStore`) is kept in `screenings/<id>/` of SpinLab's own data folder: `result.json` (every Sample with every value, Dataset and revision), `index.html` (the same to read) and the loops of the matching groups drawn by `analyze figures`. The id is made from the question, the data and the result, so the same question on the same data has the same id and is saved once. `--run <id>` asks again: `same`, or `changed` with the Datasets added, revised or gone and the Samples whose answer changed (`spinlab.screening-repeat/v1`). An id that was never saved is refused.
- **Output.** A page (`ScreeningDigest`, `spinlab.screening-digest/v1`): every match in one line with the numbers that decided at its clearest condition, with scores the three matches just above the limit and the three Samples just below it (`nearTheLimit`), the Samples that cannot be judged by reason, the counts and the `page`. `--run <id> --detail <sample,…> [--temperature <K>]` gives every angle, value, Dataset and figure of a Sample in that run, whatever its answer, and calculates nothing (`spinlab.screening-detail/v1`). `--out` writes the whole list: the matches with the values of every angle and the paths of their figures, and the reasons for every other Sample (`spinlab.screening-summary/v1`). Exit code: 0 `done` or `same`, 1 `partial` or `changed`, 3 `nothingToScreen`.
- **Adding a condition.** One type that conforms to `ScreeningCondition` (its words, its arguments and its verdict on a group with all devices of the Sample, with the other groups at hand) in a file of its own under `Workbench/Screening/Logic`, and its name in `ScreeningConditions.all`. It carries its own limits, and its own score of a Sample when it gives one. A condition computes no physical value of its own. Another kind of measurement is a source of its own beside `ScreeningRun` that makes the same plain values; the engine stays as it is.

## Screening tasks of a topic (`topics screen`, `topics submit --approve`, `spinlab.research-screen/v1`)

How an agent uses them is in [Scientific Operations](../../SCIENCE_OPERATIONS.md#a-screening-task-of-a-topic); what the stored result means is in `specs/03_DATA_MODEL.md` ("Research Topics"). Both (`ResearchScreenCommand`) use the engine above for every Sample of the Library.

- **The task** (`ScreeningTask`) is one line of the current Research Plan: `筛选`, `筛选任务`, `任务` or `Screening`, a label, the topic in parentheses, a colon, the question, and the researcher's conditions after `规则：` or `Rule:`. Topic and rule may be left out; full-width signs in the rule are read as `( ) , %`. The topic is its id, its title or a part of the title that fits one topic only; the task is refused in every other topic. No command takes the question or writes the rule. A label that is missing or there twice is refused.
- **What an agent finds.** `topics show` lists the tasks that name the topic (`screeningTasks`): question, rule, `next`, and the state of the newest result: `notScreened`, `current`, `changed` (the measurements changed since) or `ruleChanged`. `usedRule` is false when that result was found with other conditions. When the plan cannot be read, the topic is still shown and `screeningTasksUnread` says why.
- **`screen`** saves the run as `analyze screen` does, adds it to the rounds of the task (`ScreeningTaskStore`, `screenings/tasks/` of SpinLab's own data folder) and prints its page (`spinlab.research-screen-digest/v1`) with the question and the round, without a run id. `changes` compares it with the result of this question published last: matches added and gone, each with today's reason, matches with other numbers, the earlier conditions when they were others, and how many Datasets came, were revised or went. `--detail <sample,…> [--temperature <K>]` shows the numbers of a Sample in the result shown last, with the Datasets behind them (`datasets`), ready to be named as evidence; it screens nothing and is no round. `--out` writes the whole list (`spinlab.research-screen/v1`). Without `--where` it uses the rule. Other conditions than the rule need `--reason`; without a rule in the plan every round from the second on does. The list starts again after a published result and when the line in the plan changed. Exit code 0, or 1 when a measurement could not be read.
- **`topics submit --approve <label>`** approves the result shown last. SpinLab screens once more with the conditions of the last round and refuses when the answer has another id than the one shown, so new or revised data has to be looked at first. This second look is not replaced by comparing Dataset revisions: the answer also rests on confirmed channels, Sample names, the files themselves and the version of SpinLab, which can change while every revision stays. The figures are the ones `screen` drew: it seals them with their whole set (`figures.seal`), and a set that is missing or changed is drawn again. With `--draft` the result and the analysis become two updates, the result first, stored by one save (both or neither; a draft that is refused leaves no screening behind) and sent by one sync with one page check; `screeningUpdateID` names the first. With `--topic` alone only the result is published. Run again, it stores nothing twice and only finishes sending. The earlier `topics screen-approve` is refused with this command named.
- **The update** carries `screening` (`ResearchScreening`), with the rule the plan gave, the plan's revision, no claims, no evidence, and the synthesis of the update before it. A draft file with `screening` is refused.
- **Out of date.** `topics show` and the topic's `status.json` list each screening result as `current` or `changed` by comparing the 3ω and unnamed Datasets it recorded with those of the Library. The website learns it with the next publish of the topic.

## Research topics (`spinlab.research-save/v1`)

`topics` (`InboxAgentCommandLine+Topics`, `ResearchTopicService`) keeps Research Topics and their immutable updates in a V2 Library; the data meaning is in `specs/03_DATA_MODEL.md` and the storage in [ARCHIVE_STORAGE.md](../library/ARCHIVE_STORAGE.md#research-topics).

The effect of every command (reads, writes, may leave this Mac) is classified once in [Scientific Operations](../../SCIENCE_OPERATIONS.md#boundaries); `scripts/check_agent_command_effects.py` keeps it complete. For `topics`: `plan`, `list`, `show`, `draft` and `publish-scope show` read; `screen` writes only in SpinLab's own data folder; `save` and `submit` write one update to the Library (`submit --approve` with a draft: two); `publish` and the last step of `submit` can send it to the authorized site; `publish-scope set` only leaves a waiting request, a person confirms it in SpinLab's Publish page, `clear` removes it, and `confirm-isolated` confirms a waiting request in isolated launches only.

- `topics plan` returns the current Library's confirmed `{revision, markdown}` without taking a write lease. An empty Library returns revision 0 and an empty string. The optional top-level draft field `planRevision` pins a saved version for `save` and `submit`. A non-positive or missing revision is refused when specified. Existing drafts may omit this field.
- `topics plan`, `list`, `show` and `publish-scope show` name the Library they read (`library`), which is the folder a command that writes needs as `--library`. `topics list` and `topics show --topic <id>` read only (no write lease). `show` prints where the topic stands (`ResearchTopicBrief`): its updates by title, the latest synthesis with the words and limits of every claim it names and the later claims that revise it (`revisedBy`), the open experiments, the evidence Datasets that were `revised` or are `missing`, and the screening tasks. `--update <id>` gives the claims, evidence and synthesis of one update. `--out` writes the whole topic with every figure and coverage row and the state of every evidence Dataset (`spinlab.research-topic-show/v1`).
- `topics draft --topic <id> [--out <new draft.json>]` (`ResearchDraftCommand`) prints or writes the start of the next draft: the topic, the current `planRevision`, the synthesis of the latest update and empty title, summary, author name, claims and evidence, which a save refuses. An experiment that was done or cancelled is not taken over. With `--out` it prints the update the draft continues (`baseline`), both plan revisions and the items taken over (`spinlab.research-draft-start/v1`); an existing file is never replaced. It keeps no file by itself.
- **What was carried over is marked** (`ResearchCarryOver`). In the synthesis of every saved update, an item taken over from before carries `沿用上次，未复查`: an earlier claim under `known` or `uncertain` in its `note`, a conflict or an experiment at the end of its text, which the topic page shows. SpinLab sets the mark when it saves, also when the draft left it out. It is not set where this update has a claim `against` that claim, where the conflict or experiment changed, or where the item says what was looked at: `"note": "已复查：<what>"`, or `（已复查：<what>）` at the end of the text. Such a statement holds for that update only. The mark is no part of an update's content: the same draft with or without it is the same update. The result names the marked items (`carriedOver`) and what the latest update held and this one does not name (`leftOut`: claims and open experiments). A screening result takes the synthesis over as it stands.
- `topics save --draft <draft.json>` (`spinlab.research-draft/v1`) creates a topic (`topic.title` and `topic.question`) or adds an update (`topic.id`). `--figures <folder>` names a prepared folder with `figures.json` (`spinlab.research-figure-set/v1`: figures, coverage, inputs) next to the files it names; without it the update has no figures. **Only SpinLab's own figures are accepted:** every figure of the folder must carry the `origin` that SpinLab wrote when it drew it (`source`, `tool`, `method`, `parameters`, the SHA-256 of picture and data, and a seal made with a key that stays in SpinLab's own data folder). A folder made by hand, a picture replaced under the same name, or edited data, references or metadata is refused (`refused`, the figure named in `problems`) and nothing is written. The one caller that makes such a folder is `topics submit`; there is no way to save an outside picture as a standard figure. `topics publish` checks the stored pictures against their hashes and seal again and refuses a topic whose figure changed after it was saved. A stored figure without an `origin` is still read, but `topics publish` refuses it (a plain reason names the figure); an update without figures publishes as before. When the Library is not open elsewhere, the command takes the write lease, validates everything and writes directly (`writer: "command"`). When SpinLab already holds that Library writable, the command hands the prepared draft and figures to that app via `ResearchTopicSaveQueue` (`research-save-requests/` in SpinLab's own data folder, or the isolated config folder in an isolated launch) and waits for it; the app re-validates at write time and saves through `ResearchTopicService` (`writer: "app"`). The open app looks for requests about once a second. The app answers as long as it runs, also after its window was closed (`ResearchSaveResponder`). The command waits up to 15 s for the app to claim its request (and withdraws it if none does); once claimed it waits for the answer for up to 600 s, so a full figure set does not time out, and never withdraws a request the app is writing. If that limit passes, `noAnswer` says the request was claimed: run the same command again, the same content is never stored twice.
- **The draft.** Below is a whole one for an existing topic; for a new topic give `"topic": {"title": …, "question": …}`. `kind` is `newMeasurement`, `recomputation` or `correction`; the `state` of a claim `supported`, `uncertain`, `conflicting` or `withdrawn`; its `change` `new`, `supports`, `revises` or `overturns` (all but `new` name the earlier claims in `against`). A reference without `updateID` means this update. Lists without content may be left out. `supported` and `conflicting` claims need `evidence`, the others `evidence` or `limits`. How to write `next` is in [Scientific Operations](../../SCIENCE_OPERATIONS.md#continuing-a-topic). `localOnly` stands in the example only because it is not to be sent: [leave it out](../../SCIENCE_OPERATIONS.md#boundaries) otherwise.

```json
{
  "schema": "spinlab.research-draft/v1",
  "topic": {"id": "top_…"},
  "kind": "newMeasurement",
  "title": "The repeated 60° sweep does not show the smaller 3ω loop",
  "summary": "The two 60° sweeps at 70 K disagree; 0° was not repeated.",
  "author": {"kind": "agent", "name": "Claude"},
  "claims": [
    {"id": "c1", "text": "The 60° sweeps at 70 K disagree.", "state": "conflicting", "change": "revises",
     "against": [{"updateID": "upd_…", "claimID": "c1"}], "scope": "70 K, 2 mA rms, HFE",
     "limits": ["0° was not repeated"], "evidence": ["e1"], "counterEvidence": ["e1"]},
    {"id": "c2", "text": "Whether the device difference comes back is open.", "state": "uncertain", "change": "new",
     "limits": ["one repeat of one device"]}
  ],
  "synthesis": {
    "known": [{"updateID": "upd_…", "claimID": "c4"}],
    "uncertain": [{"claimID": "c2"}],
    "conflicts": [{"text": "Old and new 60° sweeps.", "claims": [{"claimID": "c1"}, {"updateID": "upd_…", "claimID": "c1"}]}],
    "next": ["M01 [measure, partly done] PN999, 0° and 60°, 70 K, 2 mA rms. Why: the 60° sweeps disagree. Remaining: the 0° repeat. Changes the judgment if: 0° also moves."]
  },
  "evidence": [
    {"id": "e1", "sampleUID": "smp_…", "harmonic": 3, "datasets": [{"id": "ds_…"}], "quantity": "R_AHE", "method": "HFE"}
  ],
  "localOnly": true
}
```

- **Evidence numbers are filled by SpinLab.** For the 3ω `R_AHE` (`method`: `HFE` or `WA`) and `Hc` (no `method`) of one Dataset, the agent writes only the selection: `sampleUID`, `datasets` with one `id`, `harmonic` (1–3), `quantity` and `method`. SpinLab computes the value from that Dataset, as `analyze extract` does, and stores value, unit (Ω, T), device, temperature, current, frequency, Dataset revision and `computed` (`signal`, `algorithm`). Each evidence item has one of three outcomes:
  - *Filled.* Whatever the draft states as well is only compared: value to a relative 1e-9 in the unit Ω or T, temperature to 0.2 K, current and frequency to 1%, device and Dataset revision exactly. A difference refuses the save and names both values.
  - *Refused with the reason.* The harmonic or method is missing, the method is another one, the quantity is an alias (`RAHE`, `coercive field`), the Dataset has no such harmonic or its channel is not confirmed, two lock-ins record it, the loop gives no such number, or the Dataset cannot be read. A window average never stands in for an HFE.
  - *Not computed by SpinLab.* Another kind of measurement, several Datasets, a Dataset with 1ω only, or another quantity. The item is stored as written, must name its Dataset revision, and is shown as "Entered by the agent, not verified". An item with neither quantity nor value carries no mark.

  All problems of a draft are listed together, and any problem means nothing is written. A draft that carries `computed` is refused. When the text and the selection equal the topic's latest update but SpinLab's numbers have changed since, the save is refused with the old and the new values: rewrite the judgement for the new numbers. Updates saved earlier are never rewritten.
- **A tool result goes in by its id.** `"toolResults": ["sym-1a2b3c4d"]` in the draft names results of analysis tools, nothing else. SpinLab (`AnalysisToolPublication`) runs the analysis on the Sample once more, as the Library is today, and stores what comes out: the answer, the table of values, the Datasets and revisions, and the source of the method. It refuses a result that does not come out again and one whose table somebody handed in. An id is known only on the Mac that calculated it; the refusal of an unknown one says how to calculate it again. A claim cites the result by its id in `evidence`. What may not go in as a result may always be described in the text, which is never checked for its words: the pages mark the one `SpinLab Computed` and the other `AI Analysis`.
- Result `state`: `saved` and `alreadyStored` (exit 0), `refused` (a list of `problems`), `readOnly` (blocked by a migration marker) and `noAnswer` (the open app did not answer before the timeout and the request was withdrawn; an app still running an older version leaves the request alone, so quit and reopen SpinLab after an update), all exit 3 with nothing written. A bad command or an unreadable record is exit 2. Optional `"localOnly": true` in the draft keeps the update on this Mac (`savedHere`); otherwise, once saved, SpinLab syncs the topic when a matching authorization exists (when the app is closed, `topics save` records `syncPending` and `syncNote` for background or `topics publish` recovery). An update saved with `localOnly: true` or without a matching authorization is marked `localOnly: true` on the stored update and is never carried out by a later publish of the same topic; only a person can release it from SpinLab's Publish page.

- `topics publish --topic <id> --verify-only <update-id>` checks the latest pushed update at its authorized site. It updates local sync status without running Git or publishing. Check `syncState` for `pageReadable`. If `accessDenied` is true, correct the Access policy or desktop credential before trying again.
- `topics publish --topic <id>` publishes that topic to the authorized private Web Library (`public/research/` only, Contract v1 web layout with `index.json` and `status.json`) and prints `spinlab.research-publish/v1`: `state` (`localOnly`, `savedLocally`, `pushed`, `pageVerified`, `refused`), optional `syncState` (`savedHere`, `syncPending`, `pushed`, `onlineDataMatches`, `pageReadable`), `pageReadable` (`readable`, `notReadable`, `notVerified`), `changedFiles`, `checkedWhere`, `reason`, `problems`, `changed`, `commit`, `topicLink` and `updateLink`. Exit 0 only for `pageVerified` (check `pageReadable` / `syncState` for rendered readability), 1 for `pushed`, 3 otherwise. It needs no write lease. Without an authorization that matches Library, topic, remote and branch, nothing leaves the machine. How it works, what it changes, exit codes and how it recovers: [RESEARCH_TOPIC_SYNC.md](../publish/RESEARCH_TOPIC_SYNC.md).
- `topics publish-scope show | set | clear | confirm-isolated` reads, requests, removes or (in isolated launches only) confirms the researcher's authorization (remote, branch, site, audience, covered topics). **`set` only leaves a waiting request; nothing is sent until a person confirms it inside SpinLab's Publish page.** `show` is safe to run any time; it reports `authorized`, `unconfirmed` (pre-confirmation record), `pendingConfirmation` or `none`, and whether the record matches the Library. `confirm-isolated` refuses normal launches. Words are read strictly; a remote with any sign-in part (user name, password or token) in an http(s) address, a plain-http site that is not local and an unknown topic are refused.

## One entry for a research request (`topics submit`, `spinlab.research-submit/v1`)

`topics submit --draft <draft.json> [--approve <label>] [--dataset|--source|--sample …] [--views …]` (`ResearchSubmitCommand`) finishes a research request in one command, by the existing parts in order, and adds no calculation, store or publish path of its own. What is wrong with the draft as far as it shows without a figure (references, Datasets and their revision, missing text) is refused before anything is calculated. When another SpinLab has the Library open, `submit` and `screen` first ask it whether it takes the result (`asking-<id>.json`, same folder, same schema as the request). The app answers this also while it is busy with another save. Without an answer within 15 s (an app that was updated while it was open, or hangs) they stop with the reason before anything is calculated.

`topics submit --topic <id> --tool-result <id,…>` adds results of analysis tools to an existing topic without a draft (`ResearchAddResults`). SpinLab checks them as above and writes the whole update: no claim, and the synthesis of the topic as it stands. Results the topic shows already are left out; when all are there, `save.state` is `alreadyStored` and only the sending is finished. Steps 0 and 1 below do not apply. What a result means still goes into a draft.

0. **Screening**, with `--approve` only: the result SpinLab showed last for that task is checked and goes with the draft ([above](#screening-tasks-of-a-topic-topics-screen-topics-submit---approve-spinlabresearch-screenv1)).
1. **Figures and coverage** (`analyze figures`, `ThreeOmegaStandardFigureRun`) for the selection, drawn by SpinLab in this run, so an agent cannot leave a Sample of the selection out. Without `--dataset`, `--source` or `--sample` the selection is every Sample the evidence names (`selection: "evidence"`, otherwise `"given"`). A draft without evidence is judgement only: it has no figures and nothing is analysed. An evidence item that names no `figures` gets the loop figures of the same Sample, harmonic and temperature that show its device (the ids exist only once the figures are drawn); when the draft leaves the device or temperature to SpinLab, it gets the loop figures of that harmonic that hold its Dataset; one that names figures keeps them.
2. **Save** (`topics save`, directly or through the open app, `writer: "command"` or `"app"`).
3. **Sync** through `ResearchTopicSyncCoordinator` (`topics publish` / `ResearchTopicPublisher`) when an authorization matches and the draft is not `localOnly`; otherwise the update stays on this machine with the reason (`localOnly`). When the open app saved it (`writer: "app"`), the app runs the sync asynchronously and `submit` observes the recorded sync state instead of starting a duplicate publish. It waits as long as the app's publish may take (push, site, page check), and reports what the page check recorded.

For multi-device harmonic reports, select every relevant Dataset in one submission, including new angles. Processed loop overlays carry the optional Workbench supplement in their sealed data files. The figure origin records `harmonicReport=v1`. Each loop figure records the condition Workbench grouped it under (`conditions.group`), and the reader builds its rows from that, without a pair selection argument. A later measurement belongs in a new update under the same topic. Existing updates remain readable without the supplement.

`submit` answers with identifiers, the confirmed selection, counts and anomalies, not file paths or data columns. Each evidence item that still has no figure after the matching is listed in `evidenceWithoutFigure` with the reason (nothing matched, or the item has no harmonic), so a judgement with zero figures is visible as such. `retryable` says whether running the same command again can finish what is unfinished; `missing` names what this Mac lacks (the publish helper, a system tool) when it cannot; `next` says what to do. The result's `state` is `pageVerified`, `pushed`, `savedLocally` (the Library has it; sending is unfinished: offline, rejected, interrupted), `localOnly` (kept here, `reason` says why, usually no matching authorization) or `notSaved`; `step` is where it stopped (`figures`, `save`, `publish`) or `done`. It also carries optional `syncState` (`savedHere`, `syncPending`, `pushed`, `onlineDataMatches`, `pageReadable`) and `pageReadable` (`readable`, `notReadable`, `notVerified`). It also has `topicID`, `updateID`, `topicLink` and `updateLink` (the update's own link, also when the content was stored before), `analysis` (`notRun` without a selection, `done`, `partial`, `nothingToDraw` or `failed`: what the calculation of this run came to, which exit code 0 does not say), `figures` (state, image count and bytes, seconds), `inputs` (`selected = analyzed + excluded + failed`, and every input that was not analysed with its reasons), `coverage` (`total`, `byState` and `notDrawn`: every Sample × temperature × harmonic × device without a figure, with its state and reason; `readFailure` and `ambiguous` are not missing measurements), `save` and `publish`. Exit 0: `pageVerified` or `localOnly`; 1: `pushed` or `savedLocally` (run the same command again); 4: saved, but running again will not help (`missing`, or the publish was refused: read `reason`); 3: nothing was saved. Every figure of the update carries its `origin` (Dataset revisions in `datasets`, `method`, `parameters`).

A failure names its step and keeps what is already safe. The same command run again recomputes the figures (they are the same for the same Datasets), stores nothing twice (`save.state: "alreadyStored"`) and finishes the publish. `--out` may not be inside the Library; in an isolated launch it must be inside the isolated folders. The draft never sets or widens the publish authorization: `topics publish-scope set` only leaves a waiting request, and only a person confirming it in SpinLab's Publish page authorizes sending.

`webSampleID` of a figure set's `samples` is the Sample record's `id`, the one the Library page uses, so a topic page opens the right Sample and back. The end-to-end acceptance of this entry is `scripts/research_e2e.py` ([RESEARCH_TOPIC_SYNC.md](../publish/RESEARCH_TOPIC_SYNC.md#end-to-end-acceptance)).

## Analysis tools (`tool <name>`)

`tool list` names the analyses, `tool <analysis> --help` explains one; both are made from what the analyses say about themselves. When to use them and how to report: [Analysis Tools](../../ANALYSIS_TOOLS.md). How an analysis is made and what it takes: [Analysis/README.md](../../../Analysis/README.md), [Analysis/INPUT.md](../../../Analysis/INPUT.md).

- **The analyses stand beside the screening engine and alone.** `Analysis/` is a Swift package that knows nothing of SpinLab: a table in, a report out. SpinLab uses it through the entry everybody has (`Analysis.run`) and knows no analysis by name.
- **SpinLab's side** is `AnalysisTools/Results/`: `AnalysisLibraryTable` writes the values of a Sample as that table (`R_AHE` as `analyze run` gives it, a row for each Dataset and harmonic; values within the limits SpinLab compares devices with count as one temperature, current or frequency; for an analysis that asks for `voltage`, every reading of every sweep as the Dataset has it, also where there is no `R_AHE`), `AnalysisOfSamples` runs an analysis on it (`spinlab.analysis-samples/v1`: `results` with ids and the analysis's own words, `leftOut` with every value and file that is in no result and why). Exit code 3 when nothing could be analysed.
- **The id** (the first three letters of the analysis and eight hexadecimal digits) stands for the table, the analysis and its version. The result is kept in `tool-results/` of SpinLab's own data folder; `--result <id>` calculates it again from the kept table, with exit code 1 when today's answer differs. A research draft names it by this id ([below](#research-topics-spinlabresearch-savev1)). The version rises with every change that can change an answer.

## Recomputing a saved update (`analyze recompute`, `spinlab.research-recompute/v1`)

`analyze recompute --topic <id> [--update <id>]` (`InboxAgentCommandLine+Recompute`, `ThreeOmegaResearchRecompute`) reads a saved research update (the topic's latest unless `--update` names one) and recomputes its numbers from the Datasets it recorded with today's code, reading and fitting them exactly as `analyze figures` does, without drawing. It takes no lease and writes nothing in the Library; `--out` may not be inside it. Exit code: 0 `unchanged`, 1 `changed`, `mismatched` or `partial`, 2 for a bad command or an unknown topic or update.

- `datasets`: every Dataset the update names, with the revision it recorded, the revision now and `current`, `revised` or `missing`. A revised Dataset is recomputed from its current revision (old revisions are not kept); a missing one is listed under `notCompared` and none of its numbers are compared.
- `changes`: every number that differs by more than a relative 1e-9 (a curve against its own largest value): the stored figure data's sweep facts (R_AHE by HFE and window average, Hc, temperature, current) and curve values, each coverage row's state, and each evidence item that is the R_AHE (by HFE or window average) or Hc of one Dataset at one harmonic. Coverage is computed for the loop views the update was saved with, so `fitFailure` can appear only when the fit view was among them. A Dataset that is in no figure and no evidence is read again from the update's `inputs`; its revision was not recorded, so a coverage row of its Sample without a figure that differs goes to `notCompared`, and so does the Dataset itself when it was revised after the update was saved. Evidence is compared with the number of its own method: `HFE` (also when no method is given), or `WA` / `window average` for the window average; neither stands in for the other. Each change names where it is, the recorded and recomputed values, the relative difference and its `basis`: `sameRevision` (the same data gave another number, so the computation changed) or `revisedDataset`. A changed number that the agent had entered carries a `note`: it may have been copied wrong, and another Dataset of the update that gives this very number is named.
- `mismatches`: every unit or condition (`device`, `temperature`, `current`, `frequency`) an agent entered that disagrees with the Dataset, with the recorded and the actual one. It is a wrong record, not a change of the computation. The tolerances are those of saving, so rounded conditions are no mismatch; a value in another known unit (mΩ, mT, Oe) is converted first. `state` is `changed` when there are changes, else `mismatched`, else `partial` when something was not compared, else `unchanged`.
- `notCompared`: everything that could not be matched, with the reason (another quantity or method, evidence combining several Datasets, a value without a unit, a figure no longer drawn). Nothing is guessed. `checked` counts what was compared.

## Old growth conditions (`growths`, `spinlab.growth-conversion/v1`)

`growths` (`GrowthConversion`) gives Batches that only have the original text of their growth conditions one Growth record each, for all Samples of the Batch. The readings come from a plan (`spinlab.growth-conversion-plan/v1`: per Batch the Growth Type, the fields, the stored text and numbers that were reviewed, and every Sample). A plan holds real sample data: it is made and reviewed outside the app and never enters the repository.

- `growths check` reads only and reports what would be written. `growths convert` takes the write lease (SpinLab must be closed) and writes through the Growth commit boundary.
- Nothing is written unless every Batch passes. A Batch is refused when it has Growth records already, when its text, numbers or Samples differ from the reviewed ones, or when a value breaks the Growth rules. Running the same plan again writes nothing.
- The old text and numbers stay stored. A value read from other text, or inferred, keeps that text and says so in its provenance.
- `state` is `checked` or `converted` (exit 0), `partial` (exit 1: a write failed and the Batches after it were not touched) or `refused` (exit 3, nothing written).

## New Batches (`new-samples`, `spinlab.new-samples/v1`)

`new-samples` (`NewSampleBatches`) creates new Batches with their Samples and first Growth in a V2 Library, through the same creation entry as the New Sample window and the phone page. The plan (`spinlab.new-sample-plan/v1`) is made outside the app, holds real sample data and never enters the repository. Per Batch it gives a `submissionID` (a new UUID), `batchID`, `substrates` (`treatment`, `material`, `orientation`; one Sample each; an empty treatment means untreated), `growthType`, `growth` (Tag ID to the value as typed) and an optional `note` for every Sample.

- `new-samples check` reads only and reports the Samples and values that would be written, and in `notGiven` the Growth fields without a value. `new-samples create` takes the write lease (SpinLab must be closed).
- Nothing is written unless every Batch passes. Without a Rules Book the command stops. A Batch is refused when it is already in the Library, when a substrate, Lab or material is not in the Rules Book, when a field does not belong to the Growth Type, or when a value cannot be read. The New Sample window adds Samples to an existing Batch; this command does not.
- The Sample and Growth identities come from `submissionID`. Running the same plan again writes nothing (`alreadyCreated`), and completes a Batch that an interrupted run left without its Growth.
- `state` is `checked` or `created` (exit 0), `partial` (exit 1: a write failed, that Batch was taken back and the ones after it were not touched) or `refused` (exit 3, nothing written).

## Read-only Library access (`library`)

Three general read-only commands give agents full read access to a V2 Library through SpinLab's existing readers, without adding physics-specific endpoints (#1012 Stage 1):

- **`library query`** (`spinlab.library-query/v1`): lists active (non-trashed) Samples (including Samples with no measurements), standardized Datasets, Source-only entries, `conflicts`, and `decodeIssues`. Filter with `--sample <name, uid or batch,…>` and confirmed `--workflow <id>`. Every metadata and condition field carries its value, `origin`, and `note`; unrecorded fields stay `null` with `note: "未记录"`.
- **`library export-table --dataset <id> --out <folder>`** (`spinlab.library-export-table/v1`): decodes a `measurement_table_v1` Dataset through `VersionedMeasurementTableCodec` (both codec v2 mapped and codec v1 legacy unmapped) and writes every row and column without truncation to `<out>/table.csv` (via `CSVText.table`) plus `<out>/metadata.json` containing `tableSHA256`, `datasetSHA256`, `sourceSHA256`, `revision`, `workflow`, `measuredAt`, `conditions`, `mappingProvenance`, `diagnostics`, `conflicts`, and per-column descriptions (`csvColumnName`, `rawHeader`, `physicalQuantity`, `unit`, `sourceUnit`, `harmonic`, `component`, `amplitudeBasis`, `valueOrigin`, `role`, `channelSlot`, `meaningConfirmed`, `meaningNote`).
- **`library raw-file --source <id> --out <file>`** (`spinlab.library-raw-file/v1`): copies any stored Source's original bytes regardless of file type or standardization state, verifies SHA-256 against the asset record before writing and against the output file after writing, and writes nothing if verification fails.
- **Conflict reporting**: when active Sources of the same Sample share the same file name and have different SHA-256 digests, all three actions report the group instead of picking one (`conflict` when `measuredAt` matches, or `possibleConflictUnknownTime` with `"可能冲突，时间未知"` when `measuredAt` is missing).
- All three actions take no write lease, refuse `--out` inside the Library (and `export-table` refuses `--out` containing the Library), and check every argument with `StrictArguments`.

## Limits

A preview reads the input folder, the archive root and the Library, and writes none of them. Reading the Library
database may create SQLite's transient `-wal`/`-shm` side files, as the app does.

The confirmed run only adds files, and it does not check whether a synced folder (OneDrive, iCloud) has finished
uploading them. SpinLab cannot stop the Agent's own shell from writing files directly: these rules hold for what
SpinLab writes, not for anything the Agent writes by other means. Moving files into new folders inside the archive
is not offered.
