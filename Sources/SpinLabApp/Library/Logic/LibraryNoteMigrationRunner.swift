import Foundation
import SpinLabCore

/// Formal headless migration runner for applying verified Phase 3 D1 `sample_notes` imports
/// through `LibraryWriteLease` and `LibraryNoteService.setNote`.
enum LibraryNoteMigrationRunner {
    struct Plan: Codable {
        struct Entry: Codable {
            let sampleId: String
            let sampleUID: String?
            let expectedNotesHash: String
            let importedNotes: String
            let notesSha256: String

            enum CodingKeys: String, CodingKey {
                case sampleId = "sample_id"
                case sampleUID = "sample_uid"
                case expectedNotesHash = "expected_notes_hash"
                case importedNotes = "imported_notes"
                case notesSha256 = "notes_sha256"
            }
        }

        let schemaVersion: Int
        let libraryId: String
        let entries: [Entry]
    }

    struct ExecutionReport: Codable {
        struct ConflictEntry: Codable {
            let sampleId: String
            let sampleUID: String?
            let reason: String
        }

        let libraryId: String
        var appliedCount: Int = 0
        var alreadyIdenticalCount: Int = 0
        var conflicts: [ConflictEntry] = []
    }

    static let flag = "--migrate-d1-notes"

    /// The process exit code; the flag is the first word.
    static func run(arguments: [String]) -> Int32 {
        do {
            let args = try parse(arguments: arguments)
            let report = try execute(
                libraryRoot: args.libraryRoot,
                expectedLibraryId: args.expectedLibraryId,
                planURL: args.planURL
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            try data.write(to: args.resultOutURL, options: .atomic)
            return 0
        } catch {
            fputs("SpinLab note migration error: \(error.localizedDescription)\n", stderr)
            return 2
        }
    }

    static func execute(
        libraryRoot: URL,
        expectedLibraryId: String,
        planURL: URL
    ) throws -> ExecutionReport {
        let leaseState = LibraryWriteLease.shared.acquire(rootURL: libraryRoot)
        defer { LibraryWriteLease.shared.release() }
        if case let .readOnly(reason) = leaseState {
            throw AppError.io("Cannot acquire exclusive LibraryWriteLease: \(reason)")
        }

        guard let actualLibId = try LibraryIdentityService.readLibraryId(rootURL: libraryRoot),
              actualLibId == expectedLibraryId else {
            throw AppError.validation("Target libraryId mismatch or missing _spinlab/library_identity.json.")
        }

        let planData = try Data(contentsOf: planURL)
        let plan = try JSONDecoder().decode(Plan.self, from: planData)
        guard plan.libraryId == actualLibId else {
            throw AppError.validation("Plan libraryId '\(plan.libraryId)' does not match Library '\(actualLibId)'.")
        }

        let store = LibraryStore()
        let layout = store.resolveLayout(at: libraryRoot)
        if case let .invalid(err) = layout {
            throw err
        }
        let noteService = LibraryNoteService(libraryStore: store)
        var cachedV1Index: LibraryIndex?

        var report = ExecutionReport(libraryId: actualLibId)
        for entry in plan.entries {
            guard LibraryNoteService.notesHash(for: entry.importedNotes) == entry.notesSha256 else {
                report.conflicts.append(.init(sampleId: entry.sampleId, sampleUID: entry.sampleUID, reason: "plan_hash_mismatch"))
                continue
            }
            let targetSample: LibrarySample?
            if layout.isV2, let uid = entry.sampleUID, !uid.isEmpty {
                targetSample = try? store.sampleRecords.read(in: store.v2SampleDirectoryURL(libraryRoot, sampleUID: uid))
            } else {
                let index: LibraryIndex
                if let cachedV1Index {
                    index = cachedV1Index
                } else {
                    index = try store.readOnlyCompleteIndex(rootURL: libraryRoot)
                    cachedV1Index = index
                }
                let matches = index.samples.filter {
                    $0.sampleUID == entry.sampleUID || $0.id == entry.sampleId || $0.legacySampleKey == entry.sampleId
                }
                targetSample = matches.count == 1 ? matches[0] : nil
            }

            guard let sample = targetSample else {
                report.conflicts.append(.init(sampleId: entry.sampleId, sampleUID: entry.sampleUID, reason: "sample_not_found_or_ambiguous"))
                continue
            }

            // Re-read disk inside LibraryNoteService.setNote under LibraryWriteLease and lock.
            if let existingFormal = sample.notes {
                if LibraryNoteService.normalize(existingFormal) == LibraryNoteService.normalize(entry.importedNotes) {
                    report.alreadyIdenticalCount += 1
                } else {
                    report.conflicts.append(.init(sampleId: entry.sampleId, sampleUID: entry.sampleUID, reason: "formal_notes_already_present"))
                }
                continue
            }

            do {
                _ = try noteService.setNote(
                    sample: sample,
                    newNotes: entry.importedNotes,
                    expectedNotesHash: entry.expectedNotesHash,
                    rootURL: libraryRoot
                )
                report.appliedCount += 1
            } catch LibraryNoteError.staleNotes {
                report.conflicts.append(.init(sampleId: entry.sampleId, sampleUID: entry.sampleUID, reason: "stale_baseline_on_disk"))
            } catch LibraryNoteError.sampleInTrash {
                report.conflicts.append(.init(sampleId: entry.sampleId, sampleUID: entry.sampleUID, reason: "sample_in_trash"))
            }
        }
        return report
    }

    private struct ParsedArgs {
        let libraryRoot: URL
        let expectedLibraryId: String
        let planURL: URL
        let resultOutURL: URL
    }

    private static func parse(arguments: [String]) throws -> ParsedArgs {
        let usage = "\(flag) --library-root <dir> --expected-library-id <id> --plan-json <file> --result-out <file>"
        let words = try StrictArguments.parse(
            arguments, after: 1, values: ["--library-root", "--expected-library-id", "--plan-json", "--result-out"], usage: usage
        )
        guard let rootPath = words["--library-root"], let libId = words["--expected-library-id"],
              let planPath = words["--plan-json"], let outPath = words["--result-out"] else {
            throw AppError.validation("Usage: \(usage)")
        }
        return ParsedArgs(
            libraryRoot: URL(fileURLWithPath: rootPath, isDirectory: true),
            expectedLibraryId: libId,
            planURL: URL(fileURLWithPath: planPath),
            resultOutURL: URL(fileURLWithPath: outPath)
        )
    }
}
