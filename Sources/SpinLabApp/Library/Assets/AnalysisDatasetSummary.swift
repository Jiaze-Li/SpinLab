import Foundation

/// One selectable standard Dataset, listed without decoding any matrix.
struct AnalysisDatasetSummary: Equatable, Sendable {
    let datasetID: String
    let sourceID: String
    let sampleUID: String
    let originalFileName: String
    let channelIDs: [String]
    /// Display facts of the owning Sample, read once per Sample; never used as identity.
    let sampleDisplayName: String
    let batchID: String
    let substrate: String
    /// The owner Sample's key (`sample.id`); never identity.
    var sampleKey: String = ""
}
