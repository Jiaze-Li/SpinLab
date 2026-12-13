import Foundation

/// Files one phone photo (`attachmentAdd`, #263) through `SampleAttachmentService.add`, the same formal path
/// as Desktop's Add Photos. The cloud keeps the bytes until this Desktop acknowledges `applied`, so every
/// outcome here leaves the photo either filed or still waiting there: a missing or trashed Sample holds it
/// (visible, until the Sample is restored or the user discards it), a failed download or a mismatch is
/// retried next pickup, and only content that can never become a photo is rejected.
///
/// Envelope (schema 1): `target.sample_uid`; `payload.sha256`, `payload.byte_size`,
/// `payload.original_filename`, optional `payload.caption` and `payload.taken_at`.
struct PhoneAttachmentApplier {
    static let kind = "attachmentAdd"

    let service: SampleAttachmentService
    let rootURL: URL

    init(rootURL: URL, store: LibraryStore) {
        service = SampleAttachmentService(assets: LibraryAssetService(libraryStore: store))
        self.rootURL = rootURL
    }

    struct Declared: Equatable {
        var sampleUID: String
        var sha256: String
        var byteSize: Int
        var originalFilename: String
        var caption: String?
        var takenAt: String?
    }

    static func declared(_ op: PhonePendingOperation) -> Declared? {
        guard op.schemaVersion == 1, let envelope = op.envelope,
              case let .string(uid)? = envelope.target?["sample_uid"],
              case let .string(sha)? = envelope.payload["sha256"],
              case let .number(size)? = envelope.payload["byte_size"], size >= 1, size == size.rounded(),
              case let .string(name)? = envelope.payload["original_filename"] else { return nil }
        var caption: String?
        if case let .string(text)? = envelope.payload["caption"] { caption = text }
        var takenAt: String?
        if case let .string(text)? = envelope.payload["taken_at"] { takenAt = text }
        return Declared(sampleUID: uid, sha256: sha.lowercased(), byteSize: Int(size), originalFilename: name,
                        caption: caption, takenAt: takenAt)
    }

    /// The asset operation id is derived from the phone operation id, so a repeat finds its own op record.
    static func assetOperationID(_ phoneOperationID: String) -> String {
        "phone-" + String(AssetHashing.sha256Hex(Data(phoneOperationID.utf8)).prefix(40))
    }

    func apply(_ op: PhonePendingOperation, transport: any PhoneOperationTransport) async -> PhoneOpOutcome {
        guard let declared = Self.declared(op) else {
            return .held(Self.held(op, nil, .invalidInput("This phone photo could not be read by this SpinLab version. It keeps waiting in the cloud.")))
        }
        do {
            if try service.addedAttachmentID(originOperationID: op.operationId, rootURL: rootURL) != nil { return .applied() }
            try service.assets.validateSample(declared.sampleUID, rootURL: rootURL)
        } catch let LibraryAssetError.invalidSample(reason) {
            return .held(Self.held(op, declared, Self.sampleUnavailable(reason)))
        } catch {
            return .failed("Photo not filed: \(error.localizedDescription)")
        }
        guard declared.byteSize <= AttachmentMediaType.maxBytes else {
            return .rejected(reasonCode: "photo_too_large", message: "The photo is larger than \(AttachmentMediaType.maxBytes / (1024 * 1024)) MB.")
        }

        let data: Data
        do {
            data = try await transport.fetchAttachmentData(operationId: op.operationId)
        } catch {
            return .failed("Photo not downloaded yet (it stays in the cloud): \(error.localizedDescription)")
        }
        guard data.count == declared.byteSize, AssetHashing.sha256Hex(data) == declared.sha256 else {
            return .failed("The downloaded photo does not match what the phone sent; it will be downloaded again.")
        }

        let request = SampleAttachmentRequest(
            sampleUID: declared.sampleUID, data: data, originalFilename: declared.originalFilename,
            caption: declared.caption, takenAt: declared.takenAt, originOperationID: op.operationId
        )
        do {
            _ = try service.add(request, operationID: Self.assetOperationID(op.operationId), rootURL: rootURL)
            return .applied()
        } catch let LibraryAssetError.invalidSample(reason) {
            return .held(Self.held(op, declared, Self.sampleUnavailable(reason)))
        } catch let LibraryAssetError.invalidPayload(reason) {
            return .rejected(reasonCode: "invalid_photo", message: reason)
        } catch LibraryAssetError.operationRequestMismatch {
            return .rejected(reasonCode: "operation_id_hash_mismatch", message: "This photo operation was already filed with different content.")
        } catch {
            return .failed("Photo not filed: \(error.localizedDescription)")
        }
    }

    private static func sampleUnavailable(_ reason: String) -> PhoneHoldReason {
        .targetInvalid("The photo's Sample cannot take it now (\(reason)). Restore the Sample and press Try again now (or wait for the next pickup), or discard the photo.")
    }

    private static func held(_ op: PhonePendingOperation, _ declared: Declared?, _ reason: PhoneHoldReason) -> HeldPhoneSubmission {
        HeldPhoneSubmission(
            submissionId: op.operationId, envelope: nil, reason: reason, unifiedOperation: op,
            photoDetail: declared.map {
                PhoneHeldPhotoDetail(sampleUID: $0.sampleUID, fileName: $0.originalFilename, byteSize: Int64($0.byteSize))
            }
        )
    }
}
