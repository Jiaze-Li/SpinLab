import Foundation

/// JSON the local Agent reads (#528 phase 1). Everything here is a plan: building it writes nothing.
/// Paths are relative to the input folder, the personal archive root or the Library, so a preview
/// can be pasted into a conversation without exposing where the files live on this Mac.
struct InboxAgentPreview: Codable, Equatable {
    static let schemaName = "spinlab.inbox-agent.preview/v1"

    var schema: String = Self.schemaName
    /// Stable hash of the plan itself (not of when it was made). Phase 2 executes a plan only when
    /// a fresh preview of the same inputs still has this digest.
    var planDigest: String
    var generatedAt: Date
    var rulesBook: String
    var library: LibrarySummary
    var archive: ArchiveSummary
    var counts: Counts
    var measurements: [Measurement]
    /// Files under the input folder that belong to no measurement (unsupported formats in a folder
    /// with several measurements). They still go to the personal archive; SpinLab does not import them.
    var otherFiles: [FileEntry]
    var questions: [Question]
    /// Answer IDs that matched no question of this preview.
    var unusedAnswers: [String]
    var notes: [String]

    struct LibrarySummary: Codable, Equatable {
        /// "ready", "notConfigured" or "unreadable".
        var state: String
        var activeSampleCount: Int
        var detail: String?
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
        /// "ready", "needsAnswer", "alreadyInLibrary", "duplicateInBatch", "notDownloaded", "unreadable" or "skipped".
        var status: String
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
    }

    /// A value and where it came from: "rule" (a Rules Book rule), "registry", "folder" (folder-name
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
        /// "matched", "notInLibrary", "answered", "unknown" or "noLibrary".
        var match: String
        var sampleUID: String?
        var libraryDisplayName: String?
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
    }

    struct ArchivePlan: Codable, Equatable {
        /// "copy", "alreadyArchived", "conflict", "inputIsArchive" or "noArchiveRoot".
        var plan: String
        /// Folder relative to the archive root that would receive the measurement's files.
        var destination: String?
        var detail: String?
    }

    struct Question: Codable, Equatable, Identifiable {
        /// Stable across previews: kind plus subject, so the same doubt is asked once and an answer
        /// written for one preview still fits the next.
        var id: String
        /// "sampleNotInLibrary", "sampleUnknown", "workflowUnknown", "archiveRoot" or "archiveConflict".
        var kind: String
        var subject: String
        var why: String
        var measurementIDs: [String]
        /// What an answer may say, as answer fields: "sampleUID", "workflowID", "skip".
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
