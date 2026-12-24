import Foundation
import SpinLabCore

final class LibraryStore {
    struct BackfillSidecarsResult: Equatable {
        var createdSidecarCount: Int
        var updatedSidecarCount: Int
        var failedSidecarCount: Int
    }

    struct DirectoryEntriesCacheEntry {
        let modificationDate: Date?
        let entries: [URL]
    }

    struct DecodedBatchCacheEntry {
        let modificationDate: Date?
        let batch: LibraryBatch?
    }

    struct DecodedSampleCacheEntry {
        let modificationDate: Date?
        let sample: LibrarySample?
    }

    let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }
    let logger = AppLogger.shared
    let xlsxSyncService = LibraryXLSXSyncService()
    var directoryEntriesCache: [String: DirectoryEntriesCacheEntry] = [:]
    var decodedBatchCache: [String: DecodedBatchCacheEntry] = [:]
    var decodedSampleCache: [String: DecodedSampleCacheEntry] = [:]
}
