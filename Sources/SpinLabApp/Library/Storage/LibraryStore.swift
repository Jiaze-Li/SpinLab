import Foundation
import SpinLabCore

final class LibraryStore {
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
    var directoryEntriesCache: [String: DirectoryEntriesCacheEntry] = [:]
    var decodedBatchCache: [String: DecodedBatchCacheEntry] = [:]
    var decodedSampleCache: [String: DecodedSampleCacheEntry] = [:]

    var changeLogs: LibraryChangeLogStore { LibraryChangeLogStore(store: self) }
}
