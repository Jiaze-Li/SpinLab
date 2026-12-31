# Library Archive Storage

What lives on disk, who writes it, and the sidecar file contract. Data-model rules (K1–K13) are in `specs/03_DATA_MODEL.md`.

## Authority

The user-chosen Library Root is the archive. App Support is not archive authority.

| Layout | Authority | Derived |
|---|---|---|
| V1 | `batches/.../samples/<key>/sample.json`, measurement files and their sidecars | `index/library_index.json` (cache; rebuilt from files by an explicit, fail-closed sync) |
| V2 | `records/batches/`, `records/samples/` (`batch.json`, `sample.json`) plus `_spinlab/library.sqlite` and `storage/` | projections such as growth search facts |

- `LibraryLayoutRouter` picks the layout from `_spinlab/layout_version.json`. A `records/` folder without the marker, an unknown version, a corrupt marker or a mixed V1/V2 layout refuses the write (fail-closed).
- On a writable open, `LibraryOpenTasks` asks `LibraryStore.ensureRootDirectories` to initialize an empty root. `LibraryLayoutRouter` stages empty `batches` and `samples` under `.spinlab-new-records`, writes the V2 marker, then renames the staging folder to `records`. Only that empty staging tree and its expected metadata can resume. A missing root, unexpected contents or links inside the staging tree stop setup. The selected root may be a symbolic link. Layout routing rejects symlinks below it at the marker, index and record paths.
- `LibraryWriteLease` gives one process the write lock for one Library (`flock` on a lock file outside the Library). Without the lease the Library is read-only. The holder writes whether it is the app or the background phone collector into the lock file; the app waits up to 15 seconds for the collector's short hold instead of opening read-only, and never waits for another app ([phone collection](../../PHONE_WRITEBACK_CONTRACT.md)).
- Once archived, records must not be silently modified by any automated process.
- App Support holds `library_settings.json` (`LibrarySettingsStore`), the Rules Book pointer, the import audit mirror and the legacy `measurements/` managed copies (`LibraryArchiveScanService`, cleared at startup).

## JSON records

`SpinLabCore.LibraryJSON` creates independent encoders and decoders for Library records, including chart manifests read back from Workbench. Records use ISO 8601 dates and sorted, indented output. Compact ISO payloads retain their original formatting for migration and embedded growth fields. The manifest encoder keeps Foundation's default date representation for formats that already use it. Content fingerprints, signatures and formats with explicit slash escaping keep their own byte conventions.

For a single file in an existing directory, `AtomicFileWriter.writeInExistingDirectory` checks the destination against the process lease and delegates atomic replacement to Foundation. It cannot recreate a deleted record folder. The initializer or migration sentinel prepares the layout marker directory. The marker writer refuses to recreate it if it disappears. Record stores retain their mutation locks, preflight checks and cache invalidation. Transaction staging, exclusive creation and rollback keep their own commit boundaries.

## Writers

Inbox owns the apply workflow; Library owns storage. Views never write to disk directly; writes go through the store and services below. The index is rebuilt from files, never files from the index.

- **Inbox apply, V1:** `LibraryWriteTransaction` writes a measurement file and its sidecar together and rolls both back on failure. It is the only path for that paired write and is used only by V1 Inbox apply. Sequence: [CONFIRM_AND_APPLY.md](../inbox/CONFIRM_AND_APPLY.md).
- **Inbox apply, V2:** `LibraryAssetService` (see Storage v2 assets).
- **Sample edits, drawers, trash:** `LibraryStore` and the services in [SAMPLE_METADATA_EDITING.md](SAMPLE_METADATA_EDITING.md).
- **Sidecar overrides and recompute:** see Sidecar (V1).
- `LibraryDiskCleanupService` removes `_spinlab` artifact folders when measurements are deleted. It must not interfere with active Workbench result writes.

The import audit log (`AuditLogger`) is described in [CONFIRM_AND_APPLY.md](../inbox/CONFIRM_AND_APPLY.md#audit-log). `LibraryStore` owns filesystem persistence and node caches. `DomainRepositories` streams pending imports and archived records (`AsyncStream`) to feature stores. `LibrarySort` is a natural batch-ID sort with no persisted state.

## Sidecar (V1)

`SpinLabFileSidecar` (`<file>.spinlab.json`, next to the measurement file) is a cross-cutting file contract: Inbox writes it, Library reads and rewrites it, Workbench search reads it. Sidecars exist only in V1 Libraries; V2 keeps the confirmed context in SQLite.

- Schema changes require migration and tests across Inbox, Library and Workbench, not local UI-only edits.
- Do not add Library-only fields to the sidecar; use the Library index instead.
- App index or state may mirror sidecar data for fast lookup but must not silently diverge.
- Code that reads every sidecar under a root must go through `LibrarySidecarBulkReader`, which skips and logs a corrupt sidecar instead of failing the whole read.

Fields (version 2): `version`, `workflow`, `autoDetectedWorkflow`, `workflowOverride`, `workflowSource`, `workflowDisplayName`, `channels`, `sourceFilePath`, `appliedAt`, `ruleSnapshot` (`ruleSetVersion`, `ruleSetFingerprint`, `appliedAt`, `fields`: `sampleID`, `conditions`, `substrateTags`, each with its rule source), `userOverrides.conditions`, and optional `sampleKey` and `measurementTimestamp`. A version-1 top-level `conditions` map is migrated on decode and never written. Effective conditions are the rule snapshot overlaid with user overrides.

Library writes sidecars in three places:

- Condition overrides from `MeasurementConditionDetailView`, saved by `LibraryFeatureStore+AppliedMeasurements`. A sidecar that cannot be read or written is logged and shown to the user.
- Recompute: when a sidecar's rule fingerprint is stale, `RecomputeStaleBannerView` offers a preview and bulk recompute (`LibraryFeatureStore+Recompute`, `LibrarySidecarService`).
- `SidecarConditionConversion` is a one-time conversion of legacy condition values to workflow-declared typed inputs. It reports and keeps old values with their sources when no replacement was resolved. A successful rename uses only the new key. It copies each sidecar under `_spinlab/backups/` before rewriting it and writes a completion marker under `_spinlab/migrations/`.

Views show sidecar values as stored; they must not reinterpret or re-normalise them beyond display formatting.

## Storage v2 assets

- Owner: `LibraryAssetService` (workflow-neutral) over `LibraryAssetDatabase` (system SQLite3, `_spinlab/library.sqlite`, schema v1 plus a `files_json` registration column). AFM supplies only `Library/Assets/AFM/AFMDatasetCodec.swift` (`AFMDatasetCodec`, `AFMIBWStandardizationAdapter`).
- SQLite owns relations and registration; files under `storage/<src_|dst_ ID>/` own content. Every cross-system change persists an `asset_operations` record before touching files; `recoverPendingOperations` completes or rolls back, removing only registered files.
- Fail-closed (K13): a missing database with a non-empty `storage/`, a corrupt database or an unknown schema version stop with an error; they are never read as empty.
- The pre-asset `permanentlyDeleteTrashedSample` refuses V2 samples that have assets or while an operation is pending; deletion goes through `planPermanentSampleDeletion` / `commitPermanentSampleDeletion`.
- `AssetDeletionPlanner` computes the affected assets, file counts and fingerprint for samples and individual assets. `LibraryAssetService` builds a fresh plan inside the commit transaction and checks it against the preview before recording a pending deletion.
- Backup and restore: see [Backup](#backup).
- Growth records live in V2 `batch.json` `growths` (`LibraryStore+Growth`); `GrowthProjection` is rebuilt from them and is not an authority. Once a Batch has Growths, the old numbers of its growth conditions stay stored but are not shown: `GrowthNumericFields` gives readers the Growth values instead. `GrowthConversion` makes the first Growth of an old Batch from a reviewed plan ([`growths`](../inbox/AGENT_CLI.md#old-growth-conditions-growths-spinlabgrowth-conversionv1)).

## Backup

SpinLab checks the whole Library, including measurements, daily while open and on Sync Backup. A V1 Library has no backup.

- **Every day.** `LibraryBackupRun.keepDaily`, started by `SpinLabApp`, looks a minute after launch and then once an hour, and checks when the latest snapshot is older than today. A successful check of an unchanged version suppresses repeat checks of that version for the day while the app stays open. A new or empty Backup Path gets checked at the next look. A failed one is tried again an hour later, never sooner, and its error stands in the Library Overview and settings. An alert appears once when tries fail and the newest snapshot is more than two days old or there is none. Without a Backup Path, or with a Library that is V1 or read-only here, nothing is tried. Isolated launches and tests never start it. While the app is closed nothing is backed up; the next launch catches up.
- **Snapshot.** `LibraryV2BackupService` writes `spinlab-backup-<UTC>/` with everything below `records/`, `storage/`, `index/` and `_spinlab/`, and a `backup_manifest.json` that lists every file with its SHA-256. Only the pictures, curves and groups of raw-value plots (`RawPlotStore.derivedPaths`) are left out: `raw-plots draw` makes them again. SQLite is copied with the online backup API. A snapshot gets its name only after it was verified.
- **History.** A changed path, directory (including an empty one), size, digest or Library identity matters. The backup time and app version do not. A verified match with the latest snapshot creates no version. SpinLab never expires completed snapshots. Allow enough space for an independent temporary copy even on a check with no changes.
- **Local freeze.** A Backup Path registered by the owner with MacHost ArchiveLock uses one flat repository. Ordinary paths keep full snapshots without freeze protection. Registration is separate from choosing the Backup Path. Never point the ordinary automatic archive lock at a working directory. The helper verifies the registered directory and its local protection. SpinLab stages a native snapshot outside it, checks the Library ID, verifies reusable content, then submits missing `obj-<SHA256>` files followed by `snap-<UTC>-<SHA256>.zlib` (the compressed original manifest, named by the digest of its compressed bytes). Only a verified manifest and matching objects constitute a local version. Interrupted batches can leave reusable objects. A failed verification or missing confirmation is an error, never permission to remove history. A retry checks what actually reached the folder.
- **Protection boundary.** ArchiveLock is a fixed local command. The submitting account may append, and cannot directly replace, delete or edit a sealed file. The account is trusted to submit genuine snapshots. The lock does not protect against administrators or remote sync changes. Keep OneDrive content downloaded and separately verify cloud recovery. Never assume changing the Backup Path transfers old history. Before retiring a source check all copies, including external archive folders and external configuration.
- **One at a time.** The button starts none while one runs, and a run removes unfinished `.partial-<UTC>/` folders only while it holds the run lock, so never the folder of another run. Asset commits wait only while the files are copied.
- **Restore.** `--restore-v2-backup --backup <snapshot> --target <empty folder>` takes either a complete snapshot folder or a frozen manifest file. Frozen versions rebuild a private, writable snapshot with its original name before native verification. Keep its objects alongside the manifest. Restore verifies the copy. IDs, revisions and links stay the same. The restored folder is then chosen as Library Root.
- **Inspect.** Use `--compare-v2-backups --before <version> --after <version>` for verified versions with the same Library ID. The JSON reports added, removed and modified paths (directories end in a slash), possible one-to-one moves by digest, and record and link changes by identity. Missing from a version does not mean absent from all history. For one file use `--restore-v2-backup --backup <version> --file <relative path> --target <new file>` outside the active Library.
- **Snapshots of v7.67** (`spinlab-catalogue-<UTC>/`) leave out the measurement files that were in the archive. SpinLab never lists, counts or deletes them, and refuses to restore one: only v7.67 can, together with the archive folders.

## Research topics

`ResearchPlanStore` keeps one Library-wide Markdown file per confirmed revision at `records/research-plan/<revision>-<sha256>.md`. This is a sibling of the topics folder and is included in the existing V2 backup of records. The Library write lease, asset lock and atomic file writer protect the append. Reads verify the file against its name. Use the Research editor for changes. Never edit, rename or replace these historical files outside SpinLab.

- Owner: `ResearchTopicService` (validation, save, list, show) over `ResearchTopicStore` (disk), both in `Library/Research/`; the Contract v1 models are `ResearchTopicModels`. The data meaning is in [`specs/03_DATA_MODEL.md`](../../../specs/03_DATA_MODEL.md#research-topics).
- Location: `records/research/<topicID>/` in a V2 Library. It sits under `records/`, so the backup (`V2BackupTree.rootFolders`) and restore carry it with no special case, and `LibraryLayoutRouter` and the Sample/Batch scans (`records/samples`, `records/batches`) never see it. Sample deletion works on registered assets and Sample records only, so it neither fails on topics nor removes them.
- Writing: an update is staged in a hidden `.partial-…` folder and renamed into `updates/`; only then does `topic.json` list it. A crash in between leaves a complete, unlisted update, which the next save lists (`ResearchTopicStore.recover`); hidden leftovers are removed. A new topic is staged whole and renamed. Readers skip hidden names and throw on any unreadable or inconsistent record (K13).
- Write lease: `save` needs `LibraryWriteLease.holdsWritableLease`; otherwise `ResearchTopicService` reports `readOnly` and writes nothing. When the CLI sees the Library is held writable by an open SpinLab process (and not migration-blocked), it hands the draft and figures over through `ResearchTopicSaveQueue` (`research-save-requests/` outside the Library, atomic renames `pending-` → `processing-` → `done-`); the open app re-validates and saves through `ResearchTopicService` without starting whole-Library automatic publish. It also takes `ResearchAssetLock` (`LibraryAssetService.commitLock`) while writing, so a backup never sees a half-written update.
- Evidence numbers: `save` takes a required `ResearchEvidenceFilling`, asks it for the numbers of the draft's evidence before anything is written, and compares or fills them (`ResearchTopicService+Evidence`). Library defines the interface and never computes; `App/` passes the 3ω implementation to the command and to the open app alike.
- Reading assets: Dataset existence, owner Sample and revision come from `listMeasurementCatalog`; nothing in `storage/` or SQLite is written.
- Command: `--inbox-agent topics list | show | save | submit` (`InboxAgentCommandLine+Topics`, strict words). Figures come from a prepared folder (`figures.json` next to its files) given with `--figures`; only a folder that `topics submit` drew is accepted, because every figure must carry SpinLab's origin and seal (`ResearchFigureSeal`), and publishing checks the stored pictures against it again. The seal's key is made once, on the first drawing, in SpinLab's own data folder: `AtomicFileWriter.createIfAbsent` never replaces an existing file, so the app, the background collector and the command line all get the same key, and a damaged or unreadable key is an error, never a reason to make a new one.

## V1 to V2 migration

`Sources/SpinLabApp/Library/Migration/` is a headless mode of the same binary (`--migrate-v1-library`, `--write-migration-tombstone`, `--rollback-migration`, `--restore-v2-backup`; see `LibraryMigrationRunner.swift`).

- It scans the V1 source read-only under a freeze lock and writes the copy behind a `_spinlab/migration_in_progress.json` sentinel, removed only after reconcile.
- Each Source is ingested through `LibraryAssetService.ingestAsset` with deterministic operation IDs, standardised with the Rules Book the app uses.
- The report is kept outside both Libraries. In the same run that holds the source lock, the source is marked with `_spinlab/migrated_to.json` once the user confirms the switch; `--write-migration-tombstone` only finishes a crashed run.
- `batch.json` is copied with a structural remap only; growths are not converted. Preflight reports growth duplicates and conflicts.
- `LibraryMigrationGuard` (open path only) makes a sentinel copy or a tombstoned Library read-only.

## Tests

Start with `V416DeleteAppliedMeasurementTests.swift`, `V343DeleteWorkbenchResultTests.swift`, `V250SidecarTests.swift`.

## Code Map

- `Sources/SpinLabApp/Library/Storage/LibraryStore.swift` — owns library filesystem persistence and node caches
- `Sources/SpinLabApp/Library/Storage/LibraryStore+RootAndIndex.swift` — maintains root verification and index rebuild persistence
- `Sources/SpinLabApp/Library/Storage/LibraryStore+Drawers.swift` — writes and removes batch and sample drawer files
- `Sources/SpinLabApp/Library/Storage/LibraryStore+MeasurementSets.swift` — persists per-sample measurement set selections
- `Sources/SpinLabApp/Library/Backup/LibraryV2BackupService.swift` — takes, verifies and lists backup snapshots; restore is in its `+Restore` file
- `Sources/SpinLabApp/Library/Storage/LibraryStore+ChangeLogs.swift` — records append-only sample and batch edit logs
- `Sources/SpinLabApp/Library/Storage/LibraryStore+PathsAndCache.swift` — resolves library paths and maintains node caches
- `Sources/SpinLabApp/Library/Storage/LibraryStore+Measurements.swift` — copies measurement files and loads applied sidecar projections
- `Sources/SpinLabApp/Library/Storage/LibraryStore+SidecarEnumeration.swift` — enumerates sidecar URLs, snapshots, and decodes applied sidecars
- `Sources/SpinLabApp/Library/Storage/LibraryLayoutRouter.swift` — detects V1/V2 layout from the version marker and refuses mixed or corrupt layouts
- `Sources/SpinLabCore/LibraryWriteLease.swift` — single-process write lease for the open Library
- `Sources/SpinLabApp/Library/Storage/LibrarySettingsStore.swift` — Library Root path and user preferences persistence
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+Settings.swift` — library root/backup path updates, verification, and backup sync coordination
- `Sources/SpinLabApp/Library/State/LibraryBackupRun.swift` — the run of the Sync Backup button and of the daily backup: one at a time, and its message
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+FileSync.swift` — brings the index and the page in line with the files on disk, index recovery and sidecar backfill
- `Sources/SpinLabApp/Library/Domain/LibraryDomainModels.swift` — Library domain entities (LibraryIndex, LibrarySample, LibraryBatch, AppliedMeasurement, change log types)
- `Sources/SpinLabApp/Library/Logic/LibraryModels.swift` — Library UI projections (LibraryPreviewBatchGroup, edit drafts)
- `Sources/SpinLabApp/Library/Domain/LibrarySort.swift` — natural batch-ID sort
- `Sources/SpinLabApp/Library/Storage/LibraryWriteTransaction.swift` — paired file + sidecar write with rollback for V1 Inbox apply
- `Sources/SpinLabApp/Library/State/LibraryDiskCleanupService.swift` — artifact directory cleanup on measurement deletion
- `Sources/SpinLabApp/Library/Storage/LibraryDestinationSubpath.swift` — root-relative destination subpath computation for archive writes
- `Sources/SpinLabApp/Library/Storage/DomainRepositories.swift` — AsyncStream repositories for pending imports and archived records
- `Sources/SpinLabCore/AtomicFileWriter.swift` — atomic file writes with no partial file on disk, and creating a file only when its name is free (also between processes)
- `Sources/SpinLabApp/Library/Storage/LibraryArchiveScanService.swift` — managed `measurements/` directory and managed-path detection
- `Sources/SpinLabCore/ContentFingerprintService.swift` — SHA-256 content fingerprint computation for duplicate detection
- `Sources/SpinLabDomain/Sidecar/SpinLabFileSidecar.swift` — sidecar schema and Codable contract shared by Inbox, Library, and Workbench <!-- legitimate_cross_cutting -->
- `Sources/SpinLabApp/Library/Storage/LibrarySidecarReader.swift` — reads and decodes one sidecar from disk
- `Sources/SpinLabApp/Library/Storage/LibrarySidecarWriter.swift` — encodes and atomically writes one sidecar
- `Sources/SpinLabApp/Library/Storage/LibrarySidecarBulkReader.swift` — the one bulk sidecar reader; skips and logs corrupt files
- `Sources/SpinLabApp/Library/Storage/LibraryRootAccess.swift` — activates scoped library-root traversal and enumerates measurement sidecars for search
- `Sources/SpinLabApp/Library/Logic/LibrarySidecarService.swift` — sidecar recompute and dry-run diff
- `Sources/SpinLabApp/Library/Logic/LibrarySidecarCapability.swift` — capability protocol for sidecar read/write/recompute
- `Sources/SpinLabApp/Library/Logic/SidecarConditionConversion.swift` — one-time conversion of legacy sidecar conditions to workflow-declared inputs, with backups
- `Sources/SpinLabApp/Library/Logic/SidecarCompositionUseCase.swift` — composes a sidecar from parsed fields and the confirmed draft
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+AppliedMeasurements.swift` — applied measurement projection, sidecar loading, and condition override persistence
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+Recompute.swift` — stale sidecar detection, recompute preview, and bulk recompute apply
- `Sources/SpinLabApp/Library/UI/MeasurementConditionDetailView.swift` — shows and edits effective conditions of one measurement
- `Sources/SpinLabApp/Library/Growth/LibraryStore+Growth.swift` — reads and writes V2 `batch.json` growths
