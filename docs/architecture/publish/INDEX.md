# Publish Architecture — Dispatch Entry

> **Source**: [`docs/architecture/INDEX.md`](../INDEX.md) routes by region; this file gives the Publish region's overview, its boundaries and what a change must not break.

Publish sends content of the open Library to a website, shows what happened, and holds what a person has not allowed to go out. It reads the Library and never changes what is stored there as science.

## Files

| File | Scope |
|---|---|
| `INDEX.md` | Overview, boundaries, layers, invariants and how to verify them (this file) |
| [`RESEARCH_TOPIC_SYNC.md`](RESEARCH_TOPIC_SYNC.md) | Research topics: authorization, state of an update from saved to online, recovery, what is sent and how the site is checked |
| [`docs/WEB_LIBRARY.md`](../../WEB_LIBRARY.md) | The website itself: templates, the whole-site export and publish script, page design |

## One Transport, Two Scopes

Whole-Library and research-topic publishing share one Git transport (`scripts/web_library_export/publish_transport.py`): one private clone and one exclusive file lock per `(remote, branch)`, one linear commit per run, and never a force push. The configured Web Repository checkout is read only for its remote URL and branch and is never modified. Authorization, triggers and holds stay separate: a held or failed whole-site update never blocks an authorized topic, and a held or refused topic never blocks the whole site.

| | Whole Library site | Research topics |
|---|---|---|
| What goes out | The export of the selected Library: `public/data`, `public/assets`, `public/raw-plots` and the page files (never `public/research`) | One topic at a time: `public/research/<topic>` and its entry in `public/research/index.json` |
| Who allows it | The Library and Web Repository chosen in settings; the publish button, or the automatic publish; a [held update](../../WEB_LIBRARY.md#held-updates) needs a person | A separate authorization (remote, branch, site, audience, topics) that only a person confirms on the Publish page |
| Starts when | Button; Library change or phone-visible Rules change in the open app; background run after a phone submission or any other Library or Rules Book change ([automatic publish](../../WEB_LIBRARY.md#automatic-publish)) | After a research save; at launch and on Library changes for unfinished topics; background collector; `topics publish`; Retry or Release on the Publish page |
| Entry | `PublishFeatureStore.publishWebLibrary`, then `WebLibraryPublishRun` | `ResearchTopicSyncCoordinator`, then `ResearchTopicPublisher` |
| Works in | Temporary stage directory, then the shared private clone under the shared lock | Temporary stage directory, then the same shared private clone under the same lock |
| Status | In memory, for this session; the last publish and a held update last in `web_publish_state.json` | Lasting, per topic, in `research-publish/sync-state.json` |
| The most it can claim | "Pushed to GitHub"; deployment is not checked | "Page readable", after the online copy and the rendered page were checked |

## Boundaries

| Neighbour | It owns | Publish does |
|---|---|---|
| Library | Research topics and their immutable updates (`ResearchTopicService`), Growth records, settings (including `LibrarySettings.webLibraryRepoPath`), Library identity | Reads them. The whole-site publish also rebuilds the derived Growth projection the export reads (`GrowthProjection`) and makes sure the Library has an identity. Sync state and authorization live in SpinLab's own data folder, never in the Library |
| Remote site | The Git remote's history and what the host serves | Adds commits, never forces a push, and calls something online only after reading it back from the site |
| App | Creating the store, supplying the selected Library and Web Repository, forwarding "Library changed" and "Rules saved", the command line and the background collector | Offers entries; it never names an App type (`PublishAppContext` is the only link) |
| Rules | The Rules Book | Reads the growth rules for the projection, tells the export which Rules Book an isolated launch uses, and decides which saved sections matter to the phone page |

Publishing adopts nothing: it writes no Note, no Sample Result and no raw data. Who may start what is decided once in [Scientific Operations](../../SCIENCE_OPERATIONS.md#boundaries).

## Layers

Folders and their layers are declared in `scripts/architecture_rules.json` and enforced by `scripts/check_architecture.py`.

| Folder | Holds |
|---|---|
| `UI/` | The Publish page, its confirmation sheets and `PublishAppContext` |
| `State/` | `PublishFeatureStore`: page state and the entry of the whole-site publish |
| `Logic/` | Decisions and runs. `ResearchPublishActions` is the open app's way to the research line: State calls it and opens no store itself |
| `Storage/` | The records in SpinLab's data folder: authorization (`ResearchPublishScopeStore`), sync state (`ResearchTopicSyncStore`) and the whole-site publish (`WebPublishStateStore`) |
| `Domain/` | Value types every layer passes on: authorization, sync record, publish result, held update |

## What Must Not Break

| Invariant | Pinned by |
|---|---|
| **Nothing goes out unreleased.** An update that is local only, was saved without a matching authorization, or has no recorded decision is never sent by a later publish of its topic. A missing or unreadable sync record means "do not send" | `ResearchTopicSyncTests` |
| **Only the checked snapshot is sent.** An update saved while a publish is being prepared appears nowhere in what leaves the Mac, not even its title | `ResearchTopicSyncTests`, `scripts/tests/test_publish_research_topics.py` |
| **Only a person authorizes and releases.** A command can leave a request, never confirm it (isolated launches excepted); a request that changed under review, or belongs to another Library, confirms nothing | `ResearchTopicSyncTests`, `ResearchTopicPublishTests` |
| **Before a release, the person sees everything that becomes public**, and a topic that cannot be read cannot be released | `ResearchTopicSyncTests` |
| **A script never writes into the app bundle**, which would break the app's signature and make macOS forget its permissions. Every script starts through `BundledScript` | `V552WebLibraryPublishServiceTests`, `scripts/tests/test_bundled_scripts_leave_bundle_unchanged.py` |
| **After a revocation, the Mac and the site do not contradict each other.** Nothing more is sent, nothing online is deleted, and the page shows no earlier check as valid now | `ResearchTopicSyncTests` |
| **A state is never better than what was checked.** An older run cannot mark a newer update as synced, and a check counts only for the target it was made on | `ResearchTopicSyncTests` |
| **Published updates never change**, and no push is forced | `scripts/tests/test_publish_research_topics.py` |
| **One transport, separate scopes.** Both lines share one private clone and one lock per `(remote, branch)`, never touch the configured checkout, and never force-push. Whole-site commits exclude `public/research/`; topic commits touch only `public/research/<topic>/` and `public/research/index.json`. Holds or errors in one line never block the other | `ResearchTopicSyncTests`, `PublishFeatureStoreTests`, `scripts/tests/test_publish_research_topics.py`, `scripts/tests/test_web_library_publish_guards.py` |
| **One whole-site publish at a time on this Mac**, and a change during a run is published afterwards | `V552WebLibraryPublishServiceTests` (lock between processes), `WebLibraryAutoPublisherTests`, `PublishFeatureStoreTests` |
| **Published content never disappears unasked.** A whole-site publish that would remove a Sample, Batch, result or Growth record is held in the app and in the background run, and a person's agreement covers only what was shown | `WebPublishHoldTests`, `scripts/tests/test_web_library_publish_guards.py` |
| **Secrets and private paths stay out** of results, records and messages | `ResearchTopicSyncTests`, `ResearchVerificationTests`, `scripts/tests/test_publish_research_topics.py` |

## How To Verify a Change

[Test Selection Rule](../TESTING_STRATEGY.md#test-selection-rule) decides when each check runs.

- **Swift behaviour:** the test classes above, with `./scripts/run_full_tests.sh --filter <suite>`. They use temporary folders and a local bare repository, never a real remote.
- **The scripts:** `python3 -m pytest scripts/tests/test_publish_research_topics.py` for topics, `scripts/tests/test_web_library_publish_guards.py` for the whole-site script.
- **The whole path** from a saved study to the rendered page: `python3 scripts/research_e2e.py` ([what it covers](RESEARCH_TOPIC_SYNC.md#end-to-end-acceptance)).
- **The page:** `PublishPageViewTests` renders it offline. Changes to what a person clicks follow the [GUI acceptance rules](../../../scripts/gui_validation/README.md#choosing-the-minimum-sufficient-verification).
- **Placement:** `python3 scripts/check_architecture.py`.

A real site is never used to test a change.
