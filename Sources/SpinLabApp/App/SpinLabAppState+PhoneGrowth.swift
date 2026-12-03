import Foundation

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
    func confirmHeldPhoneSubmission(_ held: HeldPhoneSubmission) -> String? {
        guard held.reason.isConfirmable else { return nil }
        let problem: String
        if let applier = phoneGrowthApplier(choices: NativeSampleSubstrateChoices.current()) {
            switch applier.apply(submissionId: held.submissionId, envelope: held.envelope, decision: .confirmed) {
            case .applied:
                libraryFeatureStore.growthRevision += 1
                loadExistingDrawers()
                heldPhoneSubmissions.removeAll { $0.id == held.id }
                libraryFeatureStore.libraryDrawerMessage = "Applied the phone submission."
                if let unifiedOp = held.unifiedOperation {
                    recordAndAckUnifiedHeld(op: unifiedOp, status: .applied, reasonCode: nil, message: "Applied after desktop confirmation.")
                } else {
                    markPhoneSubmissionReceived(held.submissionId)
                }
                return nil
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

    /// The user chose to drop it: nothing is applied; it is marked received so it stops coming back.
    func discardHeldPhoneSubmission(_ held: HeldPhoneSubmission) {
        heldPhoneSubmissions.removeAll { $0.id == held.id }
        if let unifiedOp = held.unifiedOperation {
            recordAndAckUnifiedHeld(op: unifiedOp, status: .discarded, reasonCode: held.reason.reasonCode, message: "Discarded on desktop.")
        } else {
            markPhoneSubmissionReceived(held.submissionId)
        }
        libraryFeatureStore.libraryDrawerMessage = "Discarded the phone submission."
    }

    private func markPhoneSubmissionReceived(_ submissionId: String) {
        guard let token = KeychainPhoneAccessTokenStore().token() else { return }
        let transport = URLSessionPendingSampleTransport(token: token)
        Task { try? await transport.markReceived(submissionId: submissionId) }
    }

    private func recordAndAckUnifiedHeld(
        op: PhonePendingOperation,
        status: PhoneOperationAckStatus,
        reasonCode: String?,
        message: String
    ) {
        let iso = ISO8601DateFormatter()
        let now = iso.string(from: Date())
        if let path = libraryFeatureStore.librarySettings.rootPath, !path.isEmpty {
            let rootURL = URL(fileURLWithPath: path, isDirectory: true)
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
            try? PhoneOpsJournal.recordOutcome(rootURL: rootURL, entry: entry, libraryStore: libraryFeatureStore.libraryStore)
        }
        guard let token = KeychainPhoneAccessTokenStore().token() else { return }
        let transport = URLSessionPhoneOperationTransport(token: token)
        let store = libraryFeatureStore.libraryStore
        let rootPath = libraryFeatureStore.librarySettings.rootPath
        Task {
            try? await transport.ackOperation(
                operationId: op.operationId,
                status: status,
                receipt: PhoneOperationReceipt(
                    reasonCode: reasonCode,
                    message: message,
                    appliedAt: status == .applied ? now : nil,
                    desktopVersion: AppVersion.current
                )
            )
            if let rootPath, !rootPath.isEmpty {
                let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
                try? PhoneOpsJournal.markCloudAcked(
                    rootURL: rootURL,
                    operationId: op.operationId,
                    ackedAt: iso.string(from: Date()),
                    libraryStore: store
                )
            }
        }
    }
}
