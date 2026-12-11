# Library Archive Storage

## Archive Canonical

The internal archive under App Support is the canonical source of truth for all archived measurements. The Library Root directory (user-chosen) is a mirror/working location; App Support is authoritative for index reconstruction.

- Once archived, records must not be silently modified by any automated process.
- `LibraryWriteTransaction` is the only permitted write interface for paired file + sidecar writes. Do not bypass it.

## Filesystem Sync Direction

Sync is one-way: **filesystem → app state**, never the reverse. `LibrarySyncService` reads the filesystem and rebuilds the in-memory index; it never writes back to disk except through `LibraryWriteTransaction`.

`LibraryStore` owns the persistent drawer index and measurement list. It exposes an `AsyncStream<LibraryState>` for FeatureStore consumption.

## Drawer and Settings

`LibrarySettingsStore` persists Library Root path and user preferences. Settings are separate from the measurement index; changes to Library Root trigger a re-sync via `LibrarySyncService`.

`LibrarySort` owns sort key and direction logic for the measurement list. Sort state is persisted separately from index data.

## Audit Log

The audit log is append-only and maintained under both Library Root and App Support. If the log file exists but cannot be read, the write is skipped to prevent overwrite. Full PO promise: `specs/01_PRODUCT_RULES.md` (Audit and traceability).

Logging is routed through `LibraryLogger`.

## Inbox → Library Write Boundary

`LibraryWriteTransaction` is the sole entry point for Inbox apply writes (file archiving + sidecar generation). Time sequence: see `docs/architecture/inbox/CONFIRM_AND_APPLY.md`. Risk: `SP-010`.

`LibraryDiskCleanupService` handles `_spinlab` artifact directory cleanup when measurements are deleted. It must not interfere with active Workbench result writes.

## Invariants

- `LibraryWriteTransaction` is the only write path into the archive. No view or FeatureStore writes directly to disk.
- Filesystem sync is always `filesystem → app state`; the reverse direction must not occur.
- Audit log is append-only; a non-readable existing log blocks the write (does not overwrite).

## Tests

Start with `V416DeleteAppliedMeasurementTests.swift`, `V343DeleteWorkbenchResultTests.swift`.

## Code Map

- `Sources/SpinLabApp/Library/Storage/LibraryStore.swift` — owns library filesystem persistence and node caches
- `Sources/SpinLabApp/Library/Storage/LibraryStore+RootAndIndex.swift` — maintains root verification and index rebuild persistence
- `Sources/SpinLabApp/Library/Storage/LibraryStore+Drawers.swift` — writes and removes batch and sample drawer files
- `Sources/SpinLabApp/Library/Storage/LibraryStore+MeasurementSets.swift` — persists per-sample measurement set selections
- `Sources/SpinLabApp/Library/Storage/LibraryStore+Backup.swift` — mirrors a V1 library root into backup storage; a V2 root goes to `Sources/SpinLabApp/Library/Backup/LibraryV2BackupService.swift`
- `Sources/SpinLabApp/Library/Storage/LibraryStore+ChangeLogs.swift` — records append-only sample and batch edit logs
- `Sources/SpinLabApp/Library/Storage/LibraryStore+RegistryLogs.swift` — proxies registry manual and metadata log persistence
- `Sources/SpinLabApp/Library/Storage/LibraryStore+PathsAndCache.swift` — resolves library paths and maintains node caches
- `Sources/SpinLabApp/Library/Logic/LibrarySyncService.swift` — filesystem scan and app-state sync (one-way: filesystem→state)
- `Sources/SpinLabApp/Library/Storage/LibrarySettingsStore.swift` — Library Root path and user preferences persistence
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+Settings.swift` — library root/backup path updates, verification, and backup sync coordination
- `Sources/SpinLabApp/Library/State/LibraryFeatureStore+PreviewSync.swift` — sync review preparation, incremental refresh, drawer mutation commits, and file sync orchestration
- `Sources/SpinLabApp/Library/Logic/LibraryLogger.swift` — audit log append writer (Library Root + App Support)
- `Sources/SpinLabApp/Library/Domain/LibraryDomainModels.swift` — Tier 2 Library domain entities (LibraryIndex, LibrarySample, LibraryBatch, AppliedMeasurement, LibraryWarning, change log types)
- `Sources/SpinLabApp/Library/Logic/LibraryModels.swift` — Tier 3 Library UI projections (LibraryPreview, LibraryDiff, LibraryRefreshReview, edit drafts, log entry display types)
- `Sources/SpinLabApp/Library/Logic/LibrarySort.swift` — sort key and direction logic for measurement list
- `Sources/SpinLabApp/Library/Storage/LibraryWriteTransaction.swift` — sole write interface for paired file + sidecar archive operations
- `Sources/SpinLabApp/Library/State/LibraryDiskCleanupService.swift` — artifact directory cleanup on measurement deletion
- `Sources/SpinLabApp/Library/Storage/LibraryDestinationSubpath.swift` — root-relative destination subpath computation for archive writes
- `Sources/SpinLabApp/Inbox/State/ArchivedRecordResolverService.swift` — resolves archived record paths and validates archive directory integrity
- `Sources/SpinLabApp/Library/Storage/DomainRepositories.swift` — AsyncStream-backed repositories for Library drawers and sidecar data
- `Sources/SpinLabCore/AtomicFileWriter.swift` — atomic file write utility ensuring no partial writes land on disk
- `Sources/SpinLabApp/Library/Storage/LibraryArchiveScanService.swift` — registry install, measurements directory management, and managed-path detection
- `Sources/SpinLabCore/ContentFingerprintService.swift` — SHA-256 content fingerprint computation for duplicate detection
- `Sources/SpinLabApp/Library/Storage/ManagedStorage.swift` — superseded; split into LibraryArchiveScanService, InboxImportFilterService, ContentFingerprintService (14c-c5)

## Storage v2 shared assets (task 5A)

- Owner: `Library/Assets/LibraryAssetService` (workflow-neutral) over `LibraryAssetDatabase` (system SQLite3, `_spinlab/library.sqlite`, schema v1 plus a `files_json` registration column). AFM supplies only `Library/Assets/AFM/AFMDatasetCodec.swift` (`AFMDatasetCodec`, `AFMIBWStandardizationAdapter`).
- SQLite owns relations and registration; files under `storage/<src_|dst_ ID>/` own content. Every cross-system change persists an `asset_operations` record before touching files; `recoverPendingOperations` completes or rolls back, removing only registered files.
- Fail-closed (K13): missing database with non-empty `storage/`, corrupt database, or unknown schema version stop with an error; they are never read as empty.
- The pre-asset `permanentlyDeleteTrashedSample` refuses V2 samples that have assets or while an operation is pending; deletion goes through `planPermanentSampleDeletion` / `commitPermanentSampleDeletion`. V2 backup is a verified snapshot folder (`Library/Backup/`: `spinlab-backup-<UTC>/` with `backup_manifest.json`, SQLite online backup, 3 kept, restore only into an empty folder), taken by `syncBackup` / `LibraryBackupEntry` and never the V1 file mirror. No V2 Inbox or GUI entry yet (task 5B).
- V1 to V2 migration (`Sources/SpinLabApp/Library/Migration/`, design-11 section 6.6.2) is a headless mode of the same binary (`--migrate-v1-library`, `--write-migration-tombstone`, `--rollback-migration`, `--restore-v2-backup`, see `Sources/SpinLabApp/Library/Migration/LibraryMigrationRunner.swift`). It scans the V1 source read-only under a freeze lock, writes the copy behind a `_spinlab/migration_in_progress.json` sentinel (removed only after reconcile), ingests each Source through `LibraryAssetService.ingestAsset` with deterministic operation IDs, keeps its report outside both Libraries, and, in the same run that holds the source lock, marks the source with `_spinlab/migrated_to.json` once the user confirms the switch (`--write-migration-tombstone` only finishes a crashed run). It standardizes with the Rules Book the app uses. `LibraryMigrationGuard` (open path only) makes a sentinel copy or a tombstoned Library read-only.
