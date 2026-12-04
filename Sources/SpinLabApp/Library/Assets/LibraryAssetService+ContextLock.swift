import Foundation

// MARK: - Task 11 P2a — protection of a standardized Source until formal correction exists
//
// Changing workflow, channels or conditions after a Dataset was made would leave the Dataset and
// its Source disagreeing without a new revision. The formal correction is a later step (P2a-2).

extension LibraryAssetService {
    /// Any Dataset made from this Source, whatever its codec version or status.
    private func hasDatasetDependency(_ db: LibraryAssetDatabase, sourceID: String) throws -> Bool {
        try !db.query(
            """
            SELECT 1 AS present FROM asset_dependencies d JOIN assets a ON a.asset_id = d.consumer_asset_id
            WHERE d.upstream_asset_id = ? AND d.dependency_kind = 'dataset_source' AND a.kind = 'dataset' LIMIT 1;
            """,
            [.text(sourceID)]
        ).isEmpty
    }

    func requireUnlockedScientificContext(_ db: LibraryAssetDatabase, sourceID: String) throws {
        if try hasDatasetDependency(db, sourceID: sourceID) {
            throw LibraryAssetError.contextCorrectionRequiresDatasetRevision(sourceID)
        }
    }

    /// Whether workflow, channels and conditions of this Source are locked.
    func isScientificContextLocked(sourceID: String, rootURL: URL) throws -> Bool {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: fileManager) else {
            return false
        }
        return try hasDatasetDependency(db, sourceID: sourceID)
    }
}
