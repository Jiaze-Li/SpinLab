import Foundation

/// The answer to one question about many Samples, with every number it rests on.
struct ScreeningReport: Codable, Equatable, Sendable {
    var schema = "spinlab.screening/v1"
    /// Given by who keeps the report (`ScreeningRun`).
    var id = ""
    var question: String
    /// Every condition with the settings it used.
    var conditions: [String]
    /// The Samples asked about; empty for all there are.
    var askedSamples: [String]
    var comparedWithin: String
    /// "done", "partial" (a measurement could not be read) or "nothingToScreen".
    var state: String
    var counts: [String: Int]
    /// The data: every Dataset used, with its revision.
    var datasets: [String: Int]
    var matches: [ScreeningSampleResult]
    var cannotJudge: [ScreeningSampleResult]
    var nonMatches: [ScreeningSampleResult]
    var notes: [String]
}
