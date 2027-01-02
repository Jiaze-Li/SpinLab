import Foundation

/// The result of an analysis tool in a research update: SpinLab's own calculation, apart from everything an agent writes. A
/// draft names only the result's id (`toolResults`). SpinLab writes every field here from the values of the Datasets and its
/// own recalculation, so the page can say which part was calculated and which part an AI wrote.
struct ResearchToolResult: Codable, Equatable, Sendable {
    struct Point: Codable, Equatable, Sendable {
        /// nil for a device whose name gives no angle.
        var angleDeg: Double?
        /// For a result that follows the temperature; otherwise the result has it.
        var temperatureK: Double? = nil
        /// For a result of several harmonics; otherwise the result has it.
        var harmonic: Int? = nil
        var value: Double
        var error: Double?
        var device: String
        var dataset: ResearchDatasetRef
    }

    /// The id the tool gave; the same points and tool version always have the same one.
    var id: String
    var tool: String
    /// The name of the analysis on a page; nil in results saved before v7.92.
    var title: String? = nil
    var toolVersion: Int
    var sampleUID: String
    var sample: String?
    var quantity: String
    /// nil when the points are of several harmonics.
    var harmonic: Int?
    var method: String
    var unit: String
    /// nil when the points follow the temperature.
    var temperatureK: Double?
    var currentRmsA: Double
    var frequencyHz: Double?
    /// One word of the tool for how much its answer is worth.
    var state: String
    /// The tool's own words.
    var summary: [String]
    var points: [Point]
    /// What a reader has to know about the points: values of the same kind that were not used, errors nobody can check.
    var notes: [String]
    /// The formula and the paper of the method; nil in results saved before v7.92.
    var sources: [String]? = nil
}
