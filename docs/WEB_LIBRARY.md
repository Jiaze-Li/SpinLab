# Web Library

How the static Web Library is built, published and edited as a whole. How research topics are published and kept in sync is in [Research topic publishing](architecture/publish/RESEARCH_TOPIC_SYNC.md); the app's Publish region, its boundaries and invariants are in [Publish architecture](architecture/publish/INDEX.md). Which repository owns what is in [ECOSYSTEM.md](ECOSYSTEM.md); phone write-backs (new samples, growth, results, notes, photos) are in [PHONE_WRITEBACK_CONTRACT.md](PHONE_WRITEBACK_CONTRACT.md).

## Source Of Truth

The static exporter checks the Library layout before touching the previous export. It requires a layout 2 marker and the `records/batches/` and `records/samples/` directories. It refuses older or mixed layouts. The website receives `layoutVersion: 2` in `data/library.json`. Sample Results come from the Sample records. Formal Plots come from the asset database and are linked to each Sample through their input Datasets and active Source ownership.

- Web Library UI source lives in `Resources/WebLibraryTemplate/` (and is packaged into `SpinLab.app/Contents/Resources/Publish/WebLibraryTemplate/` when building the desktop app).
- Cloudflare Pages Functions backend source, D1 migrations, and backend unit tests live in `Resources/WebLibraryBackend/` (`wrangler.toml` stays in the private `SpinLab-Web-Library` repository). See [Phone Write-Back Contract](PHONE_WRITEBACK_CONTRACT.md#7-backend-deploy-and-rollback-order) for deploy and rollback order.
- Generated output lives in `<web_repo>/public/` (inside the local `SpinLab-Web-Library` repository configured in SpinLab). It is disposable: it may be replaced on every publish, manual edits there are lost, and it is never the source of truth.

## Where the web library repo lives

- The web repository location is a user-configured setting in SpinLab (`LibrarySettings.webLibraryRepoPath`, stored in `library_settings.json`), visible and editable on the **Publish** page via `"Choose Web Repository..."`.
- Scripts never probe sibling folders (`../SpinLab-Web-Library`); when run from SpinLab, the app passes the configured repository path explicitly, and when run standalone from the command line, `--web-repo` (or `SPINLAB_WEB_LIBRARY_DIR`) and `--library-root` (or `SPINLAB_LIBRARY_ROOT`) must be provided explicitly.

## Editing Rule

- To change Web Library UI, edit `Resources/WebLibraryTemplate/`
- Do not manually edit `<web_repo>/public/app.js` or `styles.css` as the primary fix
- On Jack’s Mac, the [automatic update](../AGENTS.md#change-closeout) delivers templates and scripts to `SpinLab.app/Contents/Resources/Publish/`. Installation alone does not verify site publication. Agents never install or publish from a checkout. For a manual publication, the owner can pass explicit paths to `./scripts/publish_web_library.sh`:

  ```bash
  ./scripts/publish_web_library.sh --library-root <library_path> --web-repo <web_repo_path>
  ```

## Publishing the whole site

- Publishing is started, configured, and shown in the app's **Publish** area (sidebar, next to Inbox / Library / Workbench). Library has no publish button or status.
- `PublishFeatureStore` (`Publish/State/`) owns publishing the whole site: its one entry (`publishWebLibrary`) validates the selected Library and configured Web Repository, then runs `scripts/publish_web_library.sh` from the app's bundled `Contents/Resources/Publish/` directory through `WebLibraryPublishRun` (the Growth projection, then `WebLibraryPublishService`; one publish at a time per Mac, also used by the background phone collector while the app is closed); the manual button and the automatic publish (`WebLibraryAutoPublisher`) after a Library / Rules Book change both use it. Status is memory only, except a held update. `SpinLabAppState` only creates the store, supplies the selected Library and Web Repository closures, and forwards "Library changed" / "Rules section saved".
- Publish displays the selected Library path, the configured Web Repository path, the bundled script/template version (`AppVersion.current` + short SHA-1 fingerprint), and the last run's outcome, stage, and timestamp.
- "Pushed to GitHub" is the most the app can know. Whether Cloudflare finished deploying is never checked and is shown as not verified.
- The script runs: export to a temporary stage directory → validate → real page check in headless Chrome → shared Git transport (`scripts/web_library_export/publish_transport.py`), which locks the shared private clone for that `(remote, branch)`, preserves `public/research/`, runs the change/hold check, and commits/pushes without modifying the configured checkout or force-pushing. Both the Library (`SPINLAB_LIBRARY_ROOT` / `--library-root`) and the Web Repository (`SPINLAB_WEB_LIBRARY_DIR` / `--web-repo`) come from SpinLab settings and have no default fallback; if either is unset, missing on disk, or (for the Web Repository) not a Git repository, publishing refuses to start at the launch stage and explains why.
- The page check (`scripts/check_web_library_page.py`) opens the exported page and asserts the sample cards, the Synced time, the `+ New sample` / `Add Layer / Edit` entries, switching between `List` and `Plots` modes, that no human Compare tab or legacy `.workspace` remains, and that `topics.html` ends in a plain `empty` or `ready` state. Without Chrome it prints `NOT RUN` (exit 3), never PASS, and publishing continues. If it fails the script stops before git. The check waits only for Chrome itself, not for the updater Chrome starts and leaves running after about 20 s. A page gets 90 s, and once more in a fresh Chrome when that runs out; it normally needs about a second, so running out points to an overloaded Mac. If the second try runs out too, the check ends as `NOT VERIFIED` (exit 4) with the load average, the Publish page shows that sentence, and the script stops before git as well. Do not raise the limit to get past it: a page that never finishes looks the same, and the same result on an idle Mac means the page is at fault.

### Automatic publish

A normal publish asks nobody. It starts:

- **with SpinLab open**, a few seconds after a Library loads or changes, or a Rules Book section the phone page shows is saved (`WebLibraryAutoPublisher`);
- **with SpinLab closed**, from the background run (`BackgroundPhoneIntake`, once a minute). `WebLibraryChangeStamp` gives one value for the files the export reads: the Library without `storage/`, `Logs/`, research topics, the Research Plan (its files and its lines in the phone journal) and the publish's own projection, and the Rules Book. When it differs from the value of the last publish and has stayed the same for one more run, the site is published, so a burst of changes becomes one publish. Phone submissions are published at once.

`WebLibraryPublishRun` keeps the value of the last publish and the held update in `web_publish_state.json` in SpinLab's own data folder, shared by the app and the background run.

### Held updates

These stop a publish before or at the push. The page stays as it was, and the update waits.

| Held because | Goes on when |
|---|---|
| Published Samples, Batches, results or Growth records would disappear (`check_web_library_changes.py` compares the export with the committed snapshot; a Sample is the same while its UID stays) | The content is back, or a person presses **Publish anyway** on the Publish page. That lets through exactly the listed removals (`--allow-removals <fingerprint>`); any other set is held again |
| Export, validation or page check failed, or the page check ran out of time | A later try works; there is no way to publish anyway |
| The Web Repository cannot be read (missing `.git`, detached HEAD, missing remote) or the commit check refuses disallowed paths | A person resolves the repository setting; nothing is forced |
| The push fails | A later try works. A lost connection does this too, so it is notified only when it has lasted a day (an expired sign-in, for example) |

The Publish page shows what is held and why, whichever process held it. The background run sends one macOS notification per problem (`WebPublishHoldNotifier`), never between 22:30 and 07:00 Singapore time; it needs the permission macOS asks for when SpinLab opens. A failed publish is tried again after 10 minutes; a snapshot that was committed but not pushed goes out then.

## The sample list

The Library page (`index.html?view=library`) shows every published Sample in one scrolling list. Its purpose is to scan all Samples, find the few that stand out, and open one to check it. SpinLab draws, measures and labels; the page only arranges.

- **Two modes and a single lightweight control strip.** The control strip holds the `List | Plots` mode switch, global search, a `Filter` popover (Material, Substrate orientation, Sort, flags, Angle count, and advanced filters), the item count, and the `+ New sample` menu (`New sample` and `Add Layer / Edit`). **List** (the default) gives one aligned row per Sample with four right-aligned Growth sub-columns (`T`, `P_O2`, `E`, `Pulses`), seven fixed Measured slots (`AHE`, `R–T`, `MR`, `Rot`, `I–V`, `AFM`, `RSM`), coverage, and latest date. **Plots** shows the same plot across all Samples side by side, keeping every Sample with that measurement type visible; for AHE each card has its own compact temperature switcher (single measured temperature shown as a read-only pill) so switching temperature redraws only that card and feeds its enlarged plot. Sorting never changes a plot, and the page offers only `Latest` (undated last) and `Sample name`.
- A Sample opens in its place in the list, one at a time: its combined figures (defaulting to the card's selected temperature, with harmonic switching `1ω`/`2ω`/`3ω` and a local `Inferred half` toggle on Angular dependence, and `1ω`/`3ω`/`Hc` switching on `R_AHE vs T`), then its recorded data, record, notes and results (`app-results.js` shows provenance for each saved result: `Entered by hand`, `extraction · signal · algorithm N`, or `Method unknown (not recorded)`, plus `Sources` and `Confirmed` entries). The panels are those of the page (`app.js` and its features fill them); `overview.js` only moves them between the hidden detail dock and the open card. `?sample=<id>` opens the list at that Sample; linking directly to a trashed Sample shows a clear Trash notice instead of a blank page.
- Every group of plots names its test and what was swept. The tests come from the export (see Raw-value plots), their order and names from `overview-model.js`.
- `public/raw-plots/overview.json` holds, for every live (non-trashed) Sample with plots or researcher flags (`starred`, `paused`, `needAngles`), the number of files of each test, the labels of every lock-in loop (including `hcT` when available), the date of the newest measurement and a mark that changes with new data; `public/raw-plots/curves/<sampleUID>.json` holds the drawn points plus precomputed `mr` percentages when SpinLab calculated `mrR0`. Both are unchanged from what `raw-plots draw` stored. 1ω and 3ω show X, 2ω shows Y ([physics](architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md)). A loop without a stored curve, or whose curves file differs from the digest in its record, is reported and left out. Curves from before the digest was kept are published and counted in one warning (`raw_plot_curves_unverified`) until `raw-plots draw` rebuilds them. Each Sample also carries `series` (all non-map recorded curves: lock-in signal components `1ω X`/`2ω Y`/`3ω X`, bridge AHE, RT, MR with `mrR0`, XY rotation with `geometry` from `channel_geometry()` and `fieldT`, and IV with `ivFit`).
- `library.json` keeps trashed Samples with `deletedAt` (clearing their notes, results and flags) so publishing does not hold on removals; `app.js` filters them centrally via `liveSamples()` across List, Plots, Search, and counts, and `validate_web_library.py --library-root` checks that the non-trashed set matches V2 disk Samples and that `raw-plots/overview.json` contains no trashed Sample. Result slots preserve `method`, `sources` and `confirmations` from `sample.json` when recorded.
- `combined-figures.js` (`window.SpinLabCombinedFigures`) is the single drawing module for [combined figures](../specs/05_PLOT_RULES.md#combined-figures) (enforced by `scripts/check_plot_style.sh`; `scripts/web_plot_style_baseline.json` is empty). Call `renderFigure({ type, entries, curves, points, curve, options })` with `type` in `ahe`, `rt`, `mr`, `rotation`, `harmonicsByAngle`, `harmonicsByTemperature`, `angleDependence`, `valueVsTemperature`, `iv` and `options.size` in `"full"` (default) or `"small"` (no ticks or text, identical colours, order and stack offsets). Missing curves or panels are omitted and named in `caption` and `missing`.
- `overview-model.js` holds the objective rules. A loop goes where its harmonic, angle, temperature and current say, so new ones appear by themselves. Loops of different currents are never in one plot. A loop with an unread label is listed at the end of the page with the reason, never guessed. A repeated measurement shows the newest and its count. Only `newest` (undated last) and `name` sort orders are supported (a legacy `difference` preference falls back to `newest`), with no scoring, clarity weighting, or stray filtering. `defaultTemperature()` selects the temperature covering the most distinct Samples (tie-break ascending).
- Petals show ΔR against the angle for a harmonic measured in at least three directions (0° and 180° are one); styling follows [specs/05_PLOT_RULES.md](../specs/05_PLOT_RULES.md#combined-figures). The other half can be shown as inferred from the local `Inferred half` toggle inside the opened Sample's Angular dependence panel (off by default, removed from the top bar); it takes part in no comparison, and for 2ω it is untested on measured data.
- Sample flags (star, pause, need angles) are the researcher's own marks, never set by a script. They are stored in the Sample ([write-back](PHONE_WRITEBACK_CONTRACT.md)) under `starSet`, so every device shows the same ones. `Add angles` and `Pause` live in each row/card's `⋯` overflow menu; `paused` Samples are hidden by default until `Show paused` is enabled under Filters, and `Starred only` / `Add angles only` narrow the list to those flags.
- Centring a loop is display only; the large plot can show the recorded offset, all values and all recorded plots.
- Only plots near the screen are drawn and only their files are loaded. The view, order, temperature and what was already seen are kept in the browser.

## Raw-value plots

An open Sample shows the raw-value plots SpinLab drew ([display rules](../specs/05_PLOT_RULES.md#raw-value-plots)) below its charts, under "Recorded data": first the test, then the temperature, then the angle. No plot carries a review mark or review filter.

The plots are as small as the loops above them and open large on a click. The signal is shown (1ω X, 2ω Y, 3ω X, the height of an AFM image); what only accompanies it in the same file is folded per temperature behind a button that names the signals and their number. The export marks it (`beside`). Where the labels do not decide, as for a lock-in channel of unknown harmonic or the bridges of the PPMS, nothing is folded.

The export gives every plot and loop a `test` (`Sources/SpinLabApp/Publish/Logic/WebLibraryMeasuredKind.swift`, the only place with this rule). What was swept decides: temperature is `RT`, angle `rotation`, current `IV`, position `AFM`, reciprocal space `RSM`. A field sweep is `AHE` (Rxy, with 1ω, 2ω and 3ω as orders of the same test) or `MR` (Rxx) solely by the method label and the Rxx or Rxy in the file name (or channel geometry); curve shape is never used, and without a usable or unambiguous label `test` stays empty.

- `Sources/SpinLabApp/Publish/Logic/WebLibraryRawPlotsExporter.swift` reads the records under `_spinlab/raw_plots/` and only sorts them. A recorded temperature within 1 % of a whole number is filed under it.
- Pictures are named by their content (`public/raw-plots/images/<ab>/<sha256>.png`), so a publish adds only new pictures and leaves the others untouched. Pictures no list names any more are removed. A published picture whose bytes no longer match its name is written again from the Library, and a picture in the Library that differs from its record stops the export. The image of a saved Plot that differs from its registered digest is reported (`damaged_active_chart_image`) and left out.
- Each Sample has its own list (`public/raw-plots/samples/<sampleUID>.json`), loaded when the Sample is opened, and `rawPlotCount` in `library.json`. The pictures load as they come into view.
- They are not chart assets: the chart limits do not count them. The export stops above 15000 pictures, because a Cloudflare Pages site holds 20000 files.
- They follow the Library and can be drawn again at any time, so a removed plot does not hold a publish.

## Research topic pages

Research Plan opens the single Library-wide Markdown editor on the Research list and topic pages for a V2 export with a Library ID. Import and optional AI suggestions are previews. Confirm and save queues an edit for SpinLab. Pending edits are labelled separately from the last acknowledged version. While an edit waits for SpinLab, the open window checks every few seconds and shows the saved version or the rejected edit to compare. Check status asks at once. Only the report's optional revision number is part of the published update.

The site needs the matching plan endpoint behind its existing email access policy. People with site access can see and change the plan. An explicit drafting request sends the editor text and the instruction to the configured model. No binding is needed to write Markdown.

`topics.html` (scripts `topics-core.js`, `topics-claims.js`, `topics-screening.js`, `topics-tools.js`, `topics-news.js`, `topics-figures.js`, `topics-harmonics.js`, `topics.js`, `site-nav.js`, styles `topics.css` and `topics-harmonics.css`) holds three views of the same saved updates: **News** (every update of every topic, newest first), **Research** (one page per physical question) and, through the Library page, **Library** (by Sample). It reads the Contract v1 JSON that sits beside the Library export under `public/research/` (the contract is defined in issue #666); it has no data of its own and publishing is not touched.

- **Links.** `topics.html` is News, the default home; `topics.html?view=research` is the topic list; `topics.html?topic=<id>` (topic home), `topics.html?topic=<id>&update=<id>` (one update) and `topics.html?sample=<id>` (the topics and the updates that mention a Sample, listed separately) are unchanged. The bare site address opens News (`index.html` redirects it); the all-Sample Library link is `index.html?view=library` (the query must survive the redirect to `/`), and `index.html?sample=<id>` and every other address with a query keep opening the Library, so old Sample, topic, update and figure links work. A bookmark of the old Research list (`topics.html`) now shows News, which links to the topic list. `site-nav.js` adds one navigation with three browsing sections (News, Research, Library): a bottom bar on a phone, a top row on a wide screen. Sample creation and editing live under Library's `+ New sample` menu (`new-sample.html` and `growth.html`, both loading `site-nav.js`). The Library lists each Sample's topics and updates separately (`research-link.js`) and says so when a Sample is not published on the site; the export is never widened for it.
- **Design rules.** Use the English interface, system type, tabular numbers and a single accent for navigation and actions. Lead with the observation and the plot that tests it. Keep a qualification that changes the interpretation in the summary. Put acquisition conditions, methods and counts behind disclosures. Omit empty boilerplate. Pair text and plot on wide screens and keep this reading order in a single column on phones. Preserve published wording, revision warnings, dataset links and explicit figure selections.
- **Routing invariant.** The rendered page and exactly one current link must agree on both ordinary static hosting and extensionless Pages redirects. Updates belong to News, topic pages and per-Sample research links to Research. The Library tab clears the Sample selection and opens the entire published catalogue. Test by following the links in both browser sizes.
- **News feed (`data/news.json`, `spinlab.news/v1`).** `Sources/SpinLabApp/Publish/Logic/WebLibraryNewsExporter.swift` exports `public/data/news.json` with two item categories: automatic `new-data` single-sentence messages grouped by `(sampleUID, YYYY-MM-DD)` (stable ID `newdata/<sampleUID>/<YYYY-MM-DD>`, excluding trashed/unknown Samples, unconverted empty-plot records, unknown test types, and undated records; paused Samples remain hidden in Library and carry `(marked Paused, remains hidden in Library)` in the message), and optional `analysis-note` items read from `_spinlab/news_notes.json` (`spinlab.news-notes/v1`, malformed file/entries warn without aborting export, trashed-only notes excluded). Each item carries at most one verified relative thumbnail (`./raw-plots/...` or `./research/...`). `validate_web_library.py` checks schema, unique IDs, allowed categories, zero trashed Sample leaks, safe relative thumbnail paths, and file existence for `./raw-plots/` thumbnails.
- **Reading order.** News (`topics.html`) is a pure-white short-message feed merging `data/news.json` with legacy Research updates folded as single-line links to their original Research report (Research pages keep their `AI draft · not adopted` notice). News shows `All` / `New data` / `Analysis notes` category tabs (legacy Research reports appear under `All` only), `All` / `Unread` filters, and `Mark all read`, keeping read state in this browser (`spinlab.news.read.v1`) per stable item ID. News omits `Read report` buttons and the `AI draft` badge. Each message shows its category, time, single sentence (or folded report title), Sample links, and at most one compact lazily loaded thumbnail. The topic home uses a minimalist 3-tab English layout (`Summary`, `Analyses`, `Figures`) with a quiet header metadata line (`AI draft · not adopted · Updated <date> · <N> updates`): **Summary** (default first screen) shows the current judgement with concise structured bullets, at most one restrained inline featured figure, an **Open** block (merging uncertain claims, limits, conflicts, and counter-evidence), and a **Next** checklist; **Analyses** collects deterministic tool outputs (**Screening**, **Symmetry**, future **Compare**) badged `SpinLab Computed` alongside **History & corrections** (collapsed by default) badged `AI Analysis`; **Figures** mounts the full figure browser and coverage table on demand (and opens automatically when a URL carries figure or comparison parameters such as `k`, `s`, `t`, `h`, `d`, `v`, `u`, `z`, `cmp`, `cv`, or `#figures`). A judgement a later update corrected keeps its text and figures and links to the correction. An update opens with the observation, qualification and its own figure viewer. Findings follow with revision and counterexample notices. Measurement conditions, evidence, figure details, coverage and authorship expand in place. For legacy titles listing multiple harmonics, a complete opening sentence may lead verbatim with the remaining summary alongside it. The original title stays on the report. If several figures are featured, prefer those cited by the first current finding in this update. Use a unique temperature match in the summary to break a tie, then publication order. Explicit figure links take precedence. An update is never rewritten by a later one; the page only mentions that a newer one exists.
- **Calculated or written.** A result of an analysis (`toolResults` of an update) stands in the section of its analysis (**Symmetry**, …) of the topic's **Analyses** tab and of the update's own page, badged `SpinLab Computed`: its id, the tool's own words (Chinese), the values it used and their Datasets. What an agent wrote stands under `AI Analysis` with its name and the date. The template is `topics-tools.js` alone. An update that only adds results (`topics submit --tool-result`) shows in the same section; Summary, History and the newer-report notice leave it out, and its own page holds the results and no judgement.
- **Screening results.** An update with `screening` appears in the **Screening** section of the topic's **Analyses** tab (badged `SpinLab Computed`): one row per task and question with its newest result, older ones collapsed below it. Summary, History, All figures and the newer-report notice leave these updates out. Its own page shows the numbers of each match by angle, SpinLab's figures, what cannot be judged and every round with its reason. Row and page say so when the conditions were not the rule of the Research Plan. It says "AI checked · not yet by you" until the reader marks it as checked (either inline on the Analyses tab or on the result page); the mark is kept in this browser only (`spinlab.screening.checked.v1`) and changes nothing in SpinLab. The template is `topics-screening.js` alone; its head lists the data it can use.
- **Draft status.** Every other Research page shows "AI draft · not adopted" (News omits it). Evidence and figures whose Dataset was revised or is missing in the topic's `status.json` are marked where they appear.
- **Source of a number.** Every evidence number says "Computed by SpinLab" with its algorithm and signal, or "Entered by the agent, not verified" (also for updates from before SpinLab filled them), in the evidence list and in the readout under a figure. The readout pairs numbers with a figure by figure, Dataset and harmonic; numbers an agent entered must also state the figure's conditions.
- **All figures.** A coverage table lists every combination with its figures or its reason; the viewer switches Plot, Sample, temperature, harmonic, device and view, zooms, and compares two temperatures, Samples or updates (side by side on a wide screen, stacked on a phone). The selection is in the address (`k s t h d v`, `u`, `z`, `cmp`, `cv`, with `-` for "not applicable"), so it survives switching, zooming, Back and a reload. The topic home shows the union over every readable update: one coverage entry per update and combination (newest first, nothing merged or averaged; a different current or frequency is its own entry), each naming and linking its update, a header with the Samples and combinations covered in total and how many the latest update with coverage added, and a note naming any update that could not be read. A later failure never hides an earlier figure: the viewer shows the newest figure of a combination, lists the other updates' failures under it, and the Update control (`u`) reaches the earlier ones. The coverage table filters by Sample, and an image is requested only when its figure is shown (the page states how many). An update page shows only its own figures.
- **Comparison is aligned first.** Two Samples are offered against each other only on the same recorded substrate (others are counted as not offered); every comparison states whether harmonic, device, current, frequency, method and view are the same, or lists what differs, and a figure that is missing or not comparable is stated in its panel, never replaced by another Sample or condition.
- **Never trusted.** Every string from JSON is escaped; an image or data path that leaves the update's folder is refused; a missing or damaged file becomes a visible message and the rest of the page still draws. A host that answers a missing file with the home page is read as "not published".
- **Export.** The full export never deletes or rewrites `public/research/`: `clean_generated_output` removes only `data`, `assets` and the template files, and a test keeps it so. Publishing topics is a separate, scoped step ([Research topic publishing](architecture/publish/RESEARCH_TOPIC_SYNC.md)); the whole publish also keeps `public/research` out of its own commit.
- **Checks.** `scripts/tests/test_research_topics_page.py` runs `scripts/tests/research_topics_browser.mjs` in real headless Chrome at 390×844 and 1440×900 against the synthetic fixture `scripts/tests/research_topics_fixture.py` (a generated two-week study: counterexample, condition mismatch, two topics sharing a Sample, missing and failed combinations, a zero-figure update, hostile and damaged files). Set `SPINLAB_RESEARCH_CAPTURES=<dir>` to keep the screenshots.

### Harmonic batch reports

A dated News report can carry an optional `spinlab.harmonic-report/v1` supplement in its sealed processed loop files. Workbench provides 1ω X, 2ω Y and 3ω X voltages. The reader renders every available angle via `combined-figures.js` (`R_xy = V / I` in Ω/mΩ/μΩ per [specs/05_PLOT_RULES.md](../specs/05_PLOT_RULES.md#combined-figures)) for the same Sample, temperature, RMS current and frequency, with a shared legend. Workbench decides which figures belong to one condition and records it with each figure (`conditions.group`, from `ThreeOmegaMeasuredCondition` with the tolerances of `ThreeOmegaSampleComparison.Settings`). The reader puts the figures of one Sample with the same group in one row and groups nothing itself, so neither small instrument differences nor the temperatures of other Samples split a row. `columnTemperatureK` only says in which column of the overview a row stands. An update saved without the group takes the temperature under which its coverage lists the figure and groups current and frequency within the Sample. A new temperature adds a row. The enlarged view and the all-Sample appendix use the same traces. Missing Y stays missing. A curve file that does not arrive is tried again and then shown as "Could not load", never as a measurement that is missing. Standard plots remain available and earlier reports retain their original viewer. Research links to each dated report from the topic history.

The overview compares each other angle with 0° separately. A missing reference, repeated sweep or incompatible field coverage leaves the comparison unavailable, and the report says which of these applies while still drawing the loops. Workbench aligns the two scan directions separately within their common field range, requiring matching endpoints within 1 mT. The limits of the 1ω screen (correlation, and centered RMS difference relative to the mean peak-to-peak range) are Workbench's (`ThreeOmegaHarmonicReport.Screening`). Each 1ω report records the ones it was made with and the page shows those; for a report without them it says that they were not recorded. For passing controls, show 2ω Y correlation or the 3ω X zero-field window difference (other angle minus 0°, each value being Workbench's window average on the loop with its linear background removed). A control that fails keeps its loops and shows its correlation and difference as the reason it is not ranked. This is an exploratory screen. It does not establish angular dependence or change the underlying fits.

## Script Extension Rule

- Template scripts must not replace a function that another file (or an earlier part of the file) declared. `app.js` exposes `registerFeature()` and calls registered features through hooks (`renderSampleList`, `renderChartsNav`, `stepSelectedSample`, `renderMetadataPanel`, `renderMetadata`, `attachEvents`, `reRender`); `overview.js` registers its versions. Add a new hook in `app.js` when a feature needs to extend another function.
- `validate_web_library.py` fails when it finds such a reassignment.
- Script and stylesheet addresses carry `?v=<content hash>` (from `__ASSET_VERSION__`) and `_headers` sets `Cache-Control: no-cache`; the validator checks both. Keep them when changing the publish flow.
- Open phone pages follow publishes: about once a minute while in front, and when they come back to the front, `mobile-store.js` compares its own `?v=` hash with the one in the live page and reloads the page when it changed, never while the person is typing, has typed in the last 2 minutes or a photo is still uploading. The index page reloads its data when the Synced time changes; the New sample and Growth pages re-read their submission states at each check.
- A web change is only accepted with a real headless-Chrome run of the page check, not just the static validator.

## Exporting by hand

The app's Publish area is the normal way. From the command line, export data with Swift and copy templates with Python, passing both paths explicitly:

```bash
SpinLabApp --export-web-library --library-root <library_root> --output-dir <web_repo>/public
python3 scripts/export_static_library.py --output-dir <web_repo>/public
python3 scripts/validate_web_library.py --output-dir <web_repo>/public
```

- `scripts/publish_web_library.sh` runs the Swift data export (unless called from the app with `--skip-data-export`), template copy, and validation itself before it commits or pushes the web repo. Do not commit or push a web export until the validator passes.
- The exporter may replace files inside `--output-dir`, but must not delete or modify anything outside it.
- Cloudflare Pages deploys from the web repo's `public/`. Cloudflare Access uses One-time PIN login; keep the browser session for 30 days to stay signed in.
- `./scripts/check_required_actions.sh` says whether a change needs a desktop rebuild, a web publish, or nothing.

## Design principles

These principles govern the SpinLab Web Library UI (`Resources/WebLibraryTemplate/`). Check every change to this UI against them before merging.

### 1. Product identity

SpinLab Web Library is a scientific sample library, not a dashboard or figure gallery.

### 2. Scan and check

- **The list** is the objective Sample archive (growth parameters, measured tests, coverage, latest date, and researcher flags).
- **An open Sample** answers what was measured of it (left) and what it is (right: metadata and note).

### 3. One fact, one place

Do not repeat the same information across panels. Controls that change what is shown stay apart from those that change its order.

### 4. Reduce visual noise, not information

Preserve useful scientific information; simplify presentation instead.

### 5. Typography

- One system sans-serif font family across the entire published site (English UI chrome throughout).
- No monospace font.
- Minimum readable font size on desktop: 14px (CSS pixels, `--font-min: 14px`), including navigation, tabs, badges, metadata, and plot labels. On Research topic pages, bullets/body use 18px, key items 20px, and the page title 30px.
- Use tabular numerals when useful.

### 6. Color

- Unified light color scheme across all pages (`index.html`, `news.html`, `topics.html`, `new-sample.html`, `growth.html`); no dark/light jump between tabs.
- Primary readable information uses high-contrast text.
- Gray is reserved for genuinely secondary, contextual, timestamp, hint, or note-like information.
- Do not use gray simply to create hierarchy.

### 7. Search

- Only one search box, in the bar at the top of the list.
- It remains the existing global sample/metadata/numeric-tag search.

### 8. Header

- Keep only global library identity and useful global counts.
- Do not duplicate search, sample metadata, schema, or routine OK-state information there.
- Warnings/errors should appear only when actionable.

### 9. Metadata

- The panel at the right of an open Sample is the canonical home for sample metadata, numeric tags, and notes.
- Present metadata as clean label/value rows rather than many small cards.
- Do not repeat metadata already visible elsewhere unless required for identification.

### 10. Charts

- The panel at the left of an open Sample is the chart workspace.
- No Charts/Notes tabs.
- Notes belong in Metadata.
- Keep chart controls quiet and subordinate to the chart itself.

### 11. Consistency

Use one spacing scale, one border language, one radius system, one button language,
and one label/value component system.

## Sample Notes

- Notes are sample-scoped plain text, edited from the detail panel and rendered with escaping.
- A note edited on the web is a `noteSet` operation in the phone write-back queue (`POST /api/ops`); the desktop applies it to the Sample's `notes` in `sample.json`, and the exporter publishes `notes` and `notesHash` in `library.json`. Contract: [PHONE_WRITEBACK_CONTRACT.md](PHONE_WRITEBACK_CONTRACT.md).
- The queue lives in the same Pages app as the site (same origin) and relies on the site's Cloudflare Access protection.
