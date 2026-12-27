import Foundation

/// Says whether the stored files of one Source or Dataset are still the registered ones, without decoding them.
struct StoredFileCheck {
    let service: LibraryAssetService

    /// Why they are not; nil when every size and digest matches.
    func damage(assetID: String, rootURL: URL) throws -> String? {
        try service.requireV2(rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: service.fileManager),
              let record = try service.assetRecord(db, id: assetID) else {
            throw LibraryAssetError.assetNotFound(assetID)
        }
        do {
            try service.verifyFiles(record.files, relativeDirectory: record.storageRelPath, rootURL: rootURL)
            return nil
        } catch let LibraryAssetError.datasetCorrupt(reason) {
            return reason
        }
    }
}
