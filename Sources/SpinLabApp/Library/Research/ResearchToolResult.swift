import Foundation

/// The result of an analysis in a research update: SpinLab's own calculation, apart from everything an agent writes. A draft names only
/// the result's id (`toolResults`). SpinLab writes every field here from its own run on the values of the Datasets, so the page can
/// say which part was calculated and which part an AI wrote. It is the same for every analysis.
struct ResearchToolResult: Codable, Equatable, Sendable {
    /// The same values and version of the analysis always have the same one.
    var id: String
    var tool: String
    /// The name on a page.
    var title: String?
    var toolVersion: Int
    var sampleUID: String
    /// All of them, when the result is about several Samples.
    var sampleUIDs: [String]?
    var sample: String?
    var quantity: String
    var method: String
    /// What all its values share, for example "harmonic 3" and "temperature 30 K".
    var conditions: [String]?
    /// One word of the analysis for how much its answer is worth.
    var state: String
    /// The analysis's own words.
    var summary: [String]
    /// The formula and the paper of the method.
    var sources: [String]?
    /// The values that went in, as the analysis got them: the columns in the first line, `source` the Dataset of each row.
    var table: String?
    var datasets: [ResearchDatasetRef]?
}
