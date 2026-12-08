import Foundation

enum PhoneNoteOutcome: Sendable {
    case applied(sample: LibrarySample, appliedAt: Date)
    case alreadyApplied(sample: LibrarySample, appliedAt: Date)
    case held(PhoneHoldReason, PhoneHeldNoteDetail?)
    case rejected(reasonCode: String, message: String)
    case failed(String)
}

/// Applies mobile `noteSet` operations onto V2 Samples through `LibraryNoteService.setNote`,
/// persisting `appliedPhoneOps` atomically in the same `sample.json` write.
struct PhoneNoteApplier {
    var rootURL: URL
    var store: LibraryStore

    func apply(
        op: PhonePendingOperation,
        decision: PhoneGrowthDecision = .normal,
        confirmedDetail: PhoneHeldNoteDetail? = nil,
        mergedNotes: String? = nil,
        now: Date = Date()
    ) -> PhoneNoteOutcome {
        guard store.resolveLayout(at: rootURL).isV2 else {
            return .held(
                .targetInvalid("Mobile Note write-back requires a V2 Library."),
                nil
            )
        }
        guard let envelope = op.envelope else {
            return .rejected(reasonCode: "invalid_payload", message: "Operation envelope could not be decoded.")
        }
        guard let sampleUID = envelope.target?["sample_uid"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sampleUID.isEmpty,
              SampleIdentityRule.isValidUID(sampleUID) else {
            return .rejected(reasonCode: "invalid_target", message: "Missing or invalid target sample_uid.")
        }
        guard let rawNoteText = envelope.payload["note_text"]?.stringValue else {
            return .rejected(reasonCode: "invalid_payload", message: "Payload note_text must be a string.")
        }
        guard let expectedNotesHash = envelope.baseline?["expected_notes_hash"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              expectedNotesHash.hasPrefix("sha256:"),
              expectedNotesHash.count == 71 else {
            return .rejected(reasonCode: "invalid_payload", message: "Baseline expected_notes_hash must be a valid sha256 digest.")
        }

        let sampleURL = store.v2SampleDirectoryURL(rootURL, sampleUID: sampleUID)
        let sampleJSONURL = sampleURL.appending(path: "sample.json")
        guard FileManager.default.fileExists(atPath: sampleJSONURL.path) else {
            return .rejected(reasonCode: "target_not_found", message: "Sample '\(sampleUID)' was not found in this Library.")
        }

        let disk: LibrarySample
        do {
            let data = try Data(contentsOf: sampleJSONURL)
            disk = try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: data)
        } catch {
            return .failed("Sample '\(sampleUID)' is unreadable: \(error.localizedDescription)")
        }

        if let recorded = disk.appliedPhoneOps?.first(where: { $0.operationId == op.operationId }) {
            if recorded.operationHash != op.operationHash {
                return .rejected(
                    reasonCode: "operation_id_hash_mismatch",
                    message: "Operation ID was already applied with a different hash."
                )
            }
            return .alreadyApplied(sample: disk, appliedAt: recorded.appliedAt)
        }

        guard disk.deletedAt == nil else {
            return .rejected(reasonCode: "sample_in_trash", message: "Sample '\(disk.displayName)' is in the Trash.")
        }

        let requestedNotes = LibraryNoteService.normalize(rawNoteText)
        let currentNotes = LibraryNoteService.resolvedNotes(for: disk)
        let currentHash = LibraryNoteService.notesHash(for: currentNotes)

        let detail = PhoneHeldNoteDetail(
            sampleUID: sampleUID,
            sampleDisplayName: disk.displayName,
            currentNotes: currentNotes,
            currentNotesHash: currentHash,
            baselineNotesHash: expectedNotesHash,
            requestedNotes: requestedNotes
        )

        if decision == .normal {
            if currentHash != expectedNotesHash {
                return .held(
                    .noteConflict(detail: "Notes changed on desktop since phone loaded this sample."),
                    detail
                )
            }
        } else {
            guard let confirmedDetail else {
                return .failed("Missing confirmation snapshot for noteSet.")
            }
            if confirmedDetail.currentNotesHash != currentHash {
                return .held(
                    .noteConflict(detail: "Notes changed again after you opened the confirmation."),
                    detail
                )
            }
        }

        let notesToWrite = (decision == .confirmed) ? (mergedNotes ?? requestedNotes) : requestedNotes
        let expectedForWrite = (decision == .confirmed) ? confirmedDetail!.currentNotesHash : expectedNotesHash
        let phoneOp = AppliedPhoneOperation(
            operationId: op.operationId,
            operationHash: op.operationHash,
            kind: op.kind,
            appliedAt: now,
            cloudAckedAt: nil
        )
        let noteService = LibraryNoteService(libraryStore: store)
        do {
            let updated = try noteService.setNote(
                sample: disk,
                newNotes: notesToWrite,
                expectedNotesHash: expectedForWrite,
                now: now,
                rootURL: rootURL,
                phoneOp: phoneOp
            )
            return .applied(sample: updated, appliedAt: now)
        } catch LibraryNoteError.staleNotes(let latestText, let latestHash) {
            let refreshedDetail = PhoneHeldNoteDetail(
                sampleUID: sampleUID,
                sampleDisplayName: disk.displayName,
                currentNotes: latestText,
                currentNotesHash: latestHash,
                baselineNotesHash: expectedNotesHash,
                requestedNotes: requestedNotes
            )
            return .held(
                .noteConflict(detail: "Notes changed on desktop before applying."),
                refreshedDetail
            )
        } catch LibraryNoteError.sampleInTrash {
            return .rejected(reasonCode: "sample_in_trash", message: "Sample '\(disk.displayName)' is in the Trash.")
        } catch LibraryNoteError.phoneOperationHashMismatch {
            return .rejected(reasonCode: "operation_id_hash_mismatch", message: "Operation ID was already applied with a different hash.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
