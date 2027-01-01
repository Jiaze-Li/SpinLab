import Foundation

/// JSON the local Agent reads (#528 phase 1). Everything here is a plan: building it writes nothing.
/// Paths are relative to the input folder, the personal archive root or the Library, so a preview
/// can be pasted into a conversation without exposing where the files live on this Mac.
struct InboxAgentPreview: Codable, Equatable {
    static let schemaName = "spinlab.inbox-agent.preview/v1"

    var schema: String = Self.schemaName
    /// Stable hash of what the plan decides (files and their bytes, sample, workflow, conditions, where
    /// each goes, what is still open), not of when it was made or of how far a run got. A confirmed run
    /// executes only when a fresh preview of the same inputs still has this digest, and a retry after a
    /// partly finished run still matches it.
    var planDigest: String
    var generatedAt: Date
    var rulesBook: String
    var library: LibrarySummary
    var archive: ArchiveSummary
    var counts: Counts
    var measurements: [Measurement]
    /// Files under the input folder that belong to no single measurement (a `.log` at a batch or measurement folder
    /// level, unsupported formats in a folder with several measurements). SpinLab does not import them. With an
    /// archive root they go where the measurements at their nearest folder level go (`archivePath`).
    var otherFiles: [FileEntry]
    /// With an archive root: other files that have no archive destination (the measurements at their nearest level go
    /// to different folders, have none yet, or there are none). They stay where they are: not archived, not cleaned;
    /// `inputCleanup` gives the reason.
    var unplacedFiles: [String] = []
    /// Folders and entries under the input folder that could not be read. Their content is unknown: it is not planned,
    /// not cleaned, and the folders above them are never removed.
    var unreadable: [String] = []
    /// Each input file is marked for verified relay cleanup, confirmed discard or retention.
    var inputCleanup: [CleanupEntry] = []
    var questions: [Question]
    /// Answer IDs that matched no question of this preview.
    var unusedAnswers: [String]
    var notes: [String]

    struct LibrarySummary: Codable, Equatable {
        /// "ready", "notConfigured" or "unreadable".
        var state: String
        var activeSampleCount: Int
        var detail: String?
        /// The Library's own stable ID, so a confirmed plan is only ever run against the Library it was made for.
        var libraryID: String? = nil
    }

    struct ArchiveSummary: Codable, Equatable {
        /// "given" (an archive root was passed), "notGiven", or "inputIsArchive" (the input folder is
        /// inside the archive root, so existing files are reused in place).
        var state: String
    }

    struct Counts: Codable, Equatable {
        var measurements = 0
        var files = 0
        var ready = 0
        var needsAnswer = 0
        var alreadyInLibrary = 0
        var duplicateInBatch = 0
        /// Stray logs eligible for confirmed removal.
        var discarded = 0
        var notDownloaded = 0
        var unreadable = 0
        var skipped = 0
        var questions = 0
    }

    struct Measurement: Codable, Equatable, Identifiable {
        /// Stable across previews of the same input folder: derived from the analysis input's relative path.
        var id: String
        var folder: String
        var analysisInput: String
        var files: [FileEntry]
        var workflow: Value
        var sample: SampleTarget
        var measurementName: String
        var conditions: [String: Value]
        var routeStatus: String
        var warnings: [Warning]
        var library: LibraryPlan
        var personalArchive: ArchivePlan
        var questionIDs: [String]
        /// "ready", "needsAnswer", "alreadyInLibrary", "duplicateInBatch", "notDownloaded", "unreadable", "skipped" or "incomplete" (files left in place).
        var status: String
        /// Answered with the measurement type: only the original file is stored, no Dataset is made of it.
        var originalOnly: Bool? = nil
    }

    struct FileEntry: Codable, Equatable {
        var path: String
        /// "analysisInput", "slimCopy" (a PPMS core-column CSV whose full CSV is present: archived, not imported),
        /// "companion" (log, picture, other output of the same run) or "other".
        var role: String
        var bytes: Int64?
        /// "local", "notDownloaded" (cloud placeholder: never read, never judged missing) or "unreadable".
        var state: String
        var sha256: String?
        /// Where the file goes under the archive root when that is not its input path (input is placed by rule:
        /// `<type>/<batch face>/<device>/…`). nil: the input path, or, for an unplaced other file, nowhere.
        var archivePath: String? = nil
        /// "strayLog" (a `.log` of no measurement): the
        /// file is not archived or stored, and a confirmed run moves it to the Trash. nil: it is kept as usual.
        var discard: String? = nil

        var archivedAs: String { archivePath ?? path }
    }

    /// One input file and what a cleaning run would do with it: "clean" (Delete it once the archive copy and the
    /// Library Source are checked at run time) or "keep" (with the reason).
    struct CleanupEntry: Codable, Equatable {
        var path: String
        var action: String
        var reason: String?
    }

    /// A value and where it came from: "rule" (a Rules Book rule), "folder" (folder-name
    /// fallback), "answer" (an answer for this batch) or "none". An AI guess is never labelled "rule".
    struct Value: Codable, Equatable {
        var value: String?
        var source: String
        var rule: String?
    }

    struct SampleTarget: Codable, Equatable {
        var name: String?
        var batch: String?
        var source: String
        var rule: String?
        /// "matched", "notInLibrary", "severalInLibrary", "ambiguous", "answered", "unknown" or "noLibrary".
        var match: String
        var sampleUID: String?
        var libraryDisplayName: String?
        /// With "severalInLibrary": every active Library sample the file's sample name fits.
        var candidateSampleUIDs: [String]? = nil
        /// A file that holds several samples, one per channel, as answered: the file is stored once for each of them.
        /// `sampleUID` is then the first one, which decides the archive folder.
        var channelTargets: [ChannelTarget]? = nil

        struct ChannelTarget: Codable, Equatable {
            var sampleUID: String
            var libraryDisplayName: String
            var channels: [String]
            var library: LibraryPlan
        }
    }

    struct Warning: Codable, Equatable {
        var message: String
        var source: String
        var code: String?
    }

    struct LibraryPlan: Codable, Equatable {
        /// "newSource", "reuseExistingSource", "duplicateInBatch", "skipped", "notChecked" or "unknown".
        var plan: String
        var detail: String?
        /// With "reuseExistingSource": the stored Sources of this sample that hold the same bytes.
        var sourceIDs: [String]? = nil
        /// With "reuseExistingSource": whether one of them already has a standardized Dataset.
        var standardized: Bool? = nil
    }

    struct ArchivePlan: Codable, Equatable {
        /// "copy", "alreadyArchived", "conflict", "inputIsArchive", "noArchiveRoot", "skipped" (left in place), or "pending" (flat input whose
        /// type, sample or device is not settled yet, so there is no destination).
        var plan: String
        /// Folder relative to the archive root that would receive the measurement's files.
        var destination: String?
        var detail: String?
        /// With flat input: the three folders of the destination, each with where it came from.
        var segments: Segments? = nil
        /// With the Library settings' archive folders: the batch prefix whose folder this measurement goes to, or was
        /// looked up under. nil when `--archive-root` decided or no prefix was found.
        var prefix: String? = nil
        /// With `prefix` and a usable folder: a short fingerprint of that folder's path, so the plan changes when the
        /// folder set for the prefix changes, without writing where it is.
        var rootID: String? = nil

        struct Segments: Codable, Equatable {
            /// "rule" (made from the confirmed sample or the file name), "folder" (an existing archive folder is
            /// reused) or "answer".
            var typeFolder: Value
            var sampleFolder: Value
            var deviceFolder: Value
        }
    }

    struct Question: Codable, Equatable, Identifiable {
        /// Stable across previews: kind plus subject, so the same doubt is asked once and an answer
        /// written for one preview still fits the next.
        var id: String
        /// "sampleNotInLibrary", "sampleSeveralInLibrary", "sampleAmbiguous", "sampleUnknown", "channelSamples", "workflowUnknown",
        /// "archiveRoot", "archiveConflict", "archiveTypeFolder", "archiveSampleFolder" or "archiveDevice".
        var kind: String
        var subject: String
        var why: String
        var measurementIDs: [String]
        /// What an answer may say, as answer fields: "sampleUID", "channelSamples", "workflowID", "originalOnly", "archiveFolder", "skip".
        var accepts: [String]
        var candidates: [Candidate]
    }

    struct Candidate: Codable, Equatable {
        var value: String
        var label: String
    }
}

/// Answers the Agent writes from Jack's plain-language replies. They hold for this batch only and
/// are never saved as rules.
struct InboxAgentAnswers: Codable, Equatable {
    static let schemaName = "spinlab.inbox-agent.answers/v1"

    var schema: String = Self.schemaName
    var answers: [Answer]

    struct Answer: Codable, Equatable {
        var question: String
        var sampleUID: String?
        var workflowID: String?
        var skip: Bool?
        /// For the archive-folder questions: the one folder name to use.
        var archiveFolder: String?
        /// For a file with several samples: channel -> sample UID for every channel the name lists, "" for a channel
        /// that belongs to no Library sample (it is then not stored).
        var channelSamples: [String: String]? = nil
        /// With `workflowID`: store the original file and make no Dataset, because the type's mapping does not say what
        /// these columns hold (a 2ω run read with the 3ω mapping would call its second lock-in 3ω).
        var originalOnly: Bool? = nil
    }

    func answer(for questionID: String) -> Answer? {
        answers.last { $0.question == questionID }
    }
}

/// One line per Library sample, for the Agent's sample lookup.
struct InboxAgentSampleList: Codable, Equatable {
    static let schemaName = "spinlab.inbox-agent.samples/v1"

    var schema: String = Self.schemaName
    var samples: [Sample]

    struct Sample: Codable, Equatable {
        var sampleUID: String
        var name: String
        var batch: String
        var substrate: String
    }
}

extension InboxAgentPreview.Measurement {
    static func incomplete(
        id: String, scanned: InboxAgentMeasurementScanner.ScannedMeasurement,
        files: [InboxAgentPreview.FileEntry], reason: String
    ) -> Self {
        var item = placeholder
        item.id = id
        item.folder = scanned.folder
        item.analysisInput = scanned.analysisInput.relativePath
        item.files = files
        item.status = "incomplete"
        item.library = .init(plan: "skipped", detail: reason)
        item.personalArchive = .init(plan: "skipped", destination: nil, detail: reason)
        return item
    }

    /// Empty routing information for a skipped file or a question without a target.
    static var placeholder: Self {
        .init(
            id: "", folder: "", analysisInput: "", files: [], workflow: .init(value: nil, source: "none", rule: nil),
            sample: .init(name: nil, batch: nil, source: "none", rule: nil, match: "unknown", sampleUID: nil, libraryDisplayName: nil),
            measurementName: "", conditions: [:], routeStatus: "", warnings: [], library: .init(plan: "notChecked", detail: nil),
            personalArchive: .init(plan: "noArchiveRoot", destination: nil, detail: nil), questionIDs: [], status: ""
        )
    }
}
