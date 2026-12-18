import Foundation

/// What a confirmed run did (#528 phase 2). The personal archive, the SpinLab Source and the Dataset
/// are reported separately: one can succeed while another failed, and a second run finishes only what
/// is missing. Paths are relative, as in the preview.
struct InboxAgentApplyResult: Codable, Equatable {
    static let schemaName = "spinlab.inbox-agent.apply/v1"

    var schema: String = Self.schemaName
    /// "done" (every confirmed step finished), "partial" (some step failed or waits: run again to finish),
    /// "stale" (the inputs or the Library changed since the plan was confirmed: nothing was written) or
    /// "refused" (the run could not start: nothing was written).
    var state: String
    var planDigest: String
    var finishedAt: Date
    var detail: String?
    /// With "stale": what differs between the confirmed plan and the files and Library as they are now.
    var changes: [Change]
    var archive: ArchiveSummary
    var library: LibrarySummary
    var measurements: [Measurement]
    var otherFiles: [ArchivedFile]
    /// What happened to the input files (nil in a result written before input cleaning existed).
    var cleanup: Cleanup? = nil
    /// What happened to the files the plan discards (empty measurements, stray logs); nil when it discards none.
    var discard: Discard? = nil
    var notes: [String]

    struct Change: Codable, Equatable {
        /// A measurement ID, or "batch" for a change that is not about one measurement.
        var measurementID: String
        var what: String
    }

    struct ArchiveSummary: Codable, Equatable {
        /// "given", "notGiven", "inputIsArchive" or "blocked", as in the preview.
        var state: String
        var added = 0
        var alreadyPresent = 0
        var conflicts = 0
        var failed = 0
        var notDownloaded = 0
    }

    struct LibrarySummary: Codable, Equatable {
        /// "written" (this run held the Library's write lease), "refused" (not a V2 Library), "readOnly" (another SpinLab has it open, or a
        /// migration marker forbids writes: nothing was stored), "notConfigured" or "notNeeded".
        var state: String
        var detail: String?
        var stored = 0
        var alreadyStored = 0
        var standardized = 0
        var notStandardized = 0
        var failed = 0
    }

    struct Measurement: Codable, Equatable, Identifiable {
        var id: String
        var analysisInput: String
        /// The preview's decision: "apply", "archiveOnly", "discard", "skip" or "wait".
        var decision: String
        var archive: ArchiveStep
        var library: LibraryStep
    }

    struct ArchiveStep: Codable, Equatable {
        /// "done", "doneSkippingConflicts" (the researcher chose to keep both files where a name was taken),
        /// "partial", "conflict", "failed", "notRun" or "inputIsArchive".
        var state: String
        var files: [ArchivedFile]
    }

    struct ArchivedFile: Codable, Equatable {
        var path: String
        /// "added", "alreadyPresent", "conflict", "failed", "notDownloaded", "notRun" or "notPlaced" (flat input
        /// with no rule destination: left in the input folder).
        var outcome: String
        var detail: String?
        /// Where the file is in the archive, relative to the archive root, when it is not its input path.
        var archivedAs: String? = nil
    }

    /// Deleting verified input files (`--clean-input`). A file is moved only when the archive holds the
    /// same bytes at its planned path and, if it was to be stored, its Source is in the Library.
    struct Cleanup: Codable, Equatable {
        var requested: Bool
        var deleted = 0
        /// Files the one-step run (#601) moved to the Trash instead of deleting them.
        var movedToTrash = 0
        var kept = 0
        var failed = 0
        var files: [Entry]
        /// Input folders this run removed because its deletions left them empty (or holding only `.DS_Store`),
        /// relative to the input folder ("." is the input folder itself), deepest first.
        var removedFolders: [String] = []

        struct Entry: Codable, Equatable {
            var path: String
            /// "deleted", "movedToTrash", "kept" (with the reason) or "failed" (could not be removed; run again).
            var outcome: String
            var reason: String?
        }
    }

    /// Moving discarded files to the Trash (#638). A file is moved only when it still has the planned bytes.
    struct Discard: Codable, Equatable {
        var movedToTrash = 0
        /// Files left where they are because they changed since the plan (or cannot be read).
        var kept = 0
        var failed = 0
        var files: [Entry]
        /// Input folders removed because the discard emptied them, when no input cleaning ran (otherwise
        /// `cleanup.removedFolders` lists them).
        var removedFolders: [String] = []

        struct Entry: Codable, Equatable {
            var path: String
            /// "emptyMeasurement" or "strayLog".
            var reason: String
            /// "movedToTrash", "kept" or "failed".
            var outcome: String
            var detail: String?
        }
    }

    struct LibraryStep: Codable, Equatable {
        /// "stored" (the original file is in the Library as a Source now), "alreadyStored" (it was before this
        /// run), "failed", "notRun" (decision is not "apply"), or why the Library was not written: "readOnly",
        /// "refused" (not a V2 Library) or "notConfigured".
        var source: String
        var sourceIDs: [String]
        var sampleUID: String?
        /// "standardized", "notStandardized" (the file is stored, no Dataset was made: see `detail`),
        /// "pending" (a technical problem: run again), "sourceUnavailable", "conflict" or "notReached".
        var dataset: String
        var detail: String?
        /// "queued" when the Library recorded an automatic plot request for this Dataset.
        var plot: String?
    }
}
