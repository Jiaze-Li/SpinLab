# Research Topic Publishing and Sync

How one saved research update gets from the Library to the authorized site, what holds it back, and how the Mac and the site are brought back in line. The region's overview, invariants and tests are in [INDEX.md](INDEX.md); the pages that show the result are in [Web Library](../../WEB_LIBRARY.md#research-topic-pages).

`SpinLab --inbox-agent topics publish --topic <id>` publishes one topic of the selected V2 Library to `public/research/` of the configured Web Repository on its own (`ResearchTopicPublisher`, helper `scripts/publish_research_topics.py`, bundled with the other publish scripts). Reading the Library needs no write lease, so it works with SpinLab open or closed.

When an AI draft may sync without asking each time, and what each command writes, is decided once in [Scientific Operations](../../SCIENCE_OPERATIONS.md#boundaries); this document only describes how the publish works.

## Authorization

`topics publish-scope show | set | clear | confirm-isolated` keeps one record in SpinLab's own data folder (the isolated config folder in an isolated launch): git remote, branch, site address, audience text, the covered topics (named, or `all` for this Library), the Library's identity, and `confirmedByPerson`. `set` only leaves a waiting request (`pending-scope-request.json`); nothing is sent until a person confirms it inside SpinLab's Publish page. An authorization recorded before `confirmedByPerson` existed counts as unconfirmed. `confirm-isolated` confirms a waiting request in isolated launches only and is refused on normal launches. With no confirmed record, or when the Library, topic, remote or branch differs, or no Web Repository is set, the state is `localOnly` with the reason and nothing is read from the network or sent. Nothing widens the record by itself. An http(s) remote may carry no sign-in part (user name, password or token), and a damaged private clone is deleted and cloned once more; the site is https (http only for a local test site).

## State of a Topic

`ResearchTopicSyncCoordinator` is the one decision point after a save, for `topics save` / `topics submit` and for `ResearchTopicSaveQueue` in the open app. It keeps one record per topic in `research-publish/sync-state.json` (`ResearchTopicSyncStore`; every read-modify-write takes a file lock, because the app, the background collector and the command line share it). An approved screening saved with its analysis (`screeningUpdateID`) shares the decision: both are sent by one push and one page check, or both stay.

| `syncState` | Meaning |
|---|---|
| `savedHere` | In the Library and staying here; `holdReason` and `lastError` say why |
| `syncPending` | Allowed to go out; not sent yet, or sending is unfinished |
| `pushed` | The remote has the commit; the online copy is not confirmed |
| `onlineDataMatches` | The site serves this update's `update.json` with the same SHA-256 |
| `pageReadable` | The rendered topic and update pages and their key figures were also read online |

| Event | What happens |
|---|---|
| Saved, authorized, nothing held in the topic | `syncPending`, then sent at once by the open app or `topics submit` |
| Saved as local only, or without a matching authorization | `savedHere`; the update itself is stored with `localOnly: true`, so the hold survives an interruption before the record is written |
| Saved after a held update of the same topic | `savedHere` for the whole topic: a topic is sent complete or not at all |
| Sent | `pushed`, `onlineDataMatches` or `pageReadable`, as far as the check got |
| Sending unfinished (offline, rejected, interrupted, helper or tool missing) | `syncPending` with the reason |
| Refused by a check (a figure SpinLab did not draw, a changed published update) | `savedHere` with the reason |
| A person releases the held updates | The released updates become eligible, `syncPending`, and the topic is sent at once |
| Authorization revoked or changed | Decided at the next attempt: `savedHere` with the reason, or sent to the new target |

A newer update saved while an older one is being sent stays `syncPending` or `savedHere`; the older run never marks it as synced. When two runs check the same page at once, a check that could not finish does not replace the completed one the other stored meanwhile.

### Why something was not sent

Callers branch on `holdReason`, never on words in a message.

| `holdReason` | Cause |
|---|---|
| `localOnly` | The draft was marked local only |
| `heldBack` | The topic contains an update kept local or without a recorded decision |
| `unauthorized` | No confirmed authorization matches the Library, topic, target or Web Repository |
| `decisionUnrecorded` | The update is saved, but its decision could not be written or read |

Any other failure is a reason in `lastError` and in the result. The helper's stderr is captured and redacted of credentials and private paths first.

Publishing fails closed: when `sync-state.json` is missing, unreadable or lacks an eligible decision for an update, nothing is sent. `ResearchTopicPublisher` sends only the exact list of updates that was checked and stops if a new one was saved in between. `topic.json`, the update folders and the index entry are all written from that one checked snapshot, and the helper refuses, before writing anything, a stage whose three lists of updates differ.

## Release, Revoke, Withdraw

- **Release** a held update: only a person, on the Publish page, and only under a confirmed authorization. The sheet first shows everything of the update that becomes public (every field of `update.json` a reader can use, and each picture with its data file). A topic that cannot be read says so, keeps its held updates listed and cannot be released. An update saved after the sheet was opened stays held.
- **Retry** checks the authorization again. For a topic without any record it also releases the updates, unless one of them is local only. `topics publish` never releases anything.
- **Revoke** the authorization: it is removed together with any waiting request. Sending stops; what is already online stays online. The record keeps the earlier result, and the page shows such a topic as saved here and names the earlier check as history.
- **Withdraw** a finding: save a later update that corrects it. Published updates are immutable, and the page links the old judgement to the correction. SpinLab has no command that takes published content off the site.

The state in a record holds for the `target` (remote, branch, site) it was reached on. Under another authorization, or in an older record without a target, the page shows the topic as not verified.

## Reconciling With the Site

Unfinished topics (`syncPending`, or `pushed` with an update still to confirm) are taken up again:

1. **In the open app**, whenever the Library is loaded, so at every launch, and when it changes (`PublishFeatureStore.libraryChanged`). This does not depend on the whole-Library automatic publish.
2. **With the app closed**, by the background collector (`BackgroundPhoneIntake`).
3. **By hand**, with `topics publish` or Retry.

All of them go through the same steps: check the authorization and the held updates again, rebuild the private clone from the remote, send what is missing, read the site back, and record the state or the reason. If the remote already has the content no commit is made; only the check runs. A failure is recorded on its topic, and recovery continues with the next one.

A topic whose online data was confirmed is not checked again at launch. An access denial ends the automatic retries of a pushed update, because repeating it cannot help.

## What Is Sent

- **Nothing else goes along.** The helper never touches the web checkout's files, index or commits. It uses the shared Git transport (`scripts/web_library_export/publish_transport.py`): one private clone and one lock per `(remote, branch)` under the publish data folder, reset to the remote branch, copying in only the topic (`topic.json`, `updates/`, `status.json`) and this topic's entry in `research/index.json` (others stay, none is added), and committing under `public/research/` only. It checks the real commit (one commit on the remote tip, only allowed paths, the index holds this topic plus what was there) and pushes without force. Uncommitted files, staged files and unpushed commits in the checkout are therefore neither carried nor changed nor lost.
- **Together with the whole publish.** Both whole-Library and topic publishing share the same private clone and lock in `scripts/web_library_export/publish_transport.py`, so they run one at a time on this Mac. Whole-site publishing leaves `public/research/` out of its staging copy and commit; topic publishing touches only `public/research/`. If the remote moves between sync and push, either side retries linearly on the new remote tip (at most three tries, never a merge commit or a force push).
- **Repeat and recovery.** The helper rebuilds the clone from the remote every time, so a killed run leaves nothing to clean up, publishing the same content again makes no commit and no second index entry, and a changed check time alone in `status.json` is not news (the Dataset states and the states of screening results are). An update that is already published may not change (the run is refused, and an older job cannot overwrite a newer judgement); the next publish marks a Dataset revised since in `status.json` while the update stays byte-identical.

## Checking the Site

On the exact HTTPS site bound to phone pickup, a confirmed authorization lets SpinLab read the existing desktop service token from Keychain. The verification helpers receive it over anonymous pipes. Direct TLS requests check the data and HTML. For rendering, the Node helper fetches same-origin resources and supplies the responses to Chrome without credentials or cookies. Only the site's canonical redirect from `/topics.html` to `/topics` with the same query can carry authentication. The HTML probe preserves its user agent and cache policy on that redirect. A rejected redirect reports only the stage, destination category and HTTP status. Other sites continue to use anonymous checks. A sign-in response or access denial stops automatic retries. After correcting access, use `topics publish --topic <id> --verify-only <update-id>` to check an already pushed update and persist its status without committing or pushing. Anonymous access protection is checked separately.

## Results and Exit Codes

`localOnly` (nothing left), `savedLocally` (the Library has the topic; offline, rejected or interrupted: the result says what is missing and the same command finishes it), `pushed` (the remote has the commit, the online `update.json` is not confirmed: sign-in page, old copy, site unreachable), `pageVerified` (the site serves this update's `update.json` with the same SHA-256; waiting is bounded) and `refused` (a check failed). For backward compatibility, `topics publish` exits 0 for `pageVerified`, 1 for `pushed`, 3 otherwise; `topics submit` exits 0 for `pageVerified` or `localOnly`, 1 for retryable `pushed`/`savedLocally`, 4 for non-retryable `missing`/`refused`, 3 for `notSaved`. The result also carries `topicLink`, `updateLink`, `changedFiles`, `checkedWhere` (`localRendering`, `isolatedSite` — `"checked"` only when a browser actually ran against the local site, otherwise `"notRun"` — and `realPhone: "notVerified"`), optional `syncState` (`savedHere`, `syncPending`, `pushed`, `onlineDataMatches`, `pageReadable`), and `pageReadable` (`"readable"`, `"notReadable"`, `"notVerified"`). After `update.json` matches, `scripts/verify_research_page.mjs` opens both `updateLink` and `topicLink` in headless Chrome to check `#topics-root[data-state="ready"]`, no failed scripts/styles, rendered update text, and every expected key figure rendered as a loaded `<img>` in the page, also inside a closed section (zero-figure updates are judged by text); HTTP 401/403 or login redirects yield `"notVerified"` without bypassing access control. Chrome gets 30 s to start (`scripts/start_chrome.mjs`); one that does not come up yields `"notVerified"` with the reason, never a pass. `"notReadable"` means that something of the page is wrong. A page whose files are still arriving when the check ends (80 s), or that the connection did not bring, is `"notVerified"` with how many were missing: a large report over a slow connection is not a broken page. The result of a screening task is recognized by the researcher's question, with which its page opens. `reason` says in the helper's own words and counts what was wrong, also behind access control, where it names no address or text of the site. Repeating `topics publish` re-verifies without creating a new commit or update. `syncState` is `pageReadable` only when `pageVerified` and `pageReadable == "readable"`; otherwise `onlineDataMatches`.

## End-to-End Acceptance

`python3 scripts/research_e2e.py` runs the whole path on one build, in isolation: a synthetic V2 Library (`ResearchEndToEndFixtureTests`, opt-in by `SPINLAB_RESEARCH_E2E_DIR`), the product binary as a command and, for the app-open case, as a second hidden process, a local bare repository as the remote, a local web server as the site and real headless Chrome (`scripts/research_e2e_pages.mjs`) at 390×844 and 1440×900. It starts from two requests (Samples 1–10, then 11–20 of one topic with a counterexample and a condition mismatch), adds a second topic that shares a Sample, revises one Dataset, fails one publish (offline) and interrupts another, submits a three-angle batch of one more Sample (0°, 30° and 60°, with a failed 1ω control, a repeated sweep and a temperature without 0°) and checks its rows, reasons and replay, analyses the symmetry of that Sample by its name and adds the result, which cannot be judged, to the topic without a draft, and checks that retries finish without a second update, that week 1's files on the site are byte-identical at the end, that `analyze recompute` reports no changed number and names the revised Dataset, that Library records outside `records/research` are untouched and that the Library and Compare pages still work. It writes the result JSON of every command, the coverage reconciled against the synthetic data, page captures, timings, figure and curve-file sizes and the list of what was not verified to `--out` (default `.build/research-e2e`, never committed).

`scripts/research_e2e_handoff.py` is its second part and also runs alone. It has a synthetic Library of its own with no publish target, and every draft is `localOnly`. It follows one topic through the rounds of [Continuing a Topic](../../SCIENCE_OPERATIONS.md#continuing-a-topic): a first screening, an approval without data, a repeat of one device only, an update that another writer saves in between, the same save again and a lost figure file with its restore. After each save it reads the topic back and checks that every open experiment is carried on or closed with a reason. It tests what the commands keep, not an agent's judgement.
