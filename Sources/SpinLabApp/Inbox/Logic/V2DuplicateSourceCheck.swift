import Foundation

/// Whether a pending file's bytes are already stored as a Source of a target Sample.
/// A failed read or lookup is `unknown`, never "no duplicate" (#349).
enum V2DuplicateSourceCheck: Equatable, Sendable {
    case noDuplicate
    /// `hasStandardizedDataset`: one of these Sources already produced a dataset for the Sample.
    case duplicate(sources: [AssetRecord], hasStandardizedDataset: Bool)
    case unknown(reason: String)

    /// Reads and hashes the file once, then looks it up for every Sample. Does file IO: call off the main thread.
    static func evaluate(
        fileURL: URL, sampleUIDs: [String], rootURL: URL, service: LibraryAssetService
    ) -> [String: V2DuplicateSourceCheck] {
        let sha: String
        do {
            sha = AssetHashing.sha256Hex(try Data(contentsOf: fileURL))
        } catch {
            let failure = V2DuplicateSourceCheck.unknown(reason: "the file could not be read: \(error.localizedDescription)")
            return Dictionary(uniqueKeysWithValues: sampleUIDs.map { ($0, failure) })
        }
        var results: [String: V2DuplicateSourceCheck] = [:]
        for uid in sampleUIDs {
            do {
                let sources = try service.findSources(sha256: sha, ownedBySampleUID: uid, rootURL: rootURL)
                if sources.isEmpty {
                    results[uid] = .noDuplicate
                    continue
                }
                let ids = Set(sources.map(\.id))
                let summaries = try service.sourceStatusSummaries(forSampleUID: uid, rootURL: rootURL)
                let standardized = summaries.contains { ids.contains($0.sourceID) && $0.datasetCount > 0 }
                results[uid] = .duplicate(sources: sources, hasStandardizedDataset: standardized)
            } catch {
                results[uid] = .unknown(reason: "the Library asset index could not be read: \(error.localizedDescription)")
            }
        }
        return results
    }
}
