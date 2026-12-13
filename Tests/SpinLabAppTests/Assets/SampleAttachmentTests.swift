import Foundation
import Testing
@testable import SpinLabApp

/// #263: photos that belong to one Sample. One formal write path (`addAttachment`), idempotent per operation,
/// never visible to Measurement queries, and removed together with their Sample.
@Suite("Sample Attachments: add, idempotency, trash, move, delete, recovery (#263)")
struct SampleAttachmentTests {
    typealias T = AssetTestSupport

    private func P(_ s: T.Scenario) -> SampleAttachmentService { SampleAttachmentService(assets: s.service) }

    static func jpeg(_ seed: UInt8 = 1, size: Int = 64) -> Data {
        var bytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0]
        bytes += (0..<max(0, size - 6)).map { UInt8(truncatingIfNeeded: Int($0) &* 31 &+ Int(seed)) }
        bytes += [0xFF, 0xD9]
        return Data(bytes)
    }

    static func heic() -> Data {
        Data([0x00, 0x00, 0x00, 0x18] + Array("ftypheic".utf8) + [0x00, 0x00, 0x00, 0x00] + Array("mif1heic".utf8))
    }

    private func request(
        _ s: T.Scenario, uid: String? = nil, data: Data = jpeg(), name: String = "IMG_0001.JPG",
        caption: String? = nil, originOp: String? = nil
    ) -> SampleAttachmentRequest {
        SampleAttachmentRequest(
            sampleUID: uid ?? s.uidA, data: data, originalFilename: name, caption: caption, takenAt: nil,
            originOperationID: originOp
        )
    }

    private func add(_ s: T.Scenario, _ request: SampleAttachmentRequest, op: String = UUID().uuidString) throws -> SampleAttachment {
        guard case let .added(attachment) = try P(s).add(request, operationID: op, rootURL: s.root) else {
            throw T.Crash()
        }
        return attachment
    }

    private func count(_ s: T.Scenario, _ sql: String) throws -> Int {
        guard let db = try LibraryAssetDatabase.open(rootURL: s.root, createIfMissing: false) else { return 0 }
        return Int(try db.query(sql).first?.int("n") ?? 0)
    }

    @Test("A photo is stored byte for byte, listed under its Sample only, and never seen as a Measurement")
    func addAndRead() throws {
        let s = try T.makeScenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let measurement = try T.ingest(s, target: s.uidA)
        let bytes = Self.jpeg(7, size: 4096)
        let photo = try add(s, request(s, data: bytes, name: "../wafer edge.JPG", caption: "  edge chipped  "))

        #expect(photo.sampleUID == s.uidA && photo.byteSize == 4096)
        #expect(photo.originalFilename == "wafer edge.JPG", "only the last path component is kept as a label")
        #expect(photo.caption == "edge chipped")
        #expect(T.exists(s, "storage/\(photo.id)/rev_1/photo.jpg") && photo.origin == "desktop" && !photo.isTrashed)
        #expect(try P(s).readData(attachmentID: photo.id, rootURL: s.root) == bytes, "original bytes, never rewritten")
        #expect(try P(s).list(sampleUID: s.uidA, rootURL: s.root).map(\.id) == [photo.id])
        #expect(try P(s).list(sampleUID: s.uidB, rootURL: s.root).isEmpty)

        let assets = try s.service.listAssets(forSampleUID: s.uidA, rootURL: s.root)
        #expect(!assets.contains { $0.id == photo.id }, "Measurement lists never contain photos")
        #expect(assets.contains { $0.id == measurement.sourceID })
        #expect(try count(s, "SELECT COUNT(*) AS n FROM sample_asset_links WHERE asset_id = '\(photo.id)';") == 0)

        let heic = try add(s, request(s, data: Self.heic(), name: "IMG_0002.HEIC"))
        #expect(T.exists(s, "storage/\(heic.id)/rev_1/photo.heic"))
        let png = try add(s, request(s, data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0]), name: "scan.png"))
        #expect(T.exists(s, "storage/\(png.id)/rev_1/photo.png"))
    }

    @Test("Wrong type, empty, oversized photos and photos for a trashed Sample are refused and leave nothing behind")
    func refusals() throws {
        let s = try T.makeScenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        #expect(throws: LibraryAssetError.self) {
            _ = try P(s).add(request(s, data: Data("%PDF-1.7 not a photo".utf8), name: "x.jpg"), operationID: "op-pdf", rootURL: s.root)
        }
        #expect(throws: LibraryAssetError.self) {
            _ = try P(s).add(request(s, data: Data()), operationID: "op-empty", rootURL: s.root)
        }
        #expect(throws: LibraryAssetError.self) {
            _ = try P(s).add(
                request(s, data: Self.jpeg(size: AttachmentMediaType.maxBytes + 1)), operationID: "op-big", rootURL: s.root
            )
        }
        _ = try s.store.moveSampleToTrash(sample: s.sampleA, rootURL: s.root)
        #expect(throws: LibraryAssetError.self) {
            _ = try P(s).add(request(s), operationID: "op-trashed", rootURL: s.root)
        }
        #expect(try count(s, "SELECT COUNT(*) AS n FROM assets WHERE kind = 'attachment';") == 0)
        #expect(try count(s, "SELECT COUNT(*) AS n FROM sample_attachments;") == 0)
    }

    @Test("The same operation or the same phone upload delivered twice adds one photo, and never brings a moved or deleted one back")
    func idempotency() throws {
        let s = try T.makeScenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let phone = request(s, originOp: "phone-op-1")
        let first = try add(s, phone, op: "att-phone-op-1")

        let again = try P(s).add(phone, operationID: "att-phone-op-1", rootURL: s.root)
        #expect(again == .alreadyAdded(attachmentID: first.id, attachment: first))
        let otherOpSameUpload = try P(s).add(phone, operationID: "att-phone-op-1-retry", rootURL: s.root)
        #expect(otherOpSameUpload == .alreadyAdded(attachmentID: first.id, attachment: first))
        #expect(throws: LibraryAssetError.operationRequestMismatch("att-phone-op-1")) {
            _ = try P(s).add(
                request(s, data: Self.jpeg(9), originOp: "phone-op-1"), operationID: "att-phone-op-1", rootURL: s.root
            )
        }

        // A late repeat after the photo was moved does not undo the move.
        try P(s).move(attachmentID: first.id, toSampleUID: s.uidB, rootURL: s.root)
        let late = try P(s).add(phone, operationID: "att-phone-op-1", rootURL: s.root)
        guard case .alreadyAdded(first.id, let movedRow?) = late else { Issue.record("expected the moved photo"); return }
        #expect(movedRow.sampleUID == s.uidB)
        #expect(try P(s).list(sampleUID: s.uidA, rootURL: s.root).isEmpty)
        #expect(try P(s).list(sampleUID: s.uidB, rootURL: s.root).map(\.id) == [first.id])

        // A late repeat after a permanent delete does not bring it back.
        try P(s).trash(attachmentID: first.id, rootURL: s.root)
        let plan = try s.service.planAssetDeletion(target: .attachment(first.id), rootURL: s.root)
        _ = try s.service.commitAssetDeletion(target: .attachment(first.id), plan: plan, operationID: "del-photo", rootURL: s.root)
        let afterDelete = try P(s).add(phone, operationID: "att-phone-op-1", rootURL: s.root)
        #expect(afterDelete == .alreadyAdded(attachmentID: first.id, attachment: nil))
        #expect(try count(s, "SELECT COUNT(*) AS n FROM assets WHERE kind = 'attachment';") == 0)
    }

    @Test("Caption, Trash and restore change only the photo's facts; restore needs a live Sample")
    func captionTrashRestore() throws {
        let s = try T.makeScenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let photo = try add(s, request(s))
        try P(s).setCaption(attachmentID: photo.id, caption: "after anneal", rootURL: s.root)
        #expect(try P(s).list(sampleUID: s.uidA, rootURL: s.root).first?.caption == "after anneal")
        try P(s).setCaption(attachmentID: photo.id, caption: "   ", rootURL: s.root)
        #expect(try P(s).list(sampleUID: s.uidA, rootURL: s.root).first?.caption == nil)

        try P(s).trash(attachmentID: photo.id, rootURL: s.root)
        #expect(try P(s).list(sampleUID: s.uidA, rootURL: s.root).isEmpty)
        #expect(try P(s).list(sampleUID: s.uidA, includeTrashed: true, rootURL: s.root).first?.isTrashed == true)
        #expect(throws: LibraryAssetError.self) {
            try P(s).move(attachmentID: photo.id, toSampleUID: s.uidB, rootURL: s.root)
        }

        let trashedSample = try s.store.moveSampleToTrash(sample: s.sampleA, rootURL: s.root)
        #expect(throws: LibraryAssetError.self) { try P(s).restore(attachmentID: photo.id, rootURL: s.root) }
        _ = try s.store.restoreSampleFromTrash(sample: trashedSample, rootURL: s.root)
        try P(s).restore(attachmentID: photo.id, rootURL: s.root)
        #expect(try P(s).list(sampleUID: s.uidA, rootURL: s.root).map(\.id) == [photo.id])
        #expect(try P(s).readData(attachmentID: photo.id, rootURL: s.root) == Self.jpeg())
    }

    @Test("Permanent delete of a photo needs it in the Trash first and removes only its own file")
    func permanentPhotoDelete() throws {
        let s = try T.makeScenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let keep = try add(s, request(s, data: Self.jpeg(1)))
        let drop = try add(s, request(s, data: Self.jpeg(2)))
        #expect(throws: LibraryAssetError.self) { _ = try s.service.planAssetDeletion(target: .attachment(drop.id), rootURL: s.root) }

        try P(s).trash(attachmentID: drop.id, rootURL: s.root)
        let plan = try s.service.planAssetDeletion(target: .attachment(drop.id), rootURL: s.root)
        #expect(plan.assetsToDelete == [drop.id] && plan.deletePhotoCount == 1 && plan.deleteMeasurementCount == 0)
        _ = try s.service.commitAssetDeletion(target: .attachment(drop.id), plan: plan, operationID: "del-drop", rootURL: s.root)
        #expect(!T.exists(s, "storage/\(drop.id)"))
        #expect(T.exists(s, "storage/\(keep.id)/rev_1/photo.jpg"))
        #expect(try P(s).list(sampleUID: s.uidA, includeTrashed: true, rootURL: s.root).map(\.id) == [keep.id])
    }

    @Test("Permanently deleting a Sample takes its photos, trashed ones included, but not a photo moved to another Sample")
    func sampleDeletionIncludesPhotos() throws {
        let s = try T.makeScenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let own = try add(s, request(s, data: Self.jpeg(1)))
        let ownTrashed = try add(s, request(s, data: Self.jpeg(2)))
        try P(s).trash(attachmentID: ownTrashed.id, rootURL: s.root)
        let moved = try add(s, request(s, data: Self.jpeg(3)))
        try P(s).move(attachmentID: moved.id, toSampleUID: s.uidB, rootURL: s.root)
        let measurement = try T.ingest(s, target: s.uidA)

        _ = try s.store.moveSampleToTrash(sample: s.sampleA, rootURL: s.root)
        let plan = try s.service.planPermanentSampleDeletion(sampleUIDs: [s.uidA], rootURL: s.root)
        #expect(Set(plan.assetsToDelete) == Set([own.id, ownTrashed.id, measurement.sourceID] + measurement.datasetIDs))
        #expect(plan.deletePhotoCount == 2 && plan.deleteMeasurementCount == 1)
        _ = try s.service.commitPermanentSampleDeletion(plan: plan, operationID: "del-sample-a", rootURL: s.root)

        #expect(!T.exists(s, "storage/\(own.id)") && !T.exists(s, "storage/\(ownTrashed.id)"))
        #expect(try P(s).list(sampleUID: s.uidB, rootURL: s.root).map(\.id) == [moved.id])
        #expect(try P(s).readData(attachmentID: moved.id, rootURL: s.root) == Self.jpeg(3))
        #expect(try count(s, "SELECT COUNT(*) AS n FROM sample_attachments;") == 1)
    }

    @Test("A plan made before a photo changed is refused at commit")
    func staleSamplePlan() throws {
        let s = try T.makeScenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let photo = try add(s, request(s))
        _ = try s.store.moveSampleToTrash(sample: s.sampleA, rootURL: s.root)
        let plan = try s.service.planPermanentSampleDeletion(sampleUIDs: [s.uidA], rootURL: s.root)
        try P(s).trash(attachmentID: photo.id, rootURL: s.root)
        #expect(throws: LibraryAssetError.planChanged) {
            _ = try s.service.commitPermanentSampleDeletion(plan: plan, operationID: "del-stale", rootURL: s.root)
        }
    }

    @Test("A crash after the file is written is rolled back on next use, and the same operation then succeeds")
    func crashRecovery() throws {
        let s = try T.makeScenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        s.service.faultHook = { if $0 == .attachmentAfterStaging { throw T.Crash() } }
        #expect(throws: T.Crash.self) { _ = try P(s).add(request(s), operationID: "op-crash", rootURL: s.root) }
        s.service.faultHook = nil
        #expect(try P(s).list(sampleUID: s.uidA, rootURL: s.root).isEmpty, "a staging photo is never shown")

        let report = try s.service.recoverPendingOperations(rootURL: s.root)
        #expect(report.abortedOperations == ["op-crash"])
        #expect(try count(s, "SELECT COUNT(*) AS n FROM assets WHERE kind = 'attachment';") == 0)
        #expect(try count(s, "SELECT COUNT(*) AS n FROM asset_operations WHERE state = 'pending';") == 0)

        let retried = try add(s, request(s), op: "op-crash")
        #expect(try P(s).readData(attachmentID: retried.id, rootURL: s.root) == Self.jpeg())

        s.service.faultHook = { if $0 == .attachmentAfterCommit { throw T.Crash() } }
        #expect(throws: T.Crash.self) {
            _ = try P(s).add(request(s, data: Self.jpeg(5)), operationID: "op-after-commit", rootURL: s.root)
        }
        s.service.faultHook = nil
        let replay = try P(s).add(request(s, data: Self.jpeg(5)), operationID: "op-after-commit", rootURL: s.root)
        guard case .alreadyAdded(_, let attachment?) = replay else { Issue.record("expected the committed photo"); return }
        #expect(try P(s).readData(attachmentID: attachment.id, rootURL: s.root) == Self.jpeg(5))
        #expect(try P(s).list(sampleUID: s.uidA, rootURL: s.root).count == 2)

        // A repeat never answers "already added" for a photo whose file has since gone missing.
        try FileManager.default.removeItem(at: try P(s).fileURL(attachmentID: attachment.id, rootURL: s.root))
        var missingReported = false
        do {
            _ = try P(s).add(request(s, data: Self.jpeg(5)), operationID: "op-after-commit", rootURL: s.root)
        } catch LibraryAssetError.datasetCorrupt {
            missingReported = true
        }
        #expect(missingReported)
    }

    @Test("A schema 5 Library reads as having no photos, and the first writer upgrades it to 6 without touching other data")
    func schema5Upgrade() throws {
        let s = try T.makeScenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let measurement = try T.ingest(s, target: s.uidA)
        do {
            let db = try #require(try LibraryAssetDatabase.open(rootURL: s.root, createIfMissing: false))
            try db.execute("DROP TRIGGER trg_sample_attachments_kind;")
            try db.execute("DROP TABLE sample_attachments;")
            try db.execute("UPDATE schema_meta SET value = '5' WHERE key = 'schema_version';")
        }
        #expect(throws: LibraryAssetError.databaseUpgradeRequired("5")) {
            _ = try LibraryAssetDatabase.open(rootURL: s.root, createIfMissing: false)
        }
        #expect(try P(s).list(sampleUID: s.uidA, rootURL: s.root).isEmpty)

        let photo = try add(s, request(s))
        let db = try #require(try LibraryAssetDatabase.open(rootURL: s.root, createIfMissing: false))
        #expect(try db.query("SELECT value FROM schema_meta WHERE key = 'schema_version';").first?.string("value") == "6")
        #expect(try P(s).list(sampleUID: s.uidA, rootURL: s.root).map(\.id) == [photo.id])
        #expect(try s.service.listAssets(forSampleUID: s.uidA, rootURL: s.root).contains { $0.id == measurement.sourceID })
    }

    @Test("Only attachment assets can be owned as photos")
    func ownershipTrigger() throws {
        let s = try T.makeScenario(); defer { try? FileManager.default.removeItem(at: s.root) }
        let measurement = try T.ingest(s, target: s.uidA)
        let db = try #require(try LibraryAssetDatabase.open(rootURL: s.root, createIfMissing: false))
        #expect(throws: (any Error).self) {
            try db.execute(
                """
                INSERT INTO sample_attachments(attachment_id, sample_uid, origin, added_at, updated_at)
                VALUES (?, ?, 'desktop', 'x', 'x');
                """,
                [.text(measurement.sourceID), .text(s.uidA)]
            )
        }
    }
}
