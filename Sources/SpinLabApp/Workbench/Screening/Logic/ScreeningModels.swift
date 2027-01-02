import Foundation

/// What a screening looks at: the values SpinLab extracted from one Sample under one measurement condition. All its devices
/// are together, so a condition can compare them. Plain values; where they come from is the source's business
/// (`ScreeningRun`), and a condition never reads a file or computes a value of its own.
package struct ScreeningGroup: Sendable {
    package var temperatureK: Double
    package var currentRmsA: Double
    /// nil when the measurement did not record it: its sweeps are then not confirmed to share one.
    package var frequencyHz: Double?
    package var values: [ScreeningValue]
    /// The same sweeps with what tells a usable loop from an unusable one; only loops that have a WA value.
    package var loops: [ScreeningLoop] = []

    package init(temperatureK: Double, currentRmsA: Double, frequencyHz: Double?, values: [ScreeningValue], loops: [ScreeningLoop] = []) {
        (self.temperatureK, self.currentRmsA, self.frequencyHz, self.values, self.loops) = (temperatureK, currentRmsA, frequencyHz, values, loops)
    }
}

/// One sweep of one harmonic with its two values and its quality, all in ohm.
package struct ScreeningLoop: Codable, Equatable, Sendable {
    /// What tells a usable loop from an unusable one; nil where the source cannot say it.
    package struct Quality: Codable, Equatable, Sendable {
        /// The HFE value, also where only noise keeps the loop from counting as saturated.
        package var hfe: Double?
        /// The standard error of `hfe`.
        package var hfeError: Double?
        /// The noise of a single point.
        package var noise: Double?
        /// The change from zero to the largest field that has the same sign on both sides.
        package var even: Double?

        package init(hfe: Double?, hfeError: Double?, noise: Double?, even: Double?) {
            (self.hfe, self.hfeError, self.noise, self.even) = (hfe, hfeError, noise, even)
        }
    }

    package var harmonic: Int
    package var device: String
    package var angleDeg: Double?
    package var waOhm: Double
    package var quality: Quality
    package var datasetID: String
    package var datasetRevision: Int

    package init(harmonic: Int, device: String, angleDeg: Double?, waOhm: Double, quality: Quality, datasetID: String, datasetRevision: Int) {
        (self.harmonic, self.device, self.angleDeg, self.waOhm) = (harmonic, device, angleDeg, waOhm)
        (self.quality, self.datasetID, self.datasetRevision) = (quality, datasetID, datasetRevision)
    }
}

/// One extracted value of one sweep, or the reason there is none.
package struct ScreeningValue: Codable, Equatable, Sendable {
    /// `R_AHE` (in ohm, V_AHE / I_rms for every harmonic).
    package var quantity: String
    package var harmonic: Int
    /// "HFE" or "WA".
    package var method: String
    package var device: String
    package var angleDeg: Double?
    package var value: Double?
    package var absent: String?
    package var unit: String
    package var datasetID: String
    package var datasetRevision: Int

    package init(
        quantity: String, harmonic: Int, method: String, device: String, angleDeg: Double?, value: Double?, absent: String?, unit: String,
        datasetID: String, datasetRevision: Int
    ) {
        (self.quantity, self.harmonic, self.method, self.device, self.angleDeg) = (quantity, harmonic, method, device, angleDeg)
        (self.value, self.absent, self.unit, self.datasetID, self.datasetRevision) = (value, absent, unit, datasetID, datasetRevision)
    }
}

/// "cannotJudge" is never the same as "no": something needed was not measured or has no value.
package enum ScreeningVerdict: String, Codable, Sendable { case yes, no, cannotJudge }

/// The score of one Sample from a condition that gives one.
struct ScreeningScore: Sendable {
    /// nil when no group could be scored; `bucket` says why.
    var score: Double?
    var breakdown: HigherOrderScoreBreakdown?
    var bucket: ScreeningBucket
    var strategy: String
}

/// What one condition says about one group.
package struct ScreeningFinding: Codable, Equatable, Sendable {
    /// `ScreeningCondition.text`.
    package var condition: String
    package var verdict: ScreeningVerdict
    /// One line for a reader: the number that decided, or what is missing.
    package var because: String
    /// True when too little was measured under this condition to ask at all (one angle only). Such a group does not keep a
    /// Sample from being judged by its other groups.
    package var nothingToCompare = false
    /// For a `yes` of a condition that weighs the error: the difference it rests on, in units of its error.
    package var differenceInErrors: Double?
    /// The loops such a condition judged, with their quality.
    package var loops: [ScreeningLoop]?
    /// Continuous score (0...100) and breakdown emitted by scoring conditions such as `scorehigher`.
    package var score: Double?
    package var scoreBreakdown: HigherOrderScoreBreakdown?
    package var bucket: ScreeningBucket?
    package var strategy: String?
}

/// One Sample's answer, with every number it rests on.
package struct ScreeningSampleResult: Codable, Equatable, Sendable {
    package struct Group: Codable, Equatable, Sendable {
        package var temperatureK: Double
        package var currentRmsA: Double
        package var frequencyHz: Double?
        package var verdict: ScreeningVerdict
        package var findings: [ScreeningFinding]
        package var values: [ScreeningValue]
        /// SpinLab's own figures of these sweeps, relative to the folder of the run; only for a group that meets the question.
        package var figures: [String] = []
    }

    package var sampleUID: String
    package var sample: String
    package var batchID: String
    package var substrate: String
    package var verdict: ScreeningVerdict
    package var because: [String]
    /// The most angles with a value under one condition that counts for the verdict, and how many of them were measured more than once.
    package var angles: Int
    package var anglesRepeated: Int
    package var groups: [Group]
    /// What to keep in mind about a match; nil when there is nothing, or when no condition weighs the error.
    package var caveats: [String]?
    /// Optional continuous score, breakdown, structural bucket and strategy name (set only by scoring conditions).
    package var score: Double?
    package var scoreBreakdown: HigherOrderScoreBreakdown?
    package var bucket: ScreeningBucket?
    package var strategy: String?
}
