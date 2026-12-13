import Foundation
import SQLite3
import SpinLabCore

/// Failures of the shared asset store. Every case is fail-closed (K13): none of them is ever
/// treated as "empty library".
enum LibraryAssetError: LocalizedError, Equatable {
    case v2Required
    case databaseRelationsLost
    case databaseCorrupt(String)
    case databaseUnknownVersion(String)
    case sqlite(String)
    case invalidSample(String)
    case assetNotFound(String)
    case assetNotReady(String)
    case invalidPayload(String)
    case unsafePath(String)
    case staleRevision(datasetID: String, expected: Int, current: Int)
    case operationKindMismatch(String)
    case datasetCorrupt(String)
    case sourceMismatch(String)
    case crossSampleReuseRejected(String)
    case ownershipViolation(String)
    case planChanged
    case sampleNotTrashed(String)
    case pendingOperations(Int)
    case deletionPlanRequired(String)
    case lastDatasetDeletionRejected(datasetID: String, sourceID: String)
    case assetInUse(assetID: String, dependentCount: Int, dependentKinds: [String])
    case cleanupFailed(String)
    case operationRequestMismatch(String)
    case plotRevisionMismatch(plotID: String, expected: Int, current: Int)
    case plotInputsChanged(String)
    case libraryContextChanged(String)
    /// An automatic publish was withdrawn before it became visible (preset changed/disabled, session ended).
    case autoPlotCancelled(String)
    /// Schema 2 library opened by a path that may not upgrade it (read-only or non-writer use).
    case databaseUpgradeRequired(String)
    /// A confirmed context value would be overwritten or contradicted (WP1 §3.2).
    case contextConflict(String)
    /// The Library copy of a Source failed verification; it cannot be read as the original bytes.
    case sourceUnavailable(String)
    /// Scientific context or content of an existing Dataset may only change through the formal
    /// correction (Task 11 P2a-2).
    case contextCorrectionRequiresDatasetRevision(String)
    case alreadyStandardizedWithDifferentMapping(String)
    /// A scientific correction was refused; nothing was changed.
    case correctionRefused(code: String, detail: String)
    /// An unfinished task whose file was meanwhile standardized differently. Retrying cannot succeed.
    case standardizationSuperseded(String)

    var errorDescription: String? {
        switch self {
        case .v2Required:
            return "Shared asset storage requires a Storage v2 library."
        case .databaseRelationsLost:
            return "'_spinlab/library.sqlite' is missing but 'storage/' is not empty. Refusing to rebuild an empty asset database (fail-closed)."
        case let .databaseCorrupt(reason):
            return "Asset database is corrupt or incomplete: \(reason). Refusing write (fail-closed)."
        case let .databaseUnknownVersion(version):
            return "Asset database schema version '\(version)' is not supported. Refusing write (fail-closed)."
        case let .sqlite(message):
            return "Asset database error: \(message)"
        case let .invalidSample(reason):
            return "Invalid target sample: \(reason)"
        case let .assetNotFound(id):
            return "Asset '\(id)' was not found."
        case let .assetNotReady(id):
            return "Asset '\(id)' is not ready."
        case let .invalidPayload(reason):
            return "Invalid standardized payload: \(reason)"
        case let .unsafePath(path):
            return "Refused unsafe asset path '\(path)'."
        case let .staleRevision(datasetID, expected, current):
            return "Dataset '\(datasetID)' revision is \(current), not the expected \(expected). The stale correction was rejected."
        case let .operationKindMismatch(id):
            return "Operation '\(id)' was already used for a different kind of operation."
        case let .datasetCorrupt(reason):
            return "Dataset content is corrupt or incomplete: \(reason)"
        case let .sourceMismatch(reason):
            return "Reused source does not match the new file: \(reason)"
        case let .crossSampleReuseRejected(reason):
            return "Cross-sample source reuse is forbidden: \(reason)"
        case let .ownershipViolation(reason):
            return "Research ownership constraint violated: \(reason)"
        case .planChanged:
            return "Asset links or dependencies changed since the deletion plan was made. Re-confirm the plan."
        case let .sampleNotTrashed(uid):
            return "Sample '\(uid)' must be in the Trash before permanent deletion."
        case let .pendingOperations(count):
            return "\(count) unfinished asset operation(s) must be recovered before this action."
        case let .deletionPlanRequired(uid):
            return "Sample '\(uid)' still has registered assets. Permanent deletion must go through the asset deletion plan."
        case let .lastDatasetDeletionRejected(datasetID, sourceID):
            return "Dataset '\(datasetID)' is the only standardized dataset for source '\(sourceID)'. Delete the measurement (source) instead."
        case let .assetInUse(assetID, dependentCount, dependentKinds):
            let kinds = dependentKinds.sorted().joined(separator: ", ")
            return "Cannot delete '\(assetID)' because \(dependentCount) active item(s) still depend on it (\(kinds))."
        case let .cleanupFailed(reason):
            return "Asset cleanup stopped and can be retried: \(reason)"
        case let .operationRequestMismatch(id):
            return "Operation '\(id)' was already used for a different request."
        case let .plotRevisionMismatch(plotID, expected, current):
            return "Plot '\(plotID)' is at revision \(current), not the expected \(expected). It was changed or replaced elsewhere; nothing was written."
        case let .plotInputsChanged(plotID):
            return "The data behind plot '\(plotID)' changed since it was selected; nothing was written."
        case let .libraryContextChanged(reason):
            return "The Library changed or is no longer writable: \(reason). Nothing was written."
        case let .autoPlotCancelled(reason):
            return "Automatic plotting was cancelled: \(reason). Nothing was written."
        case .contextCorrectionRequiresDatasetRevision:
            return "Workflow, channels and measurement conditions cannot be filled in for a file that already has a standardized dataset. Use \"Correct scientific info\" on the dataset in the Library; nothing was changed."
        case .alreadyStandardizedWithDifferentMapping:
            return "This file already has a standardized dataset made with a different reader, mapping or context. To change it, use \"Correct scientific info\" on the dataset in the Library; the existing dataset was kept unchanged."
        case let .correctionRefused(code, detail):
            return "Correction refused (\(code)): \(detail). The existing dataset and its information were kept unchanged."
        case .standardizationSuperseded:
            return "This file was meanwhile standardized with different information, so this older task can no longer be completed. Check the dataset in the Library (use \"Correct scientific info\" if needed); nothing was changed."
        case let .databaseUpgradeRequired(version):
            return "This Library uses asset schema version \(version) and must be upgraded by a writable SpinLab instance first. Nothing was written."
        case let .contextConflict(reason):
            return "Measurement context conflict: \(reason). Confirmed values are never overwritten."
        case let .sourceUnavailable(reason):
            return "The stored copy of the original file is not available: \(reason)"
        }
    }
}

enum SQLValue: Equatable, Sendable {
    case text(String)
    case int(Int64)
    case null

    static func optionalText(_ value: String?) -> SQLValue {
        value.map { .text($0) } ?? .null
    }

    static func optionalInt(_ value: Int64?) -> SQLValue {
        value.map { .int($0) } ?? .null
    }
}

struct SQLRow: Sendable {
    let values: [String: SQLValue]

    func string(_ column: String) -> String? {
        if case let .text(value)? = values[column] { return value }
        return nil
    }

    func int(_ column: String) -> Int64? {
        if case let .int(value)? = values[column] { return value }
        return nil
    }
}

/// Thin wrapper over the system SQLite3 library. One connection per instance; callers never
/// share an instance across threads.
final class LibraryAssetDatabase {
    static let schemaVersion = "6"
    static let schema5Version = "5"
    static let schema4Version = "4"
    static let schema3Version = "3"
    static let schema2Version = "2"
    static let requiredTables = ["schema_meta", "assets", "sample_asset_links", "asset_dependencies", "asset_operations"]
    /// Tables added by schema 3 (WP1/WP2); required once the version row says 3.
    static let schema3Tables = ["source_context", "standardization_outcome", "context_amendment", "coordinator_followup"]
    /// Columns added to `standardization_outcome` by schema 4 (Task 11 P2a).
    static let schema4OutcomeColumns = ["mapping_id", "mapping_hash", "context_digest", "device_scope"]
    /// Column added to `asset_dependencies` by schema 5 (Task 11 P5a): which run of a Source's rows a Dataset is.
    static let schema5DependencyColumns = ["slice_key"]
    /// Table added by schema 6 (#263): photo Attachments and their one owning Sample.
    static let schema6Tables = ["sample_attachments"]

    let url: URL
    private var handle: OpaquePointer?

    static func databaseURL(rootURL: URL) -> URL {
        rootURL.appending(path: "_spinlab/library.sqlite", directoryHint: .notDirectory)
    }

    private init(url: URL, create: Bool, useWAL: Bool) throws {
        self.url = url
        var flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if create { flags |= SQLITE_OPEN_CREATE }
        var opened: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &opened, flags, nil)
        guard code == SQLITE_OK, let opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed (\(code))"
            if let opened { sqlite3_close(opened) }
            throw LibraryAssetError.databaseCorrupt("cannot open database: \(message)")
        }
        handle = opened
        sqlite3_busy_timeout(opened, 5000)
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA synchronous = FULL;")
        if useWAL {
            _ = try query("PRAGMA journal_mode = WAL;")
        }
    }

    deinit {
        if let handle { sqlite3_close(handle) }
    }

    // MARK: - Opening and the K13 matrix

    /// Opens (and, when `createIfMissing`, initializes) the asset database of a V2 library.
    /// Returns nil only when the asset library has never been enabled and creation was not asked for.
    ///
    /// `upgrade` is the single writable-open-and-upgrade entry: only mutating service entry points
    /// pass `true`. With `false`, a schema 2 database is refused with `databaseUpgradeRequired`.
    static func open(
        rootURL: URL, createIfMissing: Bool, upgrade: Bool = false, fileManager: FileManager = .default
    ) throws -> LibraryAssetDatabase? {
        let dbURL = databaseURL(rootURL: rootURL)
        if !fileManager.fileExists(atPath: dbURL.path) {
            if try storageHasEntries(rootURL: rootURL, fileManager: fileManager) {
                throw LibraryAssetError.databaseRelationsLost
            }
            guard createIfMissing else { return nil }
            try initialize(at: dbURL, fileManager: fileManager)
        }
        let database = try LibraryAssetDatabase(url: dbURL, create: false, useWAL: true)
        try database.validate(upgrade: upgrade, lease: dbURL)
        return database
    }

    /// Opens (creating) a bare connection without schema validation. Tests use it to build
    /// historical-schema fixtures and to inject faults; no product code calls it.
    static func openForTesting(at url: URL) throws -> LibraryAssetDatabase {
        try LibraryAssetDatabase(url: url, create: true, useWAL: false)
    }

    private static func storageHasEntries(rootURL: URL, fileManager: FileManager) throws -> Bool {
        let storageURL = rootURL.appending(path: "storage", directoryHint: .isDirectory)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: storageURL.path, isDirectory: &isDirectory) else { return false }
        guard isDirectory.boolValue else {
            throw LibraryAssetError.databaseCorrupt("'storage' is not a directory")
        }
        let entries: [String]
        do {
            entries = try fileManager.contentsOfDirectory(atPath: storageURL.path)
        } catch {
            throw LibraryAssetError.databaseCorrupt("'storage/' cannot be read: \(error.localizedDescription)")
        }
        return entries.contains { $0 != ".DS_Store" }
    }

    /// Builds the schema in a side file and renames it into place, so a crash can never leave a
    /// half-initialized `library.sqlite` that later looks like corruption.
    private static func initialize(at dbURL: URL, fileManager: FileManager) throws {
        try LibraryWriteLease.shared.ensureWritable(dbURL)
        try fileManager.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tempURL = dbURL.deletingLastPathComponent()
            .appending(path: ".library.sqlite.init-\(UUID().uuidString)", directoryHint: .notDirectory)
        defer { try? fileManager.removeItem(at: tempURL) }
        do {
            let database = try LibraryAssetDatabase(url: tempURL, create: true, useWAL: false)
            try database.transaction {
                for statement in schemaStatements + schema3Statements + schema4Statements + schema5Statements + schema6Statements {
                    try database.execute(statement)
                }
                try database.execute(
                    "INSERT INTO schema_meta(key, value) VALUES ('schema_version', ?), ('layout_version', '2');",
                    [.text(schemaVersion)]
                )
            }
        }
        try fileManager.moveItem(at: tempURL, to: dbURL)
    }

    private func validate(upgrade: Bool, lease dbURL: URL) throws {
        let check: [SQLRow]
        do {
            check = try query("PRAGMA quick_check;")
        } catch {
            throw LibraryAssetError.databaseCorrupt("quick_check failed: \(error.localizedDescription)")
        }
        guard check.count == 1, case let .text(result)? = check.first?.values.values.first, result == "ok" else {
            throw LibraryAssetError.databaseCorrupt("quick_check did not return ok")
        }
        let tables = Set(try query("SELECT name FROM sqlite_master WHERE type = 'table';").compactMap { $0.string("name") })
        let missing = Self.requiredTables.filter { !tables.contains($0) }
        guard missing.isEmpty else {
            throw LibraryAssetError.databaseCorrupt("missing tables: \(missing.joined(separator: ", "))")
        }
        let version = try query("SELECT value FROM schema_meta WHERE key = 'schema_version';").first?.string("value")
        guard let version else {
            throw LibraryAssetError.databaseCorrupt("schema_version is missing")
        }
        let older = [Self.schema2Version, Self.schema3Version, Self.schema4Version, Self.schema5Version]
        if let step = older.firstIndex(of: version) {
            guard upgrade else { throw LibraryAssetError.databaseUpgradeRequired(version) }
            // Each step is its own transaction: a failure leaves the last complete version.
            if step <= 0 { try upgradeFromVersion2(lease: dbURL) }
            if step <= 1 { try upgradeFromVersion3(lease: dbURL) }
            if step <= 2 { try upgradeFromVersion4(lease: dbURL) }
            try upgradeFromVersion5(lease: dbURL)
            return
        }
        guard version == Self.schemaVersion else {
            throw LibraryAssetError.databaseUnknownVersion(version)
        }
        let missingV3 = Self.schema3Tables.filter { !tables.contains($0) }
        guard missingV3.isEmpty else {
            throw LibraryAssetError.databaseCorrupt("missing tables: \(missingV3.joined(separator: ", "))")
        }
        let outcomeColumns = Set(try query("PRAGMA table_info(standardization_outcome);").compactMap { $0.string("name") })
        let missingColumns = Self.schema4OutcomeColumns.filter { !outcomeColumns.contains($0) }
        guard missingColumns.isEmpty else {
            throw LibraryAssetError.databaseCorrupt("missing columns: \(missingColumns.joined(separator: ", "))")
        }
        let dependencyColumns = Set(try query("PRAGMA table_info(asset_dependencies);").compactMap { $0.string("name") })
        let missingDependencyColumns = Self.schema5DependencyColumns.filter { !dependencyColumns.contains($0) }
        guard missingDependencyColumns.isEmpty else {
            throw LibraryAssetError.databaseCorrupt("missing columns: \(missingDependencyColumns.joined(separator: ", "))")
        }
        let missingV6 = Self.schema6Tables.filter { !tables.contains($0) }
        guard missingV6.isEmpty else {
            throw LibraryAssetError.databaseCorrupt("missing tables: \(missingV6.joined(separator: ", "))")
        }
    }

    /// Additive 2→3 upgrade in one transaction under the write lease (design §3.1). One way only:
    /// a SpinLab that predates schema 3 refuses the upgraded database.
    private func upgradeFromVersion2(lease dbURL: URL) throws {
        try LibraryWriteLease.shared.ensureWritable(dbURL)
        try transaction {
            for statement in Self.schema3Statements { try execute(statement) }
            try execute("UPDATE schema_meta SET value = ? WHERE key = 'schema_version';", [.text(Self.schema3Version)])
        }
    }

    /// Additive 3→4 upgrade: mapping identity of a Source's standardization. Existing rows keep NULL,
    /// which means "not mapped".
    private func upgradeFromVersion3(lease dbURL: URL) throws {
        try LibraryWriteLease.shared.ensureWritable(dbURL)
        try transaction {
            for statement in Self.schema4Statements { try execute(statement) }
            try execute("UPDATE schema_meta SET value = ? WHERE key = 'schema_version';", [.text(Self.schema4Version)])
        }
    }

    /// Additive 4→5 upgrade: the identity of the run of rows a Dataset is. Existing rows keep NULL,
    /// which means "the whole file".
    private func upgradeFromVersion4(lease dbURL: URL) throws {
        try LibraryWriteLease.shared.ensureWritable(dbURL)
        try transaction {
            for statement in Self.schema5Statements { try execute(statement) }
            try execute("UPDATE schema_meta SET value = ? WHERE key = 'schema_version';", [.text(Self.schema5Version)])
        }
    }

    /// Additive 5→6 upgrade: photo Attachments (#263). No existing row changes.
    private func upgradeFromVersion5(lease dbURL: URL) throws {
        try LibraryWriteLease.shared.ensureWritable(dbURL)
        try transaction {
            for statement in Self.schema6Statements { try execute(statement) }
            try execute("UPDATE schema_meta SET value = ? WHERE key = 'schema_version';", [.text(Self.schemaVersion)])
        }
    }

    /// The run of its Source's rows a Dataset is (`nil` = the whole file).
    /// The ready Datasets standardized from a Source.
    func readyDatasetIDs(ofSource sourceID: String) throws -> [String] {
        try query(
            """
            SELECT a.asset_id AS id FROM assets a JOIN asset_dependencies d ON d.consumer_asset_id = a.asset_id
            WHERE d.upstream_asset_id = ? AND d.dependency_kind = 'dataset_source' AND a.kind = 'dataset' AND a.status = 'ready';
            """,
            [.text(sourceID)]
        ).compactMap { $0.string("id") }
    }

    /// The channel of a per-channel Dataset; `nil` for any other Dataset.
    func channel(ofDataset datasetID: String) throws -> String? {
        ChannelDataset.channelID(sliceKey: try sliceKey(ofDataset: datasetID))
    }

    /// Moves a per-channel Dataset to the channel a correction confirmed.
    func setChannel(_ channelID: String, ofDataset datasetID: String) throws {
        let locator = String(decoding: try JSONEncoder().encode([channelID]), as: UTF8.self)
        try execute(
            "UPDATE asset_dependencies SET signal_locator = ?, slice_key = ? WHERE consumer_asset_id = ? AND dependency_kind = 'dataset_source';",
            [.text(locator), .text(ChannelDataset.sliceKey(channelID)), .text(datasetID)]
        )
    }

    func sliceKey(ofDataset datasetID: String) throws -> String? {
        try query(
            "SELECT slice_key FROM asset_dependencies WHERE consumer_asset_id = ? AND dependency_kind = 'dataset_source';",
            [.text(datasetID)]
        ).first?.string("slice_key")
    }

    /// An Attachment is an `assets` row of kind `attachment` (its bytes and hash) plus exactly one row here: the
    /// one Sample it belongs to and the photo's own facts. Ownership lives here, not in `sample_asset_links`,
    /// which stays Source-only, so no Measurement query can ever see a photo. `origin_operation_id` makes a
    /// phone upload land at most once, even after the photo was moved or trashed; after a permanent delete the
    /// committed `attachment_add` operation record (kept forever) still answers a late repeat.
    static let schema6Statements: [String] = [
        """
        CREATE TABLE sample_attachments (
            attachment_id       TEXT PRIMARY KEY REFERENCES assets(asset_id),
            sample_uid          TEXT NOT NULL,
            caption             TEXT,
            taken_at            TEXT,
            origin              TEXT NOT NULL CHECK (origin IN ('desktop', 'phone')),
            origin_operation_id TEXT,
            trashed_at          TEXT,
            added_at            TEXT NOT NULL,
            updated_at          TEXT NOT NULL
        );
        """,
        "CREATE INDEX idx_attachments_sample ON sample_attachments(sample_uid);",
        "CREATE UNIQUE INDEX idx_attachments_origin_op ON sample_attachments(origin_operation_id) WHERE origin_operation_id IS NOT NULL;",
        """
        CREATE TRIGGER trg_sample_attachments_kind
        BEFORE INSERT ON sample_attachments
        BEGIN
            SELECT RAISE(ABORT, 'only attachment assets can be sample attachments')
            WHERE NOT EXISTS (SELECT 1 FROM assets WHERE asset_id = NEW.attachment_id AND kind = 'attachment');
        END;
        """
    ]

    static let schema5Statements: [String] = [
        "ALTER TABLE asset_dependencies ADD COLUMN slice_key TEXT;"
    ]

    static let schema4Statements: [String] = [
        "ALTER TABLE standardization_outcome ADD COLUMN mapping_id TEXT;",
        "ALTER TABLE standardization_outcome ADD COLUMN mapping_hash TEXT;",
        "ALTER TABLE standardization_outcome ADD COLUMN context_digest TEXT;",
        "ALTER TABLE standardization_outcome ADD COLUMN device_scope TEXT CHECK (device_scope IN ('channelScoped', 'singleDevice'));"
    ]

    /// Tables introduced by schema 3. Source-scoped rows are removed in the deletion closure,
    /// before the `assets` row (the connection runs with `foreign_keys = ON`).
    static let schema3Statements: [String] = [
        // Effective channels belong to the Source–Sample relation; NULL = unconfirmed, never "all".
        "ALTER TABLE sample_asset_links ADD COLUMN effective_channels_json TEXT;",
        """
        CREATE TABLE source_context (
            source_id           TEXT PRIMARY KEY REFERENCES assets(asset_id),
            workflow_id         TEXT,
            workflow_origin     TEXT NOT NULL DEFAULT 'unknown' CHECK (workflow_origin IN ('rule', 'manual', 'fallback', 'unknown')),
            conditions_json     TEXT NOT NULL DEFAULT '{}',
            measured_at         TEXT,
            measured_at_origin  TEXT NOT NULL DEFAULT 'unknown' CHECK (measured_at_origin IN ('rule', 'manual', 'fallback', 'unknown')),
            source_mtime        TEXT,
            legacy_path         TEXT,
            interpretation_json TEXT NOT NULL DEFAULT '{}',
            recorded_at         TEXT NOT NULL
        );
        """,
        """
        CREATE TABLE standardization_outcome (
            source_id    TEXT PRIMARY KEY REFERENCES assets(asset_id),
            adapter_id   TEXT,
            state        TEXT NOT NULL CHECK (state IN ('standardized', 'not_standardized')),
            code         TEXT,
            detail       TEXT,
            attempted_at TEXT NOT NULL
        );
        """,
        """
        CREATE TABLE context_amendment (
            id           INTEGER PRIMARY KEY AUTOINCREMENT,
            source_id    TEXT NOT NULL REFERENCES assets(asset_id),
            operation_id TEXT NOT NULL UNIQUE,
            request_hash TEXT NOT NULL,
            changes_json TEXT NOT NULL,
            recorded_at  TEXT NOT NULL
        );
        """,
        "CREATE INDEX idx_context_amendment_source ON context_amendment(source_id);",
        """
        CREATE TABLE coordinator_followup (
            standardize_operation_id TEXT PRIMARY KEY,
            source_id    TEXT NOT NULL REFERENCES assets(asset_id),
            kind         TEXT NOT NULL,
            request_json TEXT NOT NULL,
            state        TEXT NOT NULL DEFAULT 'pending' CHECK (state IN ('pending', 'done', 'failed'))
        );
        """,
        "CREATE INDEX idx_followup_source ON coordinator_followup(source_id);"
    ]

    static let schemaStatements: [String] = [
        """
        CREATE TABLE schema_meta (
            key   TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """,
        """
        CREATE TABLE assets (
            asset_id          TEXT PRIMARY KEY,
            kind              TEXT NOT NULL,
            format            TEXT NOT NULL,
            status            TEXT NOT NULL,
            storage_rel_path  TEXT NOT NULL,
            current_revision  INTEGER NOT NULL DEFAULT 1,
            sha256            TEXT,
            byte_size         INTEGER,
            original_filename TEXT,
            live_state        TEXT,
            error_message     TEXT,
            files_json        TEXT NOT NULL DEFAULT '[]',
            created_at        TEXT NOT NULL,
            updated_at        TEXT NOT NULL
        );
        """,
        "CREATE INDEX idx_assets_sha256 ON assets(sha256) WHERE sha256 IS NOT NULL;",
        "CREATE INDEX idx_assets_status ON assets(status);",
        """
        CREATE TABLE sample_asset_links (
            asset_id         TEXT PRIMARY KEY REFERENCES assets(asset_id),
            sample_uid       TEXT NOT NULL,
            ownership_status TEXT NOT NULL DEFAULT 'active' CHECK (ownership_status IN ('active', 'historical')),
            linked_at        TEXT NOT NULL
        );
        """,
        "CREATE INDEX idx_links_sample ON sample_asset_links(sample_uid, ownership_status);",
        """
        CREATE TRIGGER trg_sample_asset_links_source_only
        BEFORE INSERT ON sample_asset_links
        BEGIN
            SELECT RAISE(ABORT, 'only source assets can have sample ownership')
            WHERE NOT EXISTS (SELECT 1 FROM assets WHERE asset_id = NEW.asset_id AND kind = 'source');
        END;
        """,
        """
        CREATE TABLE asset_dependencies (
            consumer_asset_id TEXT NOT NULL REFERENCES assets(asset_id),
            upstream_asset_id TEXT NOT NULL REFERENCES assets(asset_id),
            dependency_kind   TEXT NOT NULL CHECK (dependency_kind IN ('dataset_source', 'live_input', 'snapshot_input')),
            signal_locator    TEXT,
            PRIMARY KEY (consumer_asset_id, upstream_asset_id, dependency_kind)
        );
        """,
        "CREATE UNIQUE INDEX idx_deps_dataset_source ON asset_dependencies(consumer_asset_id) WHERE dependency_kind = 'dataset_source';",
        "CREATE INDEX idx_deps_upstream ON asset_dependencies(upstream_asset_id);",
        """
        CREATE TRIGGER trg_asset_dependencies_dataset_source
        BEFORE INSERT ON asset_dependencies
        WHEN NEW.dependency_kind = 'dataset_source'
        BEGIN
            SELECT RAISE(ABORT, 'dataset_source requires dataset consumer and source upstream')
            WHERE NOT EXISTS (SELECT 1 FROM assets WHERE asset_id = NEW.consumer_asset_id AND kind = 'dataset')
               OR NOT EXISTS (SELECT 1 FROM assets WHERE asset_id = NEW.upstream_asset_id AND kind = 'source');
        END;
        """,
        """
        CREATE TRIGGER trg_asset_dependencies_derived_dataset
        BEFORE INSERT ON asset_dependencies
        WHEN NEW.dependency_kind IN ('live_input', 'snapshot_input')
        BEGIN
            SELECT RAISE(ABORT, 'derived asset inputs must be dataset assets')
            WHERE NOT EXISTS (SELECT 1 FROM assets WHERE asset_id = NEW.upstream_asset_id AND kind = 'dataset');
        END;
        """,
        """
        CREATE TABLE asset_operations (
            operation_id TEXT PRIMARY KEY,
            op_type      TEXT NOT NULL,
            state        TEXT NOT NULL,
            payload_json TEXT NOT NULL,
            created_at   TEXT NOT NULL,
            updated_at   TEXT NOT NULL
        );
        """
    ]

    // MARK: - Statements

    var lastErrorMessage: String {
        handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no connection"
    }

    @discardableResult
    func execute(_ sql: String, _ params: [SQLValue] = []) throws -> Int {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_ROW { continue }
            if code == SQLITE_DONE { break }
            throw LibraryAssetError.sqlite("\(lastErrorMessage) [\(sql.prefix(60))]")
        }
        return Int(sqlite3_changes(handle))
    }

    func query(_ sql: String, _ params: [SQLValue] = []) throws -> [SQLRow] {
        let statement = try prepare(sql, params)
        defer { sqlite3_finalize(statement) }
        var rows: [SQLRow] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else {
                throw LibraryAssetError.sqlite("\(lastErrorMessage) [\(sql.prefix(60))]")
            }
            var values: [String: SQLValue] = [:]
            for index in 0..<sqlite3_column_count(statement) {
                let name = String(cString: sqlite3_column_name(statement, index))
                switch sqlite3_column_type(statement, index) {
                case SQLITE_INTEGER:
                    values[name] = .int(sqlite3_column_int64(statement, index))
                case SQLITE_NULL:
                    values[name] = .null
                default:
                    if let text = sqlite3_column_text(statement, index) {
                        values[name] = .text(String(cString: text))
                    } else {
                        values[name] = .null
                    }
                }
            }
            rows.append(SQLRow(values: values))
        }
        return rows
    }

    /// Runs `body` inside `BEGIN IMMEDIATE ... COMMIT`; any thrown error rolls back.
    @discardableResult
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execute("COMMIT;")
            return result
        } catch {
            _ = try? execute("ROLLBACK;")
            throw error
        }
    }

    private func prepare(_ sql: String, _ params: [SQLValue]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw LibraryAssetError.sqlite("\(lastErrorMessage) [\(sql.prefix(60))]")
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, param) in params.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch param {
            case let .text(value): code = sqlite3_bind_text(statement, index, value, -1, transient)
            case let .int(value): code = sqlite3_bind_int64(statement, index, value)
            case .null: code = sqlite3_bind_null(statement, index)
            }
            guard code == SQLITE_OK else {
                sqlite3_finalize(statement)
                throw LibraryAssetError.sqlite(lastErrorMessage)
            }
        }
        return statement
    }
}
