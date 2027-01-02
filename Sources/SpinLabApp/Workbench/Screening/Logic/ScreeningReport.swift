import Foundation

/// The answer to one question about many Samples, with every number it rests on.
package struct ScreeningReport: Codable, Equatable, Sendable {
    package var schema = "spinlab.screening/v1"
    /// Given by who keeps the report (`ScreeningRun`).
    package var id = ""
    package var question: String
    /// Every condition with the settings it used.
    package var conditions: [String]
    /// The Samples asked about; empty for all there are.
    package var askedSamples: [String]
    package var comparedWithin: String
    /// "done", "partial" (a measurement could not be read) or "nothingToScreen".
    package var state: String
    package var counts: [String: Int]
    /// The data: every Dataset used, with its revision.
    package var datasets: [String: Int]
    package var matches: [ScreeningSampleResult]
    package var cannotJudge: [ScreeningSampleResult]
    package var nonMatches: [ScreeningSampleResult]
    package var notes: [String]
}
