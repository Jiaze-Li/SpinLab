import Foundation
import SpinLabCore

extension SpinLabAppState {
    /// Nil unless the open Library is V2 and the Rules Book Growth configuration is valid (otherwise
    /// Growth submissions simply keep waiting in the queue).
    func phoneGrowthApplier(choices: NativeSampleSubstrateChoices) -> PhoneGrowthApplier? {
        guard isV2LibraryLayout, let path = libraryFeatureStore.librarySettings.rootPath, !path.isEmpty,
              case let .success(rules) = growthRulesResult() else { return nil }
        return PhoneGrowthApplier(rootURL: URL(fileURLWithPath: path, isDirectory: true), store: libraryFeatureStore.libraryStore,
                                  settings: libraryFeatureStore.librarySettings, rules: rules, choices: choices)
    }

    /// The user saw the held reason and confirmed it: apply with the confirmation, then mark received.
    /// Returns why nothing was applied (the submission keeps waiting), or nil once applied.
    @discardableResult
    func confirmHeldPhoneSubmission(_ held: HeldPhoneSubmission, mergedNotes: String? = nil) -> String? {
        guard held.reason.isConfirmable else { return nil }
        if let unifiedOp = held.unifiedOperation {
            guard let path = libraryFeatureStore.librarySettings.rootPath, !path.isEmpty else {
                let msg = "Not applied: no Library is currently open."
                libraryFeatureStore.libraryDrawerError = msg
                return msg
            }
            let rootURL = URL(fileURLWithPath: path, isDirectory: true)
            guard !libraryFeatureStore.isLibraryReadOnly, LibraryWriteLease.shared.allowsWrite(to: rootURL) else {
                libraryFeatureStore.libraryDrawerError = LibraryWriteLease.readOnlyMessage
                return LibraryWriteLease.readOnlyMessage
            }
            guard let currentLibId = try? LibraryIdentityService.readLibraryId(rootURL: rootURL),
                  currentLibId == unifiedOp.targetLibraryId else {
                let msg = "Not applied: submission targets a different Library (\(unifiedOp.targetLibraryId))."
                libraryFeatureStore.libraryDrawerError = msg
                return msg
            }
        }
        if let unifiedOp = held.unifiedOperation, unifiedOp.kind == "resultSet" {
            guard let path = libraryFeatureStore.librarySettings.rootPath, !path.isEmpty else {
                let msg = "Not applied: no Library is currently open."
                libraryFeatureStore.libraryDrawerError = msg
                return msg
            }
            let rootURL = URL(fileURLWithPath: path, isDirectory: true)
            let applier = PhoneResultApplier(rootURL: rootURL, store: libraryFeatureStore.libraryStore)
            switch applier.apply(op: unifiedOp, decision: .confirmed, confirmedDetail: held.resultDetail) {
            case let .applied(sample, appliedAt), let .alreadyApplied(sample, appliedAt):
                let iso = ISO8601DateFormatter()
                loadExistingDrawers()
                heldPhoneSubmissions.removeAll { $0.id == held.id }
                libraryFeatureStore.libraryDrawerMessage = "Applied the phone Result."
                ackUnifiedSampleOpToCloud(op: unifiedOp, sample: sample, appliedAt: iso.string(from: appliedAt), isNote: false)
                return nil
            case let .held(reason, refreshedDetail):
                if let idx = heldPhoneSubmissions.firstIndex(where: { $0.id == held.id }) {
                    heldPhoneSubmissions[idx].reason = reason
                    heldPhoneSubmissions[idx].resultDetail = refreshedDetail
                }
                libraryFeatureStore.libraryDrawerError = reason.message
                return reason.message
            case let .rejected(_, message):
                libraryFeatureStore.libraryDrawerError = message
                return message
            case let .failed(message):
                libraryFeatureStore.libraryDrawerError = message
                return message
            }
        }
        if let unifiedOp = held.unifiedOperation, unifiedOp.kind == "noteSet" {
            guard let path = libraryFeatureStore.librarySettings.rootPath, !path.isEmpty else {
                let msg = "Not applied: no Library is currently open."
                libraryFeatureStore.libraryDrawerError = msg
                return msg
            }
            let rootURL = URL(fileURLWithPath: path, isDirectory: true)
            let applier = PhoneNoteApplier(rootURL: rootURL, store: libraryFeatureStore.libraryStore)
            switch applier.apply(op: unifiedOp, decision: .confirmed, confirmedDetail: held.noteDetail, mergedNotes: mergedNotes) {
            case let .applied(sample, appliedAt), let .alreadyApplied(sample, appliedAt):
                let iso = ISO8601DateFormatter()
                loadExistingDrawers()
                heldPhoneSubmissions.removeAll { $0.id == held.id }
                libraryFeatureStore.libraryDrawerMessage = "Applied the phone Note."
                ackUnifiedSampleOpToCloud(op: unifiedOp, sample: sample, appliedAt: iso.string(from: appliedAt), isNote: true)
                return nil
            case let .held(reason, refreshedDetail):
                if let idx = heldPhoneSubmissions.firstIndex(where: { $0.id == held.id }) {
                    heldPhoneSubmissions[idx].reason = reason
                    heldPhoneSubmissions[idx].noteDetail = refreshedDetail
                }
                libraryFeatureStore.libraryDrawerError = reason.message
                return reason.message
            case let .rejected(_, message):
                libraryFeatureStore.libraryDrawerError = message
                return message
            case let .failed(message):
                libraryFeatureStore.libraryDrawerError = message
                return message
            }
        }
        let problem: String
        if let envelope = held.envelope, let applier = phoneGrowthApplier(choices: NativeSampleSubstrateChoices.current()) {
            switch applier.apply(submissionId: held.submissionId, envelope: envelope, decision: .confirmed) {
            case .applied:
                if let unifiedOp = held.unifiedOperation {
                    do {
                        let now = try recordUnifiedHeldJournal(
                            op: unifiedOp,
                            status: .applied,
                            reasonCode: nil,
                            message: "Applied after desktop confirmation."
                        )
                        libraryFeatureStore.growthRevision += 1
                        loadExistingDrawers()
                        heldPhoneSubmissions.removeAll { $0.id == held.id }
                        libraryFeatureStore.libraryDrawerMessage = "Applied the phone submission."
                        ackUnifiedHeldToCloud(op: unifiedOp, status: .applied, reasonCode: nil, message: "Applied after desktop confirmation.", recordedAt: now)
                        return nil
                    } catch {
                        problem = "Applied locally, but could not record operation journal: \(error.localizedDescription)"
                    }
                } else {
                    libraryFeatureStore.growthRevision += 1
                    loadExistingDrawers()
                    heldPhoneSubmissions.removeAll { $0.id == held.id }
                    libraryFeatureStore.libraryDrawerMessage = "Applied the phone submission."
                    markPhoneSubmissionReceived(held.submissionId)
                    return nil
                }
            case let .held(reason):
                problem = reason.message
            case let .failed(message):
                problem = message
            }
        } else {
            problem = "Not applied: open a V2 Library with a valid Rules Book Growth configuration. The submission keeps waiting."
        }
        libraryFeatureStore.libraryDrawerError = problem
        return problem
    }

    /// The user chose to drop it: nothing is applied; it is marked discarded/received only after durable local recording.
    func discardHeldPhoneSubmission(_ held: HeldPhoneSubmission) {
        if let unifiedOp = held.unifiedOperation {
            do {
                let now = try recordUnifiedHeldJournal(
                    op: unifiedOp,
                    status: .discarded,
                    reasonCode: held.reason.reasonCode,
                    message: "Discarded on desktop."
                )
                heldPhoneSubmissions.removeAll { $0.id == held.id }
                libraryFeatureStore.libraryDrawerMessage = "Discarded the phone submission."
                ackUnifiedHeldToCloud(op: unifiedOp, status: .discarded, reasonCode: held.reason.reasonCode, message: "Discarded on desktop.", recordedAt: now)
            } catch {
                libraryFeatureStore.libraryDrawerError = "Could not discard phone submission: \(error.localizedDescription)"
            }
        } else {
            heldPhoneSubmissions.removeAll { $0.id == held.id }
            markPhoneSubmissionReceived(held.submissionId)
            libraryFeatureStore.libraryDrawerMessage = "Discarded the phone submission."
        }
    }

    private func markPhoneSubmissionReceived(_ submissionId: String) {
        guard !isIsolatedLaunch() else { return }
        guard let token = phoneAccessTokenProvider().token() else { return }
        let transport = makePendingSampleTransport(token)
        Task { try? await transport.markReceived(submissionId: submissionId) }
    }

    private func recordUnifiedHeldJournal(
        op: PhonePendingOperation,
        status: PhoneOperationAckStatus,
        reasonCode: String?,
        message: String
    ) throws -> String {
        guard let path = libraryFeatureStore.librarySettings.rootPath, !path.isEmpty else {
            throw PhoneOpsJournalError.unreadable("No Library root path is open.")
        }
        let rootURL = URL(fileURLWithPath: path, isDirectory: true)
        let now = ISO8601DateFormatter().string(from: Date())
        let entry = PhoneOpJournalEntry(
            operationId: op.operationId,
            operationHash: op.operationHash,
            kind: op.kind,
            status: status.rawValue,
            reasonCode: reasonCode,
            message: message,
            recordedAt: now,
            cloudAckedAt: nil
        )
        try PhoneOpsJournal.recordOutcome(rootURL: rootURL, entry: entry, libraryStore: libraryFeatureStore.libraryStore)
        return now
    }

    private func ackUnifiedHeldToCloud(
        op: PhonePendingOperation,
        status: PhoneOperationAckStatus,
        reasonCode: String?,
        message: String,
        recordedAt: String
    ) {
        guard !isIsolatedLaunch() else { return }
        guard let token = phoneAccessTokenProvider().token() else {
            libraryFeatureStore.libraryDrawerError = "Saved locally, but desktop pickup token is missing so cloud ACK was not sent."
            return
        }
        let transport = makePhoneOperationTransport(token)
        let store = libraryFeatureStore.libraryStore
        let rootPath = libraryFeatureStore.librarySettings.rootPath
        Task { @MainActor in
            do {
                try await transport.ackOperation(
                    operationId: op.operationId,
                    status: status,
                    receipt: PhoneOperationReceipt(
                        reasonCode: reasonCode,
                        message: message,
                        appliedAt: status == .applied ? recordedAt : nil,
                        desktopVersion: AppVersion.current
                    )
                )
                if let rootPath, !rootPath.isEmpty {
                    let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
                    try PhoneOpsJournal.markCloudAcked(
                        rootURL: rootURL,
                        operationId: op.operationId,
                        ackedAt: ISO8601DateFormatter().string(from: Date()),
                        libraryStore: store
                    )
                }
            } catch {
                libraryFeatureStore.libraryDrawerError =
                    "Saved locally, but cloud ACK failed (\(error.localizedDescription)); it will sync on next pickup."
            }
        }
    }

    private func ackUnifiedSampleOpToCloud(
        op: PhonePendingOperation,
        sample: LibrarySample,
        appliedAt: String,
        isNote: Bool
    ) {
        guard !isIsolatedLaunch() else { return }
        guard let token = phoneAccessTokenProvider().token() else {
            libraryFeatureStore.libraryDrawerError = "Saved locally, but desktop pickup token is missing so cloud ACK was not sent."
            return
        }
        let transport = makePhoneOperationTransport(token)
        let store = libraryFeatureStore.libraryStore
        let rootPath = libraryFeatureStore.librarySettings.rootPath
        Task { @MainActor in
            do {
                try await transport.ackOperation(
                    operationId: op.operationId,
                    status: .applied,
                    receipt: PhoneOperationReceipt(
                        reasonCode: nil,
                        message: "Applied after desktop confirmation.",
                        appliedAt: appliedAt,
                        desktopVersion: AppVersion.current
                    )
                )
                if let rootPath, !rootPath.isEmpty {
                    let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
                    if isNote {
                        try? LibraryNoteService(libraryStore: store).markPhoneOpCloudAcked(
                            sample: sample,
                            operationId: op.operationId,
                            rootURL: rootURL
                        )
                    } else {
                        try? LibraryResultService(libraryStore: store).markPhoneOpCloudAcked(
                            sample: sample,
                            operationId: op.operationId,
                            rootURL: rootURL
                        )
                    }
                }
            } catch {
                libraryFeatureStore.libraryDrawerError =
                    "Saved locally, but cloud ACK failed (\(error.localizedDescription)); it will sync on next pickup."
            }
        }
    }
}
