import Foundation
import SpinLabDomain

/// Reads the table of a stored Source that has no Dataset, for its raw-value plots only. The bytes go through the same
/// loader the standardizer uses; what the standardizer refused stays refused, and nothing is written.
struct StoredSourceTableReader {
    let service: LibraryAssetService

    /// Archive discovery must not assign previously imported bytes to a new owner based on a different path.
    func verifiedSourceIDs(sha256: String, rootURL: URL) throws -> Set<String> {
        try service.requireV2(rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: service.fileManager) else {
            return []
        }
        let rows = try db.query("SELECT asset_id FROM assets WHERE kind = 'source' AND sha256 = ?", [.text(sha256)])
        var ids = Set<String>()
        for row in rows {
            guard let id = row.string("asset_id"),
                  try AssetHashing.sha256Hex(service.readSource(db, sourceID: id, rootURL: rootURL).bytes) == sha256 else {
                throw LibraryAssetError.sourceUnavailable("The stored Source does not match the archive.")
            }
            ids.insert(id)
        }
        return ids
    }

    /// Reads the stored copy back and says whether it holds exactly these bytes.
    func holds(sha256: String, sourceID: String, rootURL: URL) throws -> Bool {
        try AssetHashing.sha256Hex(content(sourceID: sourceID, rootURL: rootURL).bytes) == sha256
    }

    private func content(sourceID: String, rootURL: URL) throws -> SourceContent {
        try service.requireV2(rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        guard let db = try LibraryAssetDatabase.open(rootURL: rootURL, createIfMissing: false, fileManager: service.fileManager) else {
            throw LibraryAssetError.assetNotFound(sourceID)
        }
        return try service.readSource(db, sourceID: sourceID, rootURL: rootURL)
    }

    func load(sourceID: String, rootURL: URL) throws -> LoadedMeasurement {
        let content = try content(sourceID: sourceID, rootURL: rootURL)
        let name = content.originalFileName
        switch (name as NSString).pathExtension.lowercased() {
        case "lvm":
            // The adapter refuses wide layouts; the loader itself reads every column of them.
            return try MeasurementTableAdapterSupport.withTemporaryFile(bytes: content.bytes, originalFileName: name) {
                try ZurichLVMLoader().load(fileURL: $0)
            }
        case "dat": return try PPMSDATStandardizationAdapter().load(sourceBytes: content.bytes, originalFileName: name)
        case "csv": return try DelimitedTextStandardizationAdapter().load(sourceBytes: content.bytes, originalFileName: name)
        default: throw StandardizationRejected(code: "no_adapter", detail: "no table reader for this file type")
        }
    }
}
