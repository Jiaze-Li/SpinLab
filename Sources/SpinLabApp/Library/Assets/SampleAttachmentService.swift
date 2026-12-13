import Foundation
import SpinLabCore

// MARK: - Sample Attachments (#263): photos that belong to one Sample
//
// An Attachment is an auxiliary record, not a Measurement: it is never parsed, never enters the Workbench
// and never produces a Result. It is an `assets` row of kind `attachment` (bytes, size, SHA-256, original
// file name) plus one `sample_attachments` row that holds its single owning Sample, an optional caption and
// its Trash state. Desktop import and phone pickup both go through `addAttachment`, so there is exactly one
// formal write path. The original bytes are stored as chosen and never rewritten.
//
// Adding follows the Plot publish template: operation record and invisible staging row first, file written
// and verified, then one transaction that re-checks the Sample and makes the Attachment visible. A crash at
// any point is rolled back by `recoverPending` the next time the Library is used.

/// What the Library shows of one photo. Its bytes, hash and storage place stay behind the service.
struct SampleAttachment: Equatable, Sendable, Identifiable {
    let id: String
    let sampleUID: String
    let originalFilename: String
    let byteSize: Int64
    let caption: String?
    let origin: String
    let addedAt: String
    let trashedAt: String?

    var isTrashed: Bool { trashedAt != nil }
}

/// What a caller hands over to add one photo.
struct SampleAttachmentRequest: Equatable, Sendable {
    var sampleUID: String
    var data: Data
    var originalFilename: String
    var caption: String?
    var takenAt: String?
    /// The phone operation this photo came from (nil = chosen on this Mac); a second delivery of it adds nothing.
    var originOperationID: String?

    var origin: String { originOperationID == nil ? "desktop" : "phone" }
}

/// A change to a photo that never touches its bytes.
enum SampleAttachmentChange: Equatable, Sendable {
    case caption(String?)
    case trash
    case restore
    case move(toSampleUID: String)
}

enum SampleAttachmentAddOutcome: Equatable, Sendable {
    case added(SampleAttachment)
    /// The same operation already added this photo. `attachment` is nil when it was since permanently deleted;
    /// it is never brought back.
    case alreadyAdded(attachmentID: String, attachment: SampleAttachment?)
}

/// Photo formats accepted in v1, recognised from the bytes themselves (the file name is not trusted).
enum AttachmentMediaType {
    static let maxBytes = 50 * 1024 * 1024

    /// The stored file's extension (`jpg`, `png` or `heic`), or nil when the bytes are none of these.
    static func detect(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes.count >= 8, Array(bytes[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
            return "png"
        }
        if bytes.count >= 12, Array(bytes[4..<8]) == [0x66, 0x74, 0x79, 0x70] { // "ftyp"
            let brand = String(decoding: bytes[8..<12], as: UTF8.self)
            if ["heic", "heix", "hevc", "heim", "heis", "mif1", "msf1"].contains(brand) {
                return "heic"
            }
        }
        return nil
    }
}

/// The one formal write path for photos. Composes `LibraryAssetService`'s storage helpers (operation records,
/// verified file writes, the commit lock and recovery) instead of growing that type.
struct SampleAttachmentService: Sendable {
    static let attachmentFormat = "photo_v1"
    static let addOperationType = "attachment_add"

    let assets: LibraryAssetService

    private var fileManager: FileManager { assets.fileManager }

    struct AttachmentAddOpPayload: Codable {
        var attachmentID: String
        var sampleUID: String
        var relPath: String
        var file: AssetFileEntry
        var requestHash: String
        var originOperationID: String?
        var result: String?
    }

    // MARK: Add

    func add(
        _ request: SampleAttachmentRequest, operationID: String, rootURL: URL
    ) throws -> SampleAttachmentAddOutcome {
        try assets.requireV2(rootURL)
        try assets.requireWritable(rootURL)
        try assets.validateOperationID(operationID)
        guard !request.data.isEmpty else { throw LibraryAssetError.invalidPayload("the photo file is empty") }
        guard request.data.count <= AttachmentMediaType.maxBytes else {
            throw LibraryAssetError.invalidPayload(
                "the photo is \(request.data.count / (1024 * 1024)) MB; at most \(AttachmentMediaType.maxBytes / (1024 * 1024)) MB is accepted"
            )
        }
        guard let ext = AttachmentMediaType.detect(request.data) else {
            throw LibraryAssetError.invalidPayload("'\(request.originalFilename)' is not a JPEG, PNG or HEIC photo")
        }
        let caption = Self.normalizedCaption(request.caption)
        let originalName = Self.displayFileName(request.originalFilename, fallbackExtension: ext)

        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: true, upgrade: true, fileManager: fileManager) else {
            throw LibraryAssetError.v2Required
        }
        _ = try assets.recoverPending(db: db, rootURL: rootURL)

        let fileName = "photo.\(ext)"
        let entry = AssetFileEntry.make(StandardizedFile(name: fileName, data: request.data))
        let hash = AssetHashing.sha256Hex(Data([
            request.sampleUID, entry.sha256, String(entry.size), originalName, caption ?? "", request.takenAt ?? "",
            request.origin, request.originOperationID ?? ""
        ].joined(separator: "\u{1F}").utf8))

        if let existing = try assets.operation(db, id: operationID) {
            guard existing.type == Self.addOperationType else { throw LibraryAssetError.operationKindMismatch(operationID) }
            if existing.state == "committed" {
                let done = try assets.decodeJSON(AttachmentAddOpPayload.self, existing.payload)
                guard done.requestHash == hash else { throw LibraryAssetError.operationRequestMismatch(operationID) }
                return .alreadyAdded(attachmentID: done.attachmentID, attachment: try verifiedAttachment(db, id: done.attachmentID, rootURL: rootURL))
            }
        }
        if let origin = request.originOperationID,
           let row = try db.query(
               "SELECT attachment_id FROM sample_attachments WHERE origin_operation_id = ?;", [.text(origin)]
           ).first?.string("attachment_id") {
            return .alreadyAdded(attachmentID: row, attachment: try verifiedAttachment(db, id: row, rootURL: rootURL))
        }

        let attachmentID = "att_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let relPath = "storage/\(attachmentID)/rev_1"
        var payload = AttachmentAddOpPayload(
            attachmentID: attachmentID, sampleUID: request.sampleUID, relPath: relPath, file: entry,
            requestHash: hash, originOperationID: request.originOperationID, result: nil
        )

        try db.transaction {
            try db.execute("DELETE FROM asset_operations WHERE operation_id = ? AND state = 'aborted';", [.text(operationID)])
            try assets.validateSample(request.sampleUID, rootURL: rootURL)
            let now = LibraryAssetService.timestamp()
            try assets.insertAsset(
                db, id: attachmentID, kind: "attachment", format: Self.attachmentFormat, status: "staging",
                relPath: relPath, revision: 1, sha256: entry.sha256, byteSize: Int64(entry.size),
                originalFilename: originalName, files: [entry], now: now
            )
            try assets.insertOperation(db, id: operationID, type: Self.addOperationType, state: "pending", payload: try assets.encodeJSON(payload))
        }

        do {
            try assets.writeFiles([StandardizedFile(name: fileName, data: request.data)], toRelativeDirectory: relPath, rootURL: rootURL)
            try assets.verifyFiles([entry], relativeDirectory: relPath, rootURL: rootURL)
        } catch {
            try? abortAdd(db: db, operationID: operationID, payload: payload, rootURL: rootURL)
            throw error
        }
        try assets.fault(.attachmentAfterStaging)

        do {
            try db.transaction {
                // The Sample may have been trashed while the file was written.
                try assets.validateSample(request.sampleUID, rootURL: rootURL)
                let now = LibraryAssetService.timestamp()
                let changed = try db.execute(
                    "UPDATE assets SET status = 'ready', updated_at = ? WHERE asset_id = ? AND status = 'staging';",
                    [.text(now), .text(attachmentID)]
                )
                guard changed == 1 else { throw LibraryAssetError.assetNotReady(attachmentID) }
                try db.execute(
                    """
                    INSERT INTO sample_attachments(attachment_id, sample_uid, caption, taken_at, origin, origin_operation_id,
                                                   trashed_at, added_at, updated_at)
                    VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?);
                    """,
                    [
                        .text(attachmentID), .text(request.sampleUID), .optionalText(caption), .optionalText(request.takenAt),
                        .text(request.origin), .optionalText(request.originOperationID), .text(now), .text(now)
                    ]
                )
                payload.result = attachmentID
                try assets.updateOperation(db, id: operationID, state: "committed", payload: try assets.encodeJSON(payload))
            }
        } catch {
            try? abortAdd(db: db, operationID: operationID, payload: payload, rootURL: rootURL)
            throw error
        }
        try assets.fault(.attachmentAfterCommit)
        guard let added = try attachmentRow(db, id: attachmentID) else { throw LibraryAssetError.assetNotFound(attachmentID) }
        return .added(added)
    }

    func abortAdd(db: LibraryAssetDatabase, operationID: String, payload: AttachmentAddOpPayload, rootURL: URL) throws {
        var report = AssetRecoveryReport()
        try assets.removeRegisteredFiles(
            rootURL: rootURL, relativeDirectory: payload.relPath, names: [payload.file.name], removeWriterTemps: true,
            emptyDirectoryCandidates: [payload.relPath, "storage/\(payload.attachmentID)"], report: &report
        )
        try db.transaction {
            try db.execute("DELETE FROM assets WHERE asset_id = ? AND status = 'staging';", [.text(payload.attachmentID)])
            try assets.updateOperation(db, id: operationID, state: "aborted", payload: try assets.encodeJSON(payload))
        }
        assets.lastRecoveryReport.unknownResidue.append(contentsOf: report.unknownResidue)
    }

    /// Recovery entry point for a pending `attachment_add` found by `LibraryAssetService.recoverPending`.
    func abortAdd(db: LibraryAssetDatabase, operationID: String, payloadText: String, rootURL: URL) throws {
        try abortAdd(db: db, operationID: operationID, payload: assets.decodeJSON(AttachmentAddOpPayload.self, payloadText), rootURL: rootURL)
    }

    // MARK: Deletion support (used by LibraryAssetService's deletion plans)

    struct OwnerRow {
        let id: String
        let sampleUID: String
        let trashed: Bool
        /// Part of a deletion plan's fingerprint: a photo trashed, restored or moved after planning changes it.
        var fingerprintLine: String { "T|\(id)|\(sampleUID)|\(trashed ? "trashed" : "active")" }
    }

    static func ownerRows(_ db: LibraryAssetDatabase) throws -> [OwnerRow] {
        try db.query("SELECT attachment_id, sample_uid, trashed_at FROM sample_attachments;").compactMap { row in
            guard let id = row.string("attachment_id"), let uid = row.string("sample_uid") else { return nil }
            return OwnerRow(id: id, sampleUID: uid, trashed: row.string("trashed_at") != nil)
        }
    }

    /// A photo is deleted permanently on its own only from the photo Trash.
    static func requireTrashedPhoto(_ id: String, record: AssetRecord, db: LibraryAssetDatabase) throws {
        guard record.kind == "attachment", record.status == "ready" else {
            throw LibraryAssetError.invalidPayload("expected a photo '\(id)'")
        }
        guard try ownerRows(db).first(where: { $0.id == id })?.trashed == true else {
            throw LibraryAssetError.invalidPayload("a photo must be in the Trash before it is permanently deleted")
        }
    }

    // MARK: Reading

    /// The Sample's photos, oldest first. Trashed ones only when asked for.
    func list(sampleUID: String, includeTrashed: Bool = false, rootURL: URL) throws -> [SampleAttachment] {
        try assets.requireV2(rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try openForAttachmentRead(rootURL: rootURL) else { return [] }
        let trashFilter = includeTrashed ? "" : " AND t.trashed_at IS NULL"
        return try db.query(
            Self.attachmentSelect + " WHERE t.sample_uid = ? AND a.status = 'ready'\(trashFilter) ORDER BY t.added_at, t.attachment_id;",
            [.text(sampleUID)]
        ).map(Self.attachment(from:))
    }

    /// The photo already filed for a phone operation, if any, so a repeated pickup does not download it again.
    func addedAttachmentID(originOperationID: String, rootURL: URL) throws -> String? {
        try assets.requireV2(rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try openForAttachmentRead(rootURL: rootURL),
              let id = try db.query(
                  "SELECT attachment_id FROM sample_attachments WHERE origin_operation_id = ?;", [.text(originOperationID)]
              ).first?.string("attachment_id") else { return nil }
        // Only a photo whose file is still intact counts as filed, so the cloud keeps its copy otherwise.
        _ = try verifiedAttachment(db, id: id, rootURL: rootURL)
        return id
    }

    /// The original bytes, verified against the registered size and hash.
    func readData(attachmentID: String, rootURL: URL) throws -> Data {
        try assets.requireV2(rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try openForAttachmentRead(rootURL: rootURL),
              let record = try assets.assetRecord(db, id: attachmentID), record.kind == "attachment" else {
            throw LibraryAssetError.assetNotFound(attachmentID)
        }
        guard record.status == "ready", let entry = record.files.first else { throw LibraryAssetError.assetNotReady(attachmentID) }
        let url = try assets.storageURL(rootURL: rootURL, relativePath: record.storageRelPath + "/" + entry.name)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw LibraryAssetError.datasetCorrupt("the photo file of '\(attachmentID)' is missing or unreadable: \(error.localizedDescription)")
        }
        guard data.count == entry.size, AssetHashing.sha256Hex(data) == entry.sha256 else {
            throw LibraryAssetError.datasetCorrupt("the photo file of '\(attachmentID)' failed size/hash verification")
        }
        return data
    }

    /// Where the verified original lives, for opening it in another app. Never write to it.
    func fileURL(attachmentID: String, rootURL: URL) throws -> URL {
        _ = try readData(attachmentID: attachmentID, rootURL: rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try openForAttachmentRead(rootURL: rootURL), let record = try assets.assetRecord(db, id: attachmentID),
              let entry = record.files.first else { throw LibraryAssetError.assetNotFound(attachmentID) }
        return try assets.storageURL(rootURL: rootURL, relativePath: record.storageRelPath + "/" + entry.name)
    }

    // MARK: Changes that never touch the bytes

    func setCaption(attachmentID: String, caption: String?, rootURL: URL) throws {
        try change(attachmentID: attachmentID, rootURL: rootURL) { db, row, now in
            try db.execute(
                "UPDATE sample_attachments SET caption = ?, updated_at = ? WHERE attachment_id = ?;",
                [.optionalText(Self.normalizedCaption(caption)), .text(now), .text(row.id)]
            )
        }
    }

    func trash(attachmentID: String, rootURL: URL) throws {
        try change(attachmentID: attachmentID, rootURL: rootURL) { db, row, now in
            guard !row.isTrashed else { return }
            try db.execute(
                "UPDATE sample_attachments SET trashed_at = ?, updated_at = ? WHERE attachment_id = ?;",
                [.text(now), .text(now), .text(row.id)]
            )
        }
    }

    func restore(attachmentID: String, rootURL: URL) throws {
        try change(attachmentID: attachmentID, rootURL: rootURL) { db, row, now in
            guard row.isTrashed else { return }
            try assets.validateSample(row.sampleUID, rootURL: rootURL)
            try db.execute(
                "UPDATE sample_attachments SET trashed_at = NULL, updated_at = ? WHERE attachment_id = ?;",
                [.text(now), .text(row.id)]
            )
        }
    }

    /// Corrects which Sample a photo belongs to, inside the same Library. The photo keeps its ID, bytes and
    /// storage place; the old relation ends and the new one starts in one transaction.
    func move(attachmentID: String, toSampleUID target: String, rootURL: URL) throws {
        try change(attachmentID: attachmentID, rootURL: rootURL) { db, row, now in
            guard row.sampleUID != target else { return }
            guard !row.isTrashed else {
                throw LibraryAssetError.invalidPayload("restore the photo before moving it to another Sample")
            }
            try assets.validateSample(target, rootURL: rootURL)
            try db.execute(
                "UPDATE sample_attachments SET sample_uid = ?, updated_at = ? WHERE attachment_id = ?;",
                [.text(target), .text(now), .text(row.id)]
            )
        }
    }

    private func change(
        attachmentID: String, rootURL: URL,
        _ body: (LibraryAssetDatabase, SampleAttachment, String) throws -> Void
    ) throws {
        try assets.requireV2(rootURL)
        try assets.requireWritable(rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, upgrade: true, fileManager: fileManager) else {
            throw LibraryAssetError.assetNotFound(attachmentID)
        }
        _ = try assets.recoverPending(db: db, rootURL: rootURL)
        try db.transaction {
            guard let row = try attachmentRow(db, id: attachmentID) else { throw LibraryAssetError.assetNotFound(attachmentID) }
            try body(db, row, LibraryAssetService.timestamp())
        }
    }

    // MARK: Internals

    /// Reading never upgrades: a schema 5 database simply has no photos yet.
    private func openForAttachmentRead(rootURL: URL) throws -> LibraryAssetDatabase? {
        do {
            return try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager)
        } catch LibraryAssetError.databaseUpgradeRequired {
            return nil
        }
    }

    /// A repeat of an earlier add answers "already added" only after re-checking the stored bytes, so a
    /// retry (including a phone pickup after a crash) never reports a photo whose file is gone or changed.
    func verifiedAttachment(_ db: LibraryAssetDatabase, id: String, rootURL: URL) throws -> SampleAttachment? {
        // A permanently deleted photo has no record left: the repeat is answered, the photo stays gone.
        guard let record = try assets.assetRecord(db, id: id) else { return nil }
        guard record.kind == "attachment" else { throw LibraryAssetError.assetNotFound(id) }
        do {
            try assets.verifyFiles(record.files, relativeDirectory: record.storageRelPath, rootURL: rootURL)
        } catch {
            throw LibraryAssetError.datasetCorrupt("the photo file of '\(id)' is missing or changed: \(error.localizedDescription)")
        }
        return try attachmentRow(db, id: id)
    }

    func attachmentRow(_ db: LibraryAssetDatabase, id: String) throws -> SampleAttachment? {
        try db.query(Self.attachmentSelect + " WHERE t.attachment_id = ? AND a.status IN ('ready', 'deleting');", [.text(id)])
            .first.map(Self.attachment(from:))
    }

    static let attachmentSelect = """
        SELECT t.attachment_id, t.sample_uid, t.caption, t.origin, t.trashed_at, t.added_at, a.original_filename, a.byte_size
        FROM sample_attachments t JOIN assets a ON a.asset_id = t.attachment_id
        """

    static func attachment(from row: SQLRow) -> SampleAttachment {
        SampleAttachment(
            id: row.string("attachment_id") ?? "",
            sampleUID: row.string("sample_uid") ?? "",
            originalFilename: row.string("original_filename") ?? "photo",
            byteSize: row.int("byte_size") ?? 0,
            caption: row.string("caption"),
            origin: row.string("origin") ?? "desktop",
            addedAt: row.string("added_at") ?? "",
            trashedAt: row.string("trashed_at")
        )
    }

    static func normalizedCaption(_ caption: String?) -> String? {
        guard let trimmed = caption?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(2000))
    }

    /// The name shown to people. It is only a label: the stored file is always `photo.<ext>`.
    static func displayFileName(_ name: String, fallbackExtension: String) -> String {
        let last = (name as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        return cleaned.isEmpty ? "photo.\(fallbackExtension)" : String(cleaned.prefix(180))
    }
}
