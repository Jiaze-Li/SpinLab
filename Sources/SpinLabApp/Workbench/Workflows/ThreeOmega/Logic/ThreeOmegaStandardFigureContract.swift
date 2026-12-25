import Foundation

/// The JSON of the standard 3ω figure set (#666 part B): the `figures`, `coverage`, `inputs` and `samples` sections
/// are Contract v1 of the research topic update (plan comment on #666), field for field. Unknown values are `null`,
/// never guessed. One place for the shape; `ThreeOmegaStandardFigureSet` fills it and `ThreeOmegaStandardFigureRun`
/// writes it next to the images.
enum ThreeOmegaStandardFigureContract {
    static let schemaName = "spinlab.inbox-agent.analyze-figures/v1"
    static let dataSchemaName = "spinlab.figure-data/v1"

    struct DatasetRef: Codable, Hashable, Sendable {
        var id: String
        var revision: Int?
    }

    struct Conditions: Codable, Hashable, Sendable {
        var currentRmsA: Double?
        var frequencyHz: Double?
        /// How the numbers drawn were extracted ("HFE" for every fit-based number).
        var method: String?
        /// Set by every loop figure (`ThreeOmegaMeasuredCondition`).
        var group: ResearchConditionGroup? = nil
    }

    struct Figure: Codable, Hashable, Sendable {
        var id: String
        /// "loopOverlay", "raheVsT" or "hcVsT".
        var kind: String
        /// "raw", "processed" or "fit".
        var view: String
        var sampleUID: String
        var harmonic: Int
        var temperatureK: Double?
        /// Set by figures of the old form (one device compared with the 0° device); nil in a batch figure.
        var referenceDevice: String?
        var device: String?
        /// Every device drawn in the figure (a batch figure); nil in a figure of the old form.
        var devices: [String]? = nil
        var conditions: Conditions
        var datasets: [DatasetRef]
        /// The most sweeps any one device contributes to this figure (all of them are drawn).
        var repeats: Int
        var unit: String
        var caption: String
        /// Relative to the folder the report is in.
        var image: String
        var data: String
        var width: Int
        var height: Int
        var featured: Bool
    }

    struct CoverageRow: Codable, Hashable, Sendable {
        var sampleUID: String
        var temperatureK: Double?
        var harmonic: Int
        var device: String?
        var referenceDevice: String?
        /// The devices measured at this temperature (a batch row has no single `device`); nil in a row of the old form.
        var devices: [String]? = nil
        /// "drawn", "missingHarmonic", "readFailure", "fitFailure" (fit view asked for), "notComparable" or "ambiguous"
        /// ("missingReference" only in updates saved in the old form).
        var state: String
        var reason: String
        var figures: [String]
    }

    struct InputItem: Codable, Hashable, Sendable {
        var datasetID: String?
        var sourceID: String?
        var sampleUID: String?
        /// "analyzed", "excluded" or "failed".
        var status: String
        var reasons: [String]
    }

    struct Inputs: Codable, Hashable, Sendable {
        var selected = 0
        var analyzed = 0
        var excluded = 0
        var failed = 0
        var items: [InputItem] = []
    }

    struct SampleInfo: Codable, Hashable, Sendable {
        var uid: String
        var name: String
        var batch: String
        var substrate: String
        /// The id the Library page uses: the Sample record's `id`. Null when the Sample record cannot be read.
        var webSampleID: String?
    }

    /// Files and bytes of one run, and what the same run would cost for a larger selection.
    struct Budget: Codable, Hashable, Sendable {
        struct Part: Codable, Hashable, Sendable {
            var images = 0
            var imageBytes = 0
            var dataBytes = 0
        }
        var actual = Part()
        var byKind: [String: Part] = [:]
        /// 20 Samples × 3 temperatures × 3 harmonics, at this run's average size per figure.
        var projected = Projection()
    }

    struct Projection: Codable, Hashable, Sendable {
        var basis = "20 Samples x 3 temperatures x 3 harmonics, all devices of a Sample together, every view asked for, plus R_AHE(T) and Hc(T) per Sample and harmonic when asked for"
        var loopFigures = 0
        var versusTemperatureFigures = 0
        var images = 0
        var bytes = 0
    }

    struct Report: Codable, Sendable {
        var schema = ThreeOmegaStandardFigureContract.schemaName
        /// "done", "partial" (an input could not be read, or a row of the coverage is a failure) or "nothingToDraw".
        var state: String
        var views: [String]
        var inputs: Inputs
        var samples: [SampleInfo]
        var figures: [Figure]
        var coverage: [CoverageRow]
        var budget = Budget()
        /// The contact sheet pages (one picture of many figures), relative to the folder the report is in.
        var contactSheets: [String] = []
        /// What the reader should know that no single figure or row says.
        var notes: [String] = []
        var elapsedSeconds: Double = 0
    }

    // MARK: Curve values of one figure (`<figureID>.json`)

    struct Curve: Codable, Hashable, Sendable {
        /// "sweep" (a measured loop branch), "hfe" (the extrapolation lines) or "point" (one value per sweep).
        var role: String
        var label: String
        var device: String?
        var datasetID: String?
        var revision: Int?
        /// "up" or "down" (field direction) for a sweep; "positive" / "negative" for an HFE line.
        var branch: String?
        /// Contiguous run of the branch (more than one when the field is swept through more than two half-loops).
        var run: Int?
        var x: [Double]
        var y: [Double]
    }

    struct FigureData: Codable, Hashable, Sendable {
        var schema = ThreeOmegaStandardFigureContract.dataSchemaName
        var figureID: String
        var kind: String
        var view: String
        /// SI, as stored: the field in T, resistances in ohm, Hc in T, temperature in K.
        var units: [String: String]
        var curves: [Curve]
        /// One line per sweep drawn: who, which Dataset and revision, the numbers it gives.
        var sweeps: [SweepFacts]
        /// Values that do not exist (HFE of a loop without a saturated branch, Hc with no single crossing): stay absent.
        var absent: [String]
        var notes: [String]
        var harmonicReport: ThreeOmegaHarmonicReport? = nil
    }

    struct SweepFacts: Codable, Hashable, Sendable {
        var datasetID: String
        var revision: Int?
        var device: String?
        var temperatureK: Double
        var currentRmsA: Double
        var frequencyHz: Double?
        var raheHFEOhm: Double?
        /// The window average, a cross-check only: never drawn in place of a missing HFE.
        var raheWAOhm: Double?
        var hcT: Double?
        var warnings: [String]
    }
}
