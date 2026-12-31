import Foundation
import SpinLabCore

struct LibraryOpenOutcome {
    var errorMessage: String?
    var pendingConditionConversion: PendingConditionConversionPlan?
}

/// What has to happen on disk each time a Library is opened writable.
struct LibraryOpenTasks {
    let libraryStore: LibraryStore

    /// Failures are logged; returns an outcome with an optional user-facing message or
    /// a pending condition conversion plan requiring user confirmation before writing.
    func run(rootURL: URL) -> LibraryOpenOutcome {
        switch LibraryLayoutRouter.resolve(rootURL: rootURL) {
        case .v2:
            do {
                _ = try LibraryAssetService(libraryStore: libraryStore).recoverPendingOperations(rootURL: rootURL)
            } catch {
                log("Failed to recover pending V2 asset operations on open", rootURL: rootURL, error: error)
            }
            return prepareConditionConversion(rootURL: rootURL)
        case .v1:
            do {
                try AlphaBetaUnitConversion(rootURL: rootURL).runIfNeeded()
            } catch {
                log("Failed to run V1 alpha/beta unit conversion", rootURL: rootURL, error: error)
                return LibraryOpenOutcome(
                    errorMessage: "Library one-time conversion could not all complete: \(error.localizedDescription)",
                    pendingConditionConversion: nil
                )
            }
            return prepareConditionConversion(rootURL: rootURL)
        case .invalid where !LibraryLayoutRouter.setupPending(at: rootURL):
            return LibraryOpenOutcome(errorMessage: nil, pendingConditionConversion: nil)
        case .uninitialized, .invalid:
            do {
                try libraryStore.ensureRootDirectories(at: rootURL)
            } catch {
                return LibraryOpenOutcome(errorMessage: error.localizedDescription, pendingConditionConversion: nil)
            }
            return LibraryOpenOutcome(errorMessage: nil, pendingConditionConversion: nil)
        }
    }

    private func prepareConditionConversion(rootURL: URL) -> LibraryOpenOutcome {
        do {
            let ruleSet = RuleLoader.shared.load().ruleSet
            let configDirURL = RuleLoader.currentBookPaths?.configDirectoryURL
            let conversion = SidecarConditionConversion(
                rootURL: rootURL,
                ruleSet: ruleSet,
                rulesConfigDirectoryURL: configDirURL
            )
            guard let summary = try conversion.previewSummary() else {
                return LibraryOpenOutcome(errorMessage: nil, pendingConditionConversion: nil)
            }
            if summary.needsUserConfirmation {
                return LibraryOpenOutcome(
                    errorMessage: summary.blockingReason,
                    pendingConditionConversion: PendingConditionConversionPlan(
                        rootURL: rootURL,
                        ruleSet: ruleSet,
                        rulesConfigDirectoryURL: configDirURL,
                        summary: summary
                    )
                )
            }
            try conversion.runIfNeeded()
            return LibraryOpenOutcome(errorMessage: nil, pendingConditionConversion: nil)
        } catch {
            log("Failed to prepare Library condition conversion", rootURL: rootURL, error: error)
            return LibraryOpenOutcome(
                errorMessage: "Library one-time conversion could not all complete: \(error.localizedDescription)",
                pendingConditionConversion: nil
            )
        }
    }

    static func confirmConditionConversion(plan: PendingConditionConversionPlan) -> String? {
        if let blocker = plan.summary.blockingReason {
            return blocker
        }
        guard !plan.summary.hasUnexpectedLoss else {
            return "Condition conversion blocked: unexpected condition losses detected."
        }
        let currentConfigDir = RuleLoader.currentBookPaths?.configDirectoryURL
        guard currentConfigDir == plan.rulesConfigDirectoryURL else {
            return "Rules Book changed while conversion review was open; reopen Library to review updated summary."
        }
        do {
            let conversion = SidecarConditionConversion(
                rootURL: plan.rootURL,
                ruleSet: plan.ruleSet,
                rulesConfigDirectoryURL: plan.rulesConfigDirectoryURL
            )
            if let latest = try conversion.previewSummary(), latest.hasUnexpectedLoss {
                return "Condition conversion blocked: unexpected condition losses detected on re-check."
            }
            try conversion.runIfNeeded()
            return nil
        } catch {
            return "Condition conversion failed: \(error.localizedDescription)"
        }
    }

    private func log(_ message: String, rootURL: URL, error: Error) {
        AppLogger.shared.error(.library, message, metadata: [
            "rootPath": rootURL.path,
            "error": error.localizedDescription
        ])
    }
}
