import Foundation

/// What a screening looks at: the values SpinLab extracted from one Sample under one measurement condition. All its devices
/// are together, so a condition can compare them. Plain values; where they come from is the source's business
/// (`ScreeningRun`), and a condition never reads a file or computes a value of its own.
struct ScreeningGroup: Sendable {
    var temperatureK: Double
    var currentRmsA: Double
    /// nil when the measurement did not record it: its sweeps are then not confirmed to share one.
    var frequencyHz: Double?
    var values: [ScreeningValue]
    /// The same sweeps with what tells a usable loop from an unusable one; only loops that have a WA value.
    var loops: [ScreeningLoop] = []
}

/// One sweep of one harmonic with its two values and its quality, all in ohm.
struct ScreeningLoop: Codable, Equatable, Sendable {
    /// What tells a usable loop from an unusable one; nil where the source cannot say it.
    struct Quality: Codable, Equatable, Sendable {
        /// The HFE value, also where only noise keeps the loop from counting as saturated.
        var hfe: Double?
        /// The standard error of `hfe`.
        var hfeError: Double?
        /// The noise of a single point.
        var noise: Double?
        /// The change from zero to the largest field that has the same sign on both sides.
        var even: Double?
    }

    var harmonic: Int
    var device: String
    var angleDeg: Double?
    var waOhm: Double
    var quality: Quality
    var datasetID: String
    var datasetRevision: Int
}

/// One extracted value of one sweep, or the reason there is none.
struct ScreeningValue: Codable, Equatable, Sendable {
    /// `R_AHE` (in ohm, V_AHE / I_rms for every harmonic).
    var quantity: String
    var harmonic: Int
    /// "HFE" or "WA".
    var method: String
    var device: String
    var angleDeg: Double?
    var value: Double?
    var absent: String?
    var unit: String
    var datasetID: String
    var datasetRevision: Int
}

/// "cannotJudge" is never the same as "no": something needed was not measured or has no value.
enum ScreeningVerdict: String, Codable, Sendable { case yes, no, cannotJudge }

/// The score of one Sample from a condition that gives one.
struct ScreeningScore: Sendable {
    /// nil when no group could be scored; `bucket` says why.
    var score: Double?
    var breakdown: HigherOrderScoreBreakdown?
    var bucket: ScreeningBucket
    var strategy: String
}

/// What one condition says about one group.
struct ScreeningFinding: Codable, Equatable, Sendable {
    /// `ScreeningCondition.text`.
    var condition: String
    var verdict: ScreeningVerdict
    /// One line for a reader: the number that decided, or what is missing.
    var because: String
    /// True when too little was measured under this condition to ask at all (one angle only). Such a group does not keep a
    /// Sample from being judged by its other groups.
    var nothingToCompare = false
    /// For a `yes` of a condition that weighs the error: the difference it rests on, in units of its error.
    var differenceInErrors: Double?
    /// The loops such a condition judged, with their quality.
    var loops: [ScreeningLoop]?
    /// Continuous score (0...100) and breakdown emitted by scoring conditions such as `scorehigher`.
    var score: Double?
    var scoreBreakdown: HigherOrderScoreBreakdown?
    var bucket: ScreeningBucket?
    var strategy: String?
}

/// One Sample's answer, with every number it rests on.
struct ScreeningSampleResult: Codable, Equatable, Sendable {
    struct Group: Codable, Equatable, Sendable {
        var temperatureK: Double
        var currentRmsA: Double
        var frequencyHz: Double?
        var verdict: ScreeningVerdict
        var findings: [ScreeningFinding]
        var values: [ScreeningValue]
        /// SpinLab's own figures of these sweeps, relative to the folder of the run; only for a group that meets the question.
        var figures: [String] = []
    }

    var sampleUID: String
    var sample: String
    var batchID: String
    var substrate: String
    var verdict: ScreeningVerdict
    var because: [String]
    /// The most angles with a value under one condition that counts for the verdict, and how many of them were measured more than once.
    var angles: Int
    var anglesRepeated: Int
    var groups: [Group]
    /// What to keep in mind about a match; nil when there is nothing, or when no condition weighs the error.
    var caveats: [String]?
    /// Optional continuous score, breakdown, structural bucket and strategy name (set only by scoring conditions).
    var score: Double?
    var scoreBreakdown: HigherOrderScoreBreakdown?
    var bucket: ScreeningBucket?
    var strategy: String?
}
