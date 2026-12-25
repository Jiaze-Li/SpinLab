import Foundation
@testable import SpinLabApp

/// Fixture access to `sample.json` and `batch.json`: tests put any record on disk, or look at what is there,
/// without the rules `SampleRecordStore` and `BatchRecordStore` apply to product code.
extension LibraryStore {
    func writeSampleChecked(_ sample: LibrarySample, to sampleURL: URL) throws {
        try writeJSONChecked(sample, to: sampleURL.appending(path: "sample.json"))
    }

    func decodeSample(from sampleJSONURL: URL) -> LibrarySample? {
        guard let data = try? Data(contentsOf: sampleJSONURL) else { return nil }
        return try? LibraryResultService.makeDecoder().decode(LibrarySample.self, from: data)
    }

    func writeBatchChecked(_ batch: LibraryBatch, to batchURL: URL) throws {
        try writeJSONChecked(batch, to: batchURL.appending(path: "batch.json"))
    }

    func decodeBatch(from batchJSONURL: URL) -> LibraryBatch? {
        guard let data = try? Data(contentsOf: batchJSONURL) else { return nil }
        return try? LibraryResultService.makeDecoder().decode(LibraryBatch.self, from: data)
    }
}
