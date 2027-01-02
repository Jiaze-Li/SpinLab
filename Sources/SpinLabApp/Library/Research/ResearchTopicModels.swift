import Foundation

/// Research Topic and Research Update records, Contract v1 (#666, specs/03_DATA_MODEL.md "Research Topics").
///
/// The same JSON is stored in the Library (`records/research/<topicID>/…`) and, later, shown on the web
/// (`public/research/<topicID>/…`). Unknown values are `nil`, never guessed. A stored update is never changed.
enum ResearchContract {
    static let topicSchema = "spinlab.research-topic/v1"
    static let updateSchema = "spinlab.research-update/v1"
    static let draftSchema = "spinlab.research-draft/v1"
    static let figureSetSchema = "spinlab.research-figure-set/v1"
    static let listSchema = "spinlab.research-topic-list/v1"
    static let showSchema = "spinlab.research-topic-show/v1"
    static let saveSchema = "spinlab.research-save/v1"
}

struct ResearchTopic: Codable, Equatable, Sendable {
    var schema = ResearchContract.topicSchema
    var id: String
    var title: String
    var question: String
    var createdAt: String
    var updateIDs: [String]
}

/// A draft may leave the revision out when SpinLab computes the number (the save writes it); a stored update always has it.
struct ResearchDatasetRef: Codable, Equatable, Hashable, Sendable {
    var id: String
    var revision: Int?
}

/// A claim of this update or of an earlier one of the same topic. `updateID == nil` in a draft means "this update";
/// a stored update always names it.
struct ResearchClaimRef: Codable, Equatable, Hashable, Sendable {
    var updateID: String?
    var claimID: String
    /// In a synthesis, for a claim of an earlier update: that nobody looked at it again, or what was looked at (`ResearchCarryOver`).
    var note: String? = nil
}

enum ResearchUpdateKind: String, Codable, Sendable { case newMeasurement, recomputation, correction }
enum ResearchClaimState: String, Codable, Sendable { case supported, uncertain, conflicting, withdrawn }
enum ResearchClaimChange: String, Codable, Sendable { case new, supports, revises, overturns }

struct ResearchAuthor: Codable, Equatable, Sendable {
    var kind: String
    var name: String
}

struct ResearchClaim: Codable, Equatable, Sendable {
    var id: String
    var text: String
    var state: ResearchClaimState
    var change: ResearchClaimChange
    var against: [ResearchClaimRef] = []
    var scope: String?
    var limits: [String] = []
    var counterEvidence: [String] = []
    var evidence: [String] = []
}

struct ResearchConflict: Codable, Equatable, Sendable {
    var text: String
    var claims: [ResearchClaimRef]
}

struct ResearchSynthesis: Codable, Equatable, Sendable {
    var known: [ResearchClaimRef] = []
    var uncertain: [ResearchClaimRef] = []
    var conflicts: [ResearchConflict] = []
    var next: [String] = []
}

/// How SpinLab computed an evidence number itself (#692): the signal it was read from and the version of the calculation.
struct ResearchEvidenceComputation: Codable, Equatable, Sendable {
    var signal: String
    var algorithm: Int
}

struct ResearchEvidence: Codable, Equatable, Sendable {
    var id: String
    var sampleUID: String
    var sample: String?
    var device: String?
    var harmonic: Int?
    var temperatureK: Double?
    var currentRmsA: Double?
    var frequencyHz: Double?
    var datasets: [ResearchDatasetRef]
    var quantity: String?
    var method: String?
    var value: Double?
    var unit: String?
    var parameters: [String: String] = [:]
    var figures: [String] = []
    /// Written by SpinLab only, when it filled the value, unit and conditions from the Dataset. Without it the numbers are
    /// what the agent entered and nobody checked them (also every number of an update saved before the field existed).
    var computed: ResearchEvidenceComputation? = nil
}

extension ResearchEvidence {
    /// Who the number is from, in the words the web page uses (`evidenceSource` in topics-claims.js); nil for an item without one.
    var numberSource: String? {
        if let computed { return "Computed by SpinLab · algorithm \(computed.algorithm) · signal \(computed.signal)" }
        return quantity == nil && value == nil ? nil : "Entered by the agent, not verified"
    }
}

struct ResearchSample: Codable, Equatable, Sendable {
    var uid: String
    var name: String?
    var batch: String?
    var substrate: String?
    var webSampleID: String?
}

extension ResearchSample {
    init(_ sample: LibrarySample, uid: String) {
        self.init(uid: uid, name: sample.displayName, batch: sample.batchId, substrate: sample.substrateDisplay, webSampleID: sample.id)
    }
}

enum ResearchInputStatus: String, Codable, Sendable { case analyzed, excluded, failed }

struct ResearchInputItem: Codable, Equatable, Sendable {
    var datasetID: String?
    var sourceID: String?
    var sampleUID: String?
    var status: ResearchInputStatus
    var reasons: [String] = []
}

struct ResearchInputs: Codable, Equatable, Sendable {
    var selected = 0
    var analyzed = 0
    var excluded = 0
    var failed = 0
    var items: [ResearchInputItem] = []
}

enum ResearchFigureKind: String, Codable, Sendable { case loopOverlay, raheVsT, hcVsT }
enum ResearchFigureView: String, Codable, Sendable { case raw, processed, fit }

struct ResearchFigureConditions: Codable, Equatable, Sendable {
    var currentRmsA: Double?
    var frequencyHz: Double?
    var method: String?
    /// Which condition of its Sample the figure shows; nil in an update saved before it was recorded.
    var group: ResearchConditionGroup? = nil
}

/// One measured condition of a Sample as Workbench grouped it. Every figure of the condition carries the same values, whatever
/// its harmonic; the figure's own temperature and current are the means of its own sweeps and may differ slightly.
struct ResearchConditionGroup: Codable, Hashable, Sendable {
    var temperatureK: Double
    /// The temperature under which a table of several Samples lists the condition. For display only: it says nothing about
    /// which loops can be compared.
    var columnTemperatureK: Double
    /// The excitation, the same at every temperature the Sample was measured at with it.
    var currentRmsA: Double
    var frequencyHz: Double?
}

/// Where a figure came from (#693). Optional in Contract v1: an update saved before it existed has none and stays readable.
/// `source` is `spinlab` for a figure that SpinLab drew from a Dataset (`tool` is the command, `method` and `parameters` say
/// how, `datasets` of the figure say from which Dataset revision). The two hashes and the `seal` tie the pictures and the
/// figure's metadata together, so a replaced picture no longer matches (see `ResearchFigureSeal`).
struct ResearchFigureOrigin: Codable, Equatable, Sendable {
    var source: String
    var tool: String
    var method: String?
    var parameters: [String: String] = [:]
    var imageSHA256: String
    var dataSHA256: String
    var seal: String
}

struct ResearchFigure: Codable, Equatable, Sendable {
    var id: String
    var kind: ResearchFigureKind
    var view: ResearchFigureView
    var sampleUID: String?
    var harmonic: Int?
    var temperatureK: Double?
    var referenceDevice: String?
    var device: String?
    /// Every device drawn in a batch figure; nil in a figure of the old form (one device against the 0° device).
    var devices: [String]?
    var conditions: ResearchFigureConditions?
    var datasets: [ResearchDatasetRef] = []
    var repeats: Int?
    var unit: String?
    var caption: String?
    var image: String
    var data: String
    var width: Int?
    var height: Int?
    var featured: Bool = false
    var origin: ResearchFigureOrigin?
}

enum ResearchCoverageState: String, Codable, Sendable {
    case drawn, missingReference, missingHarmonic, readFailure, fitFailure, notComparable, ambiguous
}

struct ResearchCoverage: Codable, Equatable, Sendable {
    var sampleUID: String
    var temperatureK: Double?
    var harmonic: Int?
    var device: String?
    var referenceDevice: String?
    /// The devices measured at this temperature (a batch row); nil in a row of the old form.
    var devices: [String]?
    var state: ResearchCoverageState
    var reason: String?
    var figures: [String] = []
}

struct ResearchUpdate: Codable, Equatable, Sendable {
    var schema = ResearchContract.updateSchema
    var id: String
    var topicID: String
    var previousUpdateID: String?
    var createdAt: String
    var contentDigest: String
    var kind: ResearchUpdateKind
    var title: String
    var summary: String
    var author: ResearchAuthor
    var appVersion: String
    var claims: [ResearchClaim]
    var synthesis: ResearchSynthesis
    var evidence: [ResearchEvidence]
    var samples: [ResearchSample]
    var inputs: ResearchInputs
    var figures: [ResearchFigure]
    var coverage: [ResearchCoverage]
    /// Optional Contract v1 field (#716): `true` when saved with `localOnly` or without a matching
    /// publish authorization; omitted (`nil`) when eligible for sync (and in updates saved before #716).
    var localOnly: Bool? = nil
    /// Optional for pre-plan reports and independent work. Never inferred from the latest plan.
    var planRevision: Int? = nil
    /// Set when the update is the published result of a screening task; then it has no claims (#1115).
    var screening: ResearchScreening? = nil
    /// Results of analysis tools, every field written by SpinLab; nil when the draft named none.
    var toolResults: [ResearchToolResult]? = nil
}

// MARK: - What an agent hands in

/// The draft of one update. SpinLab adds the IDs, time, version, digest, sample facts and chain link.
struct ResearchDraft: Codable, Equatable, Sendable {
    struct Target: Codable, Equatable, Sendable {
        /// An existing topic to add to; or `nil` with `title` and `question` to create one.
        var id: String?
        var title: String?
        var question: String?
    }

    var schema = ResearchContract.draftSchema
    var topic: Target
    var kind: ResearchUpdateKind
    var title: String
    var summary: String
    var author: ResearchAuthor
    var claims: [ResearchClaim]
    var synthesis: ResearchSynthesis
    var evidence: [ResearchEvidence]
    /// When true, the update stays on this Mac (`savedHere`) and is never synced automatically or by a later publish.
    var localOnly: Bool? = nil
    /// Optional for pre-plan reports and independent work. Never inferred from the latest plan.
    var planRevision: Int? = nil
    /// Filled by `topics submit --approve` only; a draft file that has one is refused.
    var screening: ResearchScreening? = nil
    /// Ids of analysis tool results (`sym-…`). Only the id: SpinLab calculates the result again and writes it.
    var toolResults: [String]? = nil
}

/// An update that only adds results of analysis tools to a topic (`topics submit --tool-result`). SpinLab writes every word of it. It
/// judges nothing, so like a screening result it has no claims and the synthesis before it stays as it is.
extension ResearchDraft {
    var onlyAddsResults: Bool { screening == nil && claims.isEmpty && evidence.isEmpty && toolResults?.isEmpty == false }
}

extension ResearchUpdate {
    var onlyAddsResults: Bool { screening == nil && claims.isEmpty && evidence.isEmpty && toolResults?.isEmpty == false }
}

/// A prepared folder of figures: `figures.json` next to the files it names (`image`, `data` relative to the folder).
/// Part G fills it from the standard figure set; here it is only read.
struct ResearchFigureSet: Codable, Equatable, Sendable {
    var schema = ResearchContract.figureSetSchema
    var figures: [ResearchFigure] = []
    var coverage: [ResearchCoverage] = []
    var inputs: ResearchInputs = .init()
}

// MARK: - What the commands print

struct ResearchTopicSummary: Codable, Equatable, Sendable {
    struct UpdateLine: Codable, Equatable, Sendable {
        var id: String
        var title: String
        var kind: ResearchUpdateKind
        var createdAt: String
        var summary: String
    }
    var id: String
    var title: String
    var question: String
    var createdAt: String
    var latestUpdateID: String?
    var updates: [UpdateLine]
}

extension ResearchTopicSummary {
    /// The summary of a topic and its updates as they were read together. Publishing builds the web index entry from the
    /// same snapshot it checked, so an update saved in the meantime cannot appear in it (#742).
    init(topic: ResearchTopic, updates: [ResearchUpdate]) {
        self.init(
            id: topic.id, title: topic.title, question: topic.question, createdAt: topic.createdAt,
            latestUpdateID: updates.last?.id,
            updates: updates.map { .init(id: $0.id, title: $0.title, kind: $0.kind, createdAt: $0.createdAt, summary: $0.summary) }
        )
    }
}

/// What `topics plan` prints: the Library that was read and its plan.
struct ResearchPlanAnswer: Encodable {
    var library: String
    var revision: Int
    var markdown: String

    init(library: String, plan: ResearchPlanStore.Snapshot) {
        (self.library, revision, markdown) = (library, plan.revision, plan.markdown)
    }
}

struct ResearchTopicList: Codable, Equatable, Sendable {
    var schema = ResearchContract.listSchema
    /// The Library that was read; only `topics list` fills it in.
    var library: String? = nil
    var topics: [ResearchTopicSummary]
}

struct ResearchDatasetStatus: Codable, Equatable, Sendable {
    /// `current`, `revised` (the Dataset moved on after the update) or `missing` (it is gone or not readable here).
    var state: String
    var updateID: String
    /// The evidence item or the tool result (`sym-…`) that used the Dataset.
    var evidenceID: String
    var datasetID: String
    var usedRevision: Int?
    var currentRevision: Int?
}

struct ResearchTopicShow: Codable, Equatable, Sendable {
    var schema = ResearchContract.showSchema
    /// The Library that was read; only `topics show` fills it in.
    var library: String? = nil
    var topic: ResearchTopic
    var updates: [ResearchUpdate]
    var datasets: [ResearchDatasetStatus]
    /// One line for each update that is a screening result; nil when there is none.
    var screenings: [ResearchScreeningStatus]? = nil
    /// The screening tasks the Research Plan gives this topic; only `topics show` fills it in.
    var screeningTasks: [ResearchScreeningTask]? = nil
    /// Why the tasks could not be read; nil when they were.
    var screeningTasksUnread: String? = nil
}

struct ResearchSaveResult: Codable, Equatable, Sendable {
    var schema = ResearchContract.saveSchema
    /// `saved`, `alreadyStored` (the same content was stored before), `refused` (invalid, nothing written),
    /// `readOnly` (the Library is open elsewhere, nothing written) or `noAnswer` (the open app did not answer in time, nothing written).
    var state: String
    var topicID: String?
    var updateID: String?
    /// The screening result saved with this update, which stands right before it.
    var screeningUpdateID: String? = nil
    var topicCreated = false
    /// `"command"` or `"app"` when written (or answered as already stored) by that process; nil when nothing was written.
    var writer: String?
    var written: [String] = []
    var problems: [String] = []
    /// Items the saved update took over from the one before and nobody looked at again (`ResearchCarryOver`).
    var carriedOver: [String]? = nil
    /// Items of the update before that are nowhere in the saved one.
    var leftOut: [String]? = nil
    var syncState: String? = nil
    var syncNote: String? = nil
    var syncHoldReason: String? = nil
}

// MARK: - A draft may leave out what has a default

/// An agent writes a draft by hand: a list it has nothing for is left out, not written as `[]`. Encoding is unchanged
/// (every field is written), so a stored update always has them all.
extension ResearchClaim {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id), text: try c.decode(String.self, forKey: .text),
            state: try c.decode(ResearchClaimState.self, forKey: .state), change: try c.decode(ResearchClaimChange.self, forKey: .change),
            against: try c.decodeIfPresent([ResearchClaimRef].self, forKey: .against) ?? [], scope: try c.decodeIfPresent(String.self, forKey: .scope),
            limits: try c.decodeIfPresent([String].self, forKey: .limits) ?? [],
            counterEvidence: try c.decodeIfPresent([String].self, forKey: .counterEvidence) ?? [],
            evidence: try c.decodeIfPresent([String].self, forKey: .evidence) ?? []
        )
    }
}

extension ResearchSynthesis {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            known: try c.decodeIfPresent([ResearchClaimRef].self, forKey: .known) ?? [],
            uncertain: try c.decodeIfPresent([ResearchClaimRef].self, forKey: .uncertain) ?? [],
            conflicts: try c.decodeIfPresent([ResearchConflict].self, forKey: .conflicts) ?? [],
            next: try c.decodeIfPresent([String].self, forKey: .next) ?? []
        )
    }
}

extension ResearchEvidence {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id), sampleUID: try c.decode(String.self, forKey: .sampleUID),
            sample: try c.decodeIfPresent(String.self, forKey: .sample), device: try c.decodeIfPresent(String.self, forKey: .device),
            harmonic: try c.decodeIfPresent(Int.self, forKey: .harmonic), temperatureK: try c.decodeIfPresent(Double.self, forKey: .temperatureK),
            currentRmsA: try c.decodeIfPresent(Double.self, forKey: .currentRmsA), frequencyHz: try c.decodeIfPresent(Double.self, forKey: .frequencyHz),
            datasets: try c.decode([ResearchDatasetRef].self, forKey: .datasets), quantity: try c.decodeIfPresent(String.self, forKey: .quantity),
            method: try c.decodeIfPresent(String.self, forKey: .method), value: try c.decodeIfPresent(Double.self, forKey: .value),
            unit: try c.decodeIfPresent(String.self, forKey: .unit),
            parameters: try c.decodeIfPresent([String: String].self, forKey: .parameters) ?? [:],
            figures: try c.decodeIfPresent([String].self, forKey: .figures) ?? [],
            computed: try c.decodeIfPresent(ResearchEvidenceComputation.self, forKey: .computed)
        )
    }
}
