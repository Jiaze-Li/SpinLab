import Foundation
import SpinLabCore

@MainActor extension LibraryFeatureStore {

    /// Read-only: scans the Library files without creating, migrating or
    /// rewriting anything. Returns nil when no usable Library Root exists.
    func loadExistingDrawersIndexForCurrentRoot() -> LibraryIndex? {
        guard let rootPath = librarySettings.rootPath else {
            libraryReadIssues = []
            return nil
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        let scan = libraryStore.scanIndexFromFilesystem(rootURL: rootURL)
        guard scan.rootExists else {
            libraryReadIssues = []
            libraryRootVerificationMessage = "Library Root not found: \(rootPath). Nothing was created or changed."
            libraryRootVerificationPath = rootPath
            return nil
        }
        libraryReadIssues = scan.issues
        if !scan.issues.isEmpty {
            libraryRootVerificationMessage = "\(scan.issues.count) unreadable Library file(s) were skipped. Nothing was modified."
            libraryRootVerificationPath = rootPath
        }
        return scan.index
    }

    func syncLibraryFromFilesForCurrentRoot(offerRecovery: Bool = false) -> SyncLibraryFromFilesOutcome? {
        guard let rootPath = librarySettings.rootPath else {
            libraryRootVerificationMessage = "No Library Root selected."
            return nil
        }

        let rootURL = URL(fileURLWithPath: rootPath)
        let previousIndex = libraryStore.loadIndex(from: rootURL)
        let checked = libraryStore.syncIndexFromFilesystemChecked(rootURL: rootURL)
        guard checked.persisted else {
            if offerRecovery, checked.recoverable {
                libraryReadIssues = checked.issues
                libraryIndexRecoveryRootPath = rootPath
                libraryRootVerificationMessage = "The saved index is damaged. Nothing was changed. Confirm recovery to rebuild it from the Library files."
                libraryRootVerificationPath = rootPath
                return nil
            }
            libraryReadIssues = checked.issues
            let shown = checked.issues.prefix(3).joined(separator: "; ")
            libraryRootVerificationMessage = "File sync stopped: \(checked.issues.count) item(s) could not be read (\(shown)). The saved index was not changed."
            libraryRootVerificationPath = rootPath
            return nil
        }
        libraryReadIssues = []
        let syncedIndex = checked.index

        let previousSamplesByID = Dictionary(uniqueKeysWithValues: (previousIndex?.samples ?? []).map { ($0.id, $0) })
        let syncedSamplesByID = Dictionary(uniqueKeysWithValues: syncedIndex.samples.map { ($0.id, $0) })
        let previousIDs = Set(previousSamplesByID.keys)
        let syncedIDs = Set(syncedSamplesByID.keys)
        let addedCount = syncedIDs.subtracting(previousIDs).count
        let removedCount = previousIDs.subtracting(syncedIDs).count
        let updatedCount = previousIDs.intersection(syncedIDs).reduce(into: 0) { partialResult, id in
            if previousSamplesByID[id] != syncedSamplesByID[id] {
                partialResult += 1
            }
        }

        return SyncLibraryFromFilesOutcome(
            rootPath: rootPath,
            syncedIndex: syncedIndex,
            summaryMessage: "File sync complete: \(syncedIndex.samples.count) samples (+\(addedCount) / -\(removedCount) / ~\(updatedCount))."
        )
    }

    /// Confirmed recovery of a damaged index (backup first, verify, then rebuild).
    func recoverLibraryIndexForCurrentRoot() -> SyncLibraryFromFilesOutcome? {
        libraryIndexRecoveryRootPath = nil
        guard let rootPath = librarySettings.rootPath else {
            libraryRootVerificationMessage = "No Library Root selected."
            return nil
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        do {
            let recovery = try libraryStore.recoverIndexFromFilesystem(rootURL: rootURL)
            libraryReadIssues = []
            return SyncLibraryFromFilesOutcome(
                rootPath: rootPath,
                syncedIndex: recovery.index,
                summaryMessage: "Index rebuilt from files: \(recovery.index.samples.count) samples. The damaged index was kept as \(recovery.backupURL.lastPathComponent). Index-only metadata could not be recovered."
            )
        } catch {
            libraryReadIssues = (error as? LibraryIndexSyncError)?.issues ?? [error.localizedDescription]
            libraryRootVerificationMessage = "Recovery stopped: \(error.localizedDescription)"
            libraryRootVerificationPath = rootPath
            return nil
        }
    }

    func backfillSidecarsForCurrentRoot() -> LibraryStore.BackfillSidecarsResult? {
        guard let rootPath = librarySettings.rootPath else {
            libraryRootVerificationMessage = "No Library Root selected."
            return nil
        }
        let rootURL = URL(fileURLWithPath: rootPath)
        let result = librarySidecarService.recomputeAllMeasurementSidecars(rootURL: rootURL)
        appliedMeasurementsCacheBySampleID.removeAll()
        refreshSelectedDrawerAppliedMeasurementsIfNeeded()
        return result
    }
}
