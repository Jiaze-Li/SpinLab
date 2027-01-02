import Foundation

/// The result of an analysis tool in a research update: SpinLab's own calculation, apart from everything an agent writes. A
/// draft names only the result's id (`toolResults`). SpinLab writes every field here from the values of the Datasets and its
/// own recalculation, so the page can say which part was calculated and which part an AI wrote.
struct ResearchToolResult: Codable, Equatable, Sendable {
    struct Point: Codable, Equatable, Sendable {
        var angleDeg: Double
        var value: Double
        var error: Double?
        var device: String
        var dataset: ResearchDatasetRef
        var sampleUID: String? = nil
        var sample: String? = nil
        var groupLabel: String? = nil
        var variableValue: Double? = nil
    }

    /// The id the tool gave; the same points and tool version always have the same one.
    var id: String
    var tool: String
    var toolVersion: Int
    var sampleUID: String
    var sample: String?
    var quantity: String
    var harmonic: Int
    var method: String
    var unit: String
    var temperatureK: Double
    var currentRmsA: Double
    var frequencyHz: Double?
    /// `conclusion`, `leaning`, `candidate` or `cannotJudge`.
    var state: String
    /// The tool's own words.
    var summary: [String]
    var points: [Point]
    /// What a reader has to know about the points: values of the same kind that were not used, errors nobody can check.
    var notes: [String]
    /// Multi-sample tools (such as `compare`): every Sample UID covered, the controlled variable and shared substrate.
    var sampleUIDs: [String]? = nil
    var comparisonVariable: String? = nil
    var comparisonVariableUnit: String? = nil
    var substrate: String? = nil
}
