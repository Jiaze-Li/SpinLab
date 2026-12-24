# Web Library

How the static Web Library is built, published and edited. Which repository owns what is in [ECOSYSTEM.md](ECOSYSTEM.md); phone write-backs (new samples, growth, results, notes, photos) are in [PHONE_WRITEBACK_CONTRACT.md](PHONE_WRITEBACK_CONTRACT.md).

## Source Of Truth

- Web Library UI source lives in `Resources/WebLibraryTemplate/` (and is packaged into `SpinLab.app/Contents/Resources/Publish/WebLibraryTemplate/` when building the desktop app).
- Generated output lives in `<web_repo>/public/` (inside the local `SpinLab-Web-Library` repository configured in SpinLab). It is disposable: it may be replaced on every publish, manual edits there are lost, and it is never the source of truth.

## Where the web library repo lives

- The web repository location is a user-configured setting in SpinLab (`LibrarySettings.webLibraryRepoPath`, stored in `library_settings.json`), visible and editable on the **Publish** page via `"Choose Web Repository..."`.
- Scripts never probe sibling folders (`../SpinLab-Web-Library`); when run from SpinLab, the app passes the configured repository path explicitly, and when run standalone from the command line, `--web-repo` (or `SPINLAB_WEB_LIBRARY_DIR`) and `--library-root` (or `SPINLAB_LIBRARY_ROOT`) must be provided explicitly.

## Editing Rule

- To change Web Library UI, edit `Resources/WebLibraryTemplate/`
- Do not manually edit `<web_repo>/public/app.js` or `styles.css` as the primary fix
- Rebuild the desktop app from `main` (`./scripts/build_desktop_app.sh debug`; other checkouts build isolated and do not install) so `SpinLab.app/Contents/Resources/Publish/` carries the updated templates and scripts, or pass explicit paths to `./scripts/publish_web_library.sh`:

  ```bash
  ./scripts/publish_web_library.sh --library-root <library_path> --web-repo <web_repo_path>
  ```

## Publishing

- Publishing is started, configured, and shown in the app's **Publish** area (sidebar, next to Inbox / Library / Workbench). Library has no publish button or status.
- `PublishFeatureStore` (`Publish/`) owns publishing: its one entry (`publishWebLibrary`) validates the selected Library and configured Web Repository, then runs `scripts/publish_web_library.sh` from the app's bundled `Contents/Resources/Publish/` directory through `WebLibraryPublishRun` (the Growth projection, then `WebLibraryPublishService`; one publish at a time per Mac, also used by the background phone collector while the app is closed); the manual button and the automatic publish (`WebLibraryAutoPublisher`) after a Library / Rules Book change both use it. Status is memory only. `SpinLabAppState` only creates the store, supplies the selected Library and Web Repository closures, and forwards "Library changed" / "Rules section saved".
- Publish displays the selected Library path, the configured Web Repository path, the bundled script/template version (`AppVersion.current` + short SHA-1 fingerprint), and the last run's outcome, stage, and timestamp.
- "Pushed to GitHub" is the most the app can know. Whether Cloudflare finished deploying is never checked and is shown as not verified.
- The script runs: export → validate → real page check in headless Chrome → change check → git commit/push. Both the Library (`SPINLAB_LIBRARY_ROOT` / `--library-root`) and the Web Repository (`SPINLAB_WEB_LIBRARY_DIR` / `--web-repo`) come from SpinLab settings and have no default fallback; if either is unset, missing on disk, or (for the Web Repository) not a Git repository, publishing refuses to start at the launch stage and explains why.
- The page check (`scripts/check_web_library_page.py`) opens the exported page and asserts the grouped sample list, the Synced time, the New sample entry and Compare mode, and that `topics.html` ends in a plain `empty` or `ready` state. Without Chrome it prints `NOT RUN` (exit 3), never PASS, and publishing continues. If it fails the script stops before git.

## Research topic pages

`topics.html` (scripts `topics-core.js`, `topics-claims.js`, `topics-news.js`, `topics-figures.js`, `topics-harmonics.js`, `topics.js`, `site-nav.js`, styles `topics.css` and `topics-harmonics.css`) holds three views of the same saved updates: **News** (every update of every topic, newest first), **Research** (one page per physical question) and, through the Library page, **Library** (by Sample). It reads the Contract v1 JSON that sits beside the Library export under `public/research/` (the contract is defined in issue #666); it has no data of its own and publishing is not touched.

- **Links.** `topics.html` is News, the default home; `topics.html?view=research` is the topic list; `topics.html?topic=<id>` (topic home), `topics.html?topic=<id>&update=<id>` (one update) and `topics.html?sample=<id>` (the topics and the updates that mention a Sample, listed separately) are unchanged. The bare site address opens News (`index.html` redirects it); the all-Sample Library link is `index.html?view=library` (the query must survive the redirect to `/`), and `index.html?sample=<id>` and every other address with a query keep opening the Library, so old Sample, topic, update and figure links work. A bookmark of the old Research list (`topics.html`) now shows News, which links to the topic list. `site-nav.js` adds one navigation (News, Research, Library, New sample): a bottom bar on a phone, a top row on a wide screen. The Library lists each Sample's topics and updates separately (`research-link.js`) and says so when a Sample is not published on the site; the export is never widened for it.
- **Design rules.** Use the English interface, system type, tabular numbers and a single accent for navigation and actions. Lead with the observation and the plot that tests it. Keep a qualification that changes the interpretation in the summary. Put acquisition conditions, methods and counts behind disclosures. Omit empty boilerplate. Pair text and plot on wide screens and keep this reading order in a single column on phones. Preserve published wording, revision warnings, dataset links and explicit figure selections.
- **Routing invariant.** The rendered page and exactly one current link must agree on both ordinary static hosting and extensionless Pages redirects. Updates belong to News, topic pages and per-Sample research links to Research. The Library tab clears the Sample selection and opens the entire published catalogue. Test by following the links in both browser sizes.
- **Reading order.** News entries show title, summary, one lazily loaded featured figure when present, the batch's Samples and the topic link; "All" and "Unread" views, read state kept per topic and update id in this browser (`spinlab.news.read.v1`), so publishing the same update again is not new. The topic home opens with the current judgement, then what changed last, key evidence, limits, counter-evidence, next steps, history and all figures. A judgement a later update corrected keeps its text and figures and links to the correction. An update opens with the observation, qualification and its own figure viewer. Findings follow with revision and counterexample notices. Measurement conditions, evidence, figure details, coverage and authorship expand in place. For legacy titles listing multiple harmonics, a complete opening sentence may lead verbatim with the remaining summary alongside it. The original title stays on the report. If several figures are featured, prefer those cited by the first current finding in this update. Use a unique temperature match in the summary to break a tie, then publication order. Explicit figure links take precedence. An update is never rewritten by a later one; the page only mentions that a newer one exists.
- **Draft status.** Every page shows "AI draft · not adopted". Evidence and figures whose Dataset was revised or is missing in the topic's `status.json` are marked where they appear.
- **Source of a number.** Every evidence number says "Computed by SpinLab" with its algorithm and signal, or "Entered by the agent, not verified" (also for updates from before SpinLab filled them), in the evidence list and in the readout under a figure. The readout pairs numbers with a figure by figure, Dataset and harmonic; numbers an agent entered must also state the figure's conditions.
- **All figures.** A coverage table lists every combination with its figures or its reason; the viewer switches Plot, Sample, temperature, harmonic, device and view, zooms, and compares two temperatures, Samples or updates (side by side on a wide screen, stacked on a phone). The selection is in the address (`k s t h d v`, `u`, `z`, `cmp`, `cv`, with `-` for "not applicable"), so it survives switching, zooming, Back and a reload. The topic home shows the union over every readable update: one coverage entry per update and combination (newest first, nothing merged or averaged; a different current or frequency is its own entry), each naming and linking its update, a header with the Samples and combinations covered in total and how many the latest update with coverage added, and a note naming any update that could not be read. A later failure never hides an earlier figure: the viewer shows the newest figure of a combination, lists the other updates' failures under it, and the Update control (`u`) reaches the earlier ones. The coverage table filters by Sample, and an image is requested only when its figure is shown (the page states how many). An update page shows only its own figures.
- **Comparison is aligned first.** Two Samples are offered against each other only on the same recorded substrate (others are counted as not offered); every comparison states whether harmonic, device, current, frequency, method and view are the same, or lists what differs, and a figure that is missing or not comparable is stated in its panel, never replaced by another Sample or condition.
- **Never trusted.** Every string from JSON is escaped; an image or data path that leaves the update's folder is refused; a missing or damaged file becomes a visible message and the rest of the page still draws. A host that answers a missing file with the home page is read as "not published".
- **Export.** The full export never deletes or rewrites `public/research/`: `clean_generated_output` removes only `data`, `assets` and the template files, and a test keeps it so. Publishing topics is a separate, scoped step (next section); the whole publish also keeps `public/research` out of its own commit.
- **Checks.** `scripts/tests/test_research_topics_page.py` runs `scripts/tests/research_topics_browser.mjs` in real headless Chrome at 390×844 and 1440×900 against the synthetic fixture `scripts/tests/research_topics_fixture.py` (a generated two-week study: counterexample, condition mismatch, two topics sharing a Sample, missing and failed combinations, a zero-figure update, hostile and damaged files). Set `SPINLAB_RESEARCH_CAPTURES=<dir>` to keep the screenshots.

### Harmonic batch reports

A dated News report can carry an optional `spinlab.harmonic-report/v1` supplement in its sealed processed loop files. Workbench provides 1ω X, 2ω Y and 3ω X voltages. The reader overlays every available angle for the same Sample, temperature, RMS current and frequency, with a shared legend. Workbench decides which figures belong to one condition and records it with each figure (`conditions.group`, from `ThreeOmegaMeasuredCondition` with the tolerances of `ThreeOmegaSampleComparison.Settings`). The reader puts the figures of one Sample with the same group in one row and groups nothing itself, so neither small instrument differences nor the temperatures of other Samples split a row. `columnTemperatureK` only says in which column of the overview a row stands. An update saved without the group takes the temperature under which its coverage lists the figure and groups current and frequency within the Sample. A new temperature adds a row. The enlarged view and the all-Sample appendix use the same traces. Missing Y stays missing. A curve file that does not arrive is tried again and then shown as "Could not load", never as a measurement that is missing. Standard plots remain available and earlier reports retain their original viewer. Research links to each dated report from the topic history.

The overview compares each other angle with 0° separately. A missing reference, repeated sweep or incompatible field coverage leaves the comparison unavailable, and the report says which of these applies while still drawing the loops. Workbench aligns the two scan directions separately within their common field range, requiring matching endpoints within 1 mT. The limits of the 1ω screen (correlation, and centered RMS difference relative to the mean peak-to-peak range) are Workbench's (`ThreeOmegaHarmonicReport.Screening`). Each 1ω report records the ones it was made with and the page shows those; for a report without them it says that they were not recorded. For passing controls, show 2ω Y correlation or the 3ω X zero-field window difference (other angle minus 0°, each value being Workbench's window average on the loop with its linear background removed). A control that fails keeps its loops and shows its correlation and difference as the reason it is not ranked. This is an exploratory screen. It does not establish angular dependence or change the underlying fits.

## Publishing research topics

`SpinLab --inbox-agent topics publish --topic <id>` publishes one topic of the selected V2 Library to `public/research/` of the configured Web Repository on its own (`ResearchTopicPublisher`, helper `scripts/publish_research_topics.py`, bundled with the other publish scripts). Reading the Library needs no write lease, so it works with SpinLab open or closed.

When an AI draft may sync without asking each time, and what each command writes, is decided once in [Scientific Operations](SCIENCE_OPERATIONS.md#boundaries); this section only describes how the publish works.

- **Authorization comes first and is separate.** `topics publish-scope show | set | clear | confirm-isolated` keeps one record in SpinLab's own data folder (the isolated config folder in an isolated launch): git remote, branch, site address, audience text, the covered topics (named, or `all` for this Library), the Library's identity, and `confirmedByPerson`. `set` only leaves a waiting request (`pending-scope-request.json`); nothing is sent until a person confirms it inside SpinLab's Publish page. An authorization recorded before `confirmedByPerson` existed counts as unconfirmed. `confirm-isolated` confirms a waiting request in isolated launches only and is refused on normal launches. With no confirmed record, or when the Library, topic, remote or branch differs, or no Web Repository is set, the state is `localOnly` with the reason and nothing is read from the network or sent. Nothing widens the record by itself. An http(s) remote may carry no sign-in part (user name, password or token), and a damaged private clone is deleted and cloned once more; the site is https (http only for a local test site).
- **Nothing else goes along.** The helper never touches the web checkout's files, index or commits. It works in its own private clone of the authorized remote (under the publish data folder), resets it to the remote branch, copies in the topic (`topic.json`, `updates/`, `status.json`) and this topic's entry in `research/index.json` (others stay, none is added), and commits under `public/research/` only — except when the target site is missing or has an older version of the research web pages (`topics.html` and the subset `RESEARCH_PAGE_FILES` in `scripts/web_library_export/templates.py`), in which case it also upgrades only those missing or outdated page files from the template without touching `index.html`, `data/`, `assets/`, older topic files, or phone write-back. Existing `sw.js` and `_headers` files are left untouched during a topic publish (`RESEARCH_PAGE_PRESERVE_IF_EXISTS`), so untouched older pages keep their offline Service Worker cache working. A site whose `topics.html` declares a higher `spinlab-research-page-version` is never downgraded (`pageUpgrade.state: "skippedNewer"`). It checks the real commit (one commit on the remote tip, only allowed paths, the index holds this topic plus what was there) and pushes without force. Uncommitted files, staged files and unpushed commits in the checkout are therefore neither carried nor changed nor lost.
- **Together with the whole publish.** The two meet only at the remote. `publish_web_library.sh` leaves `public/research` out of `git add` and the change check (and refuses when files there are staged), and when its push is rejected because a topic was published meanwhile it takes the remote's commits in (`git pull --no-rebase`, at most three tries, never a force) and pushes again. Two topic publishes take a lock on the private clone and follow each other; a rejected push (the remote moved) is retried on the new tip.
- **Protected verification.** On the exact HTTPS site bound to phone pickup, a confirmed authorization lets SpinLab read the existing desktop service token from Keychain. The verification helpers receive it over anonymous pipes. Direct TLS requests check the data and HTML. For rendering, the Node helper fetches same-origin resources and supplies the responses to Chrome without credentials or cookies. Only the site's canonical redirect from `/topics.html` to `/topics` with the same query can carry authentication. The HTML probe preserves its user agent and cache policy on that redirect. A rejected redirect reports only the stage, destination category and HTTP status. Other sites continue to use anonymous checks. A sign-in response or access denial stops automatic retries. After correcting access, use `topics publish --topic <id> --verify-only <update-id>` to check an already pushed update and persist its status without committing or pushing. Anonymous access protection is checked separately.
- **States and exit codes.** `localOnly` (nothing left), `savedLocally` (the Library has the topic; offline, rejected or interrupted: the result says what is missing and the same command finishes it), `pushed` (the remote has the commit, the online `update.json` is not confirmed: sign-in page, old copy, site unreachable), `pageVerified` (the site serves this update's `update.json` with the same SHA-256; waiting is bounded) and `refused` (a check failed). For backward compatibility, `topics publish` exits 0 for `pageVerified`, 1 for `pushed`, 3 otherwise; `topics submit` exits 0 for `pageVerified` or `localOnly`, 1 for retryable `pushed`/`savedLocally`, 4 for non-retryable `missing`/`refused`, 3 for `notSaved`. The result also carries `topicLink`, `updateLink`, `changedFiles`, `pageUpgrade`, `checkedWhere` (`localRendering`, `isolatedSite` — `"checked"` only when a browser actually ran against the local site, otherwise `"notRun"` — and `realPhone: "notVerified"`), optional `syncState` (`savedHere`, `syncPending`, `pushed`, `onlineDataMatches`, `pageReadable`), and `pageReadable` (`"readable"`, `"notReadable"`, `"notVerified"`). After `update.json` matches, `scripts/verify_research_page.mjs` opens both `updateLink` and `topicLink` in headless Chrome to check `#topics-root[data-state="ready"]`, no failed scripts/styles, rendered update text, and every expected key figure rendered as a loaded `<img>` in the page, also inside a closed section (zero-figure updates are judged by text); HTTP 401/403 or login redirects yield `"notVerified"` without bypassing access control. Repeating `topics publish` re-verifies without creating a new commit or update. `syncState` is `pageReadable` only when `pageVerified` and `pageReadable == "readable"`; otherwise `onlineDataMatches`.
- **Post-save sync and recovery.** `ResearchTopicSyncCoordinator` is the one post-save decision point for both `topics save` / `topics submit` and `ResearchTopicSaveQueue` in the open app; it records per-topic state (including `eligibleUpdateIDs` and `heldLocalUpdateIDs`) in `research-publish/sync-state.json` (`ResearchTopicSyncStore`). Updates marked `localOnly: true` or saved without a matching authorization are also marked `localOnly: true` on `ResearchUpdate` so the hold survives interruptions, and are never carried out by a later publish of the same topic; only a person can release a held-back update from SpinLab's Publish page. Publishing fails closed when `sync-state.json` is missing, unreadable, or lacks an eligible decision for an update, and `ResearchTopicPublisher` sends only the exact checked update list (stopping if a new update is saved in between). `topic.json`, the update folders and the index entry are all written from that one checked snapshot, and the helper refuses, before writing anything, a stage whose three lists of updates differ, so not even the title of an unreleased update can go out. The state in a record holds for the `target` (remote, branch, site) it was reached on: under another authorization, or in an older record without a target, the Publish page shows the topic as not verified and names the earlier check as history only. Before a person releases an update, the page shows everything of it that becomes public (every field of `update.json` a reader can use, and each picture with its data file); a topic that cannot be read says so, keeps its held updates listed and cannot be released. Unfinished `syncPending` / `pushed` topics are recovered on app open (`PublishFeatureStore`, independent of the whole-Library auto-publish switch), by `BackgroundPhoneIntake`, or by `topics publish` (each re-checking authorization first); a failure on one topic records the error on that topic and recovery continues with the rest. When two of these check the same page at once, a check that could not finish does not replace the completed one the other stored meanwhile. Helper stderr is captured, redacted of credentials and private paths, and stored in `lastError` and `reason`.
- **Repeat and recovery.** The helper rebuilds the clone from the remote every time, so a killed run leaves nothing to clean up, publishing the same content again makes no commit and no second index entry, and a changed check time alone in `status.json` is not news. An update that is already published may not change (the run is refused, and an older job cannot overwrite a newer judgement); the next publish marks a Dataset revised since in `status.json` while the update stays byte-identical.
- **Checks.** `scripts/tests/test_publish_research_topics.py` runs the helper and the whole publish against a local bare repository as the remote and a local web server as the site, plants uncommitted, staged and unpushed work in the checkout, covers offline, a rejected push, an interrupted run, a sign-in page and the two publishes at the same moment, and opens the returned links in real headless Chrome. `ResearchTopicPublishTests` and `ResearchTopicSyncTests` cover the authorization record, post-save sync, `localOnly` isolation, stderr redaction and all recovery scenarios.

## End-to-end acceptance of a research request

`python3 scripts/research_e2e.py` runs the whole path on one build, in isolation: a synthetic V2 Library (`ResearchEndToEndFixtureTests`, opt-in by `SPINLAB_RESEARCH_E2E_DIR`), the product binary as a command and, for the app-open case, as a second hidden process, a local bare repository as the remote, a local web server as the site and real headless Chrome (`scripts/research_e2e_pages.mjs`) at 390×844 and 1440×900. It starts from two requests (Samples 1–10, then 11–20 of one topic with a counterexample and a condition mismatch), adds a second topic that shares a Sample, revises one Dataset, fails one publish (offline) and interrupts another, submits a three-angle batch of one more Sample (0°, 30° and 60°, with a failed 1ω control, a repeated sweep and a temperature without 0°) and checks its rows, reasons and replay, and checks that retries finish without a second update, that week 1's files on the site are byte-identical at the end, that `analyze recompute` reports no changed number and names the revised Dataset, that Library records outside `records/research` are untouched and that the Library and Compare pages still work. It writes the result JSON of every command, the coverage reconciled against the synthetic data, page captures, timings, figure and curve-file sizes and the list of what was not verified to `--out` (default `.build/research-e2e`, never committed).

## Script Extension Rule

- Template scripts must not replace a function that another file (or an earlier part of the file) declared. `app.js` exposes `registerFeature()` and calls registered features through hooks (`renderSampleList`, `renderChartsNav`, `stepSelectedSample`, `renderMetadataPanel`, `renderMetadata`, `attachEvents`, `reRender`); `compare.js` registers its versions. Add a new hook in `app.js` when a feature needs to extend another function.
- `validate_web_library.py` fails when it finds such a reassignment.
- Script and stylesheet addresses carry `?v=<content hash>` (from `__ASSET_VERSION__`) and `_headers` sets `Cache-Control: no-cache`; the validator checks both. Keep them when changing the publish flow.
- Open phone pages follow publishes: about once a minute while in front, and when they come back to the front, `mobile-store.js` compares its own `?v=` hash with the one in the live page and reloads the page when it changed, never while the person is typing, has typed in the last 2 minutes or a photo is still uploading. The index page reloads its data when the Synced time changes; the New sample and Growth pages re-read their submission states at each check.
- A web change is only accepted with a real headless-Chrome run of the page check, not just the static validator.

## Exporting by hand

The app's Publish area is the normal way. From the command line, with both paths given explicitly:

```bash
python3 scripts/export_static_library.py --library-root <library_root> --output-dir <web_repo>/public
python3 scripts/validate_web_library.py --output-dir <web_repo>/public
```

- `scripts/publish_web_library.sh` runs export and validation itself before it commits or pushes the web repo. Do not commit or push a web export until the validator passes.
- The exporter may replace files inside `--output-dir`, but must not delete or modify anything outside it.
- Cloudflare Pages deploys from the web repo's `public/`. Cloudflare Access uses One-time PIN login; keep the browser session for 30 days to stay signed in.
- `./scripts/check_required_actions.sh` says whether a change needs a desktop rebuild, a web publish, or nothing.

## Design principles

These principles govern the SpinLab Web Library UI (`Resources/WebLibraryTemplate/`). Check every change to this UI against them before merging.

### 1. Product identity

SpinLab Web Library is a scientific sample library, not a dashboard or figure gallery.

### 2. Three-panel responsibility

- **Left**: Which sample?
- **Center**: What charts belong to it?
- **Right**: What is it? (metadata + note)

### 3. One fact, one place

Do not repeat the same information across panels.

### 4. Reduce visual noise, not information

Preserve useful scientific information; simplify presentation instead.

### 5. Typography

- One font family across the entire published site.
- No monospace font.
- Minimum readable font size: 12px (CSS pixels).
- Use tabular numerals when useful.

### 6. Color

- Primary readable information uses high-contrast text.
- Gray is reserved for genuinely secondary, contextual, timestamp, hint, or note-like information.
- Do not use gray simply to create hierarchy.

### 7. Search

- Only one search box, located in the Samples panel.
- It remains the existing global sample/metadata/numeric-tag search.

### 8. Header

- Keep only global library identity and useful global counts.
- Do not duplicate search, sample metadata, schema, or routine OK-state information there.
- Warnings/errors should appear only when actionable.

### 9. Metadata

- Right panel is the canonical home for sample metadata, numeric tags, and notes.
- Present metadata as clean label/value rows rather than many small cards.
- Do not repeat metadata already visible elsewhere unless required for identification.

### 10. Charts

- Center panel is permanently the chart workspace.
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
- Notes kept in the old Cloudflare D1 `sample_notes` table are moved into `sample.json` by `scripts/migrate_d1_sample_notes.py`, which never changes the D1 rows.
