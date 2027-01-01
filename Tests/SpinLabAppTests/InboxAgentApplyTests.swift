import Darwin
import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #528 phase 2: the confirmed run. Synthetic folders and test Libraries only.
@Suite("InboxAgent apply", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct InboxAgentApplyTests {
    // MARK: - Fixtures

    private static func tempFolder(_ tag: String) throws -> URL {
        try makeTestInputFolder("spinlab-agent-apply-\(tag)")
    }

    private static func write(_ text: String, _ relative: String, in root: URL) throws {
        let url = root.appending(path: relative, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static func read(_ relative: String, in root: URL) -> String? {
        (try? Data(contentsOf: root.appending(path: relative, directoryHint: .notDirectory))).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func sha(_ text: String) -> String { AssetHashing.sha256Hex(Data(text.utf8)) }

    /// Every file and folder under `root` with its size and content hash, without SQLite's transient side files.
    private static func treeState(_ root: URL) -> [String: String] {
        var state: [String: String] = [:]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return state }
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name.hasSuffix("-wal") || name.hasSuffix("-shm") { continue }
            let relative = InboxAgentMeasurementScanner.relativePath(of: url, root: root)
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                let data = (try? Data(contentsOf: url)) ?? Data()
                state[relative] = "\(data.count):\(AssetHashing.sha256Hex(data))"
            } else {
                state[relative] = "dir"
            }
        }
        return state
    }

    private static func stagingFiles(_ root: URL) -> [String] {
        treeState(root).keys.filter { $0.split(separator: "/").last?.hasPrefix(InboxAgentArchiveWriter.stagingPrefix) == true }
    }

    private static func makeService() -> InboxAgentPreviewService {
        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        return InboxAgentPreviewService(
            importPipeline: pipeline,
            draftBuilder: InboxConfirmationDraftBuilder(
                metadataExtension: pipeline.metadataExtension,
                workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions
            )
        )
    }

    private static func makeApplier(_ service: InboxAgentPreviewService) -> InboxAgentApplyService {
        InboxAgentApplyService(previewService: service, workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions)
    }

    /// One measurement of sample PN501 with a companion log, the same bytes again in another folder,
    /// and a measurement of a sample the Library does not have.
    private static func writeBatch(in input: URL) throws {
        try write("t,v\n1,2\n", "run1/PN501_001_0deg_3w_FT_5K.csv", in: input)
        try write("log", "run1/details/PN501_001_0deg_3w_FT_5K.log", in: input)
        try write("t,v\n1,2\n", "run2/PN501_001_0deg_3w_FT_5K.csv", in: input)
        try write("t,v\n3,4\n", "other/PN999_001_0deg_3w_FT_5K.csv", in: input)
    }

    // MARK: - Personal archive: add only

    @Test("the archive writer adds a file, keeps the original, and never replaces what is there")
    func archiveWriterOnlyAdds() throws {
        let input = try Self.tempFolder("input")
        let archive = try Self.tempFolder("archive")
        let outside = try Self.tempFolder("outside")
        defer { [input, archive, outside].forEach { try? FileManager.default.removeItem(at: $0) } }
        try Self.write("new", "a/new.csv", in: input)
        try Self.write("same", "a/same.csv", in: input)
        try Self.write("mine", "a/taken.csv", in: input)
        try Self.write("same", "a/same.csv", in: archive)
        try Self.write("theirs", "a/taken.csv", in: archive)
        let writer = InboxAgentArchiveWriter(archiveRoot: archive)
        let inputBefore = Self.treeState(input)

        #expect(writer.add(source: input.appending(path: "a/new.csv"), expectedSHA256: Self.sha("new"), at: "a/new.csv") == .added)
        #expect(Self.read("a/new.csv", in: archive) == "new")
        // Same name, same bytes: nothing written. Same name, other bytes: both files stay.
        #expect(writer.add(source: input.appending(path: "a/same.csv"), expectedSHA256: Self.sha("same"), at: "a/same.csv") == .alreadyPresent)
        #expect(writer.add(source: input.appending(path: "a/taken.csv"), expectedSHA256: Self.sha("mine"), at: "a/taken.csv") == .conflict)
        #expect(Self.read("a/taken.csv", in: archive) == "theirs")
        // Running it again changes nothing.
        let archiveAfter = Self.treeState(archive)
        #expect(writer.add(source: input.appending(path: "a/new.csv"), expectedSHA256: Self.sha("new"), at: "a/new.csv") == .alreadyPresent)
        #expect(Self.treeState(archive) == archiveAfter)
        // The original is only read, never moved or removed.
        #expect(Self.treeState(input) == inputBefore)
        #expect(Self.stagingFiles(archive).isEmpty)
    }

    @Test("the archive writer refuses bytes that changed, paths that leave the archive, and its own staging names")
    func archiveWriterRefuses() throws {
        let input = try Self.tempFolder("input")
        let archive = try Self.tempFolder("archive")
        let outside = try Self.tempFolder("outside")
        defer { [input, archive, outside].forEach { try? FileManager.default.removeItem(at: $0) } }
        try Self.write("changed", "a/file.csv", in: input)
        let writer = InboxAgentArchiveWriter(archiveRoot: archive)
        let source = input.appending(path: "a/file.csv")

        // The plan saw other bytes: nothing is added.
        guard case .failed = writer.add(source: source, expectedSHA256: Self.sha("planned"), at: "a/file.csv") else {
            Issue.record("a changed file was added"); return
        }
        #expect(Self.read("a/file.csv", in: archive) == nil)
        #expect(Self.stagingFiles(archive).isEmpty)

        for path in ["../escape.csv", "/abs/file.csv", "a/./file.csv", "a/../../file.csv", "a/\(InboxAgentArchiveWriter.stagingPrefix)x", ""] {
            guard case .failed = writer.add(source: source, expectedSHA256: Self.sha("changed"), at: path) else {
                Issue.record("\(path) was accepted"); continue
            }
        }
        // A folder that is a link out of the archive: nothing is made on the other side.
        try FileManager.default.createSymbolicLink(at: archive.appending(path: "link"), withDestinationURL: outside)
        guard case .failed = writer.add(source: source, expectedSHA256: Self.sha("changed"), at: "link/deeper/file.csv") else {
            Issue.record("a path through a link out of the archive was accepted"); return
        }
        #expect(Self.treeState(outside).isEmpty)
        #expect(Self.read("escape.csv", in: archive.deletingLastPathComponent()) == nil)
        #expect(Self.read("a/file.csv", in: input) == "changed")
    }

    /// The access rule of a locked archive: anyone may add, nobody may rename, replace or delete, and what is made
    /// inside inherits that at once. A nil rule takes it off again.
    private static func setAccessRule(_ rule: String?, on url: URL) throws {
        let acl = try #require(rule.map { acl_from_text($0) } ?? acl_init(0))
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        try #require(acl_set_file(url.path, ACL_TYPE_EXTENDED, acl) == 0, "\(String(cString: strerror(errno)))")
    }

    private static let addOnly = "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:"
        + "deny,file_inherit,directory_inherit:delete,delete_child\n"

    private static func unlock(_ root: URL) {
        try? setAccessRule(nil, on: root)
        for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) ?? .init() {
            try? setAccessRule(nil, on: url)
        }
    }

    @Test("a locked archive that refuses rename and delete still takes new files, and nothing in it is replaced")
    func lockedArchiveTakesNewFiles() throws {
        let input = try Self.tempFolder("input")
        let archive = try Self.tempFolder("locked")
        defer {
            Self.unlock(archive)
            [input, archive].forEach { try? FileManager.default.removeItem(at: $0) }
        }
        try Self.write("new", "a/new.csv", in: input)
        try Self.write("mine", "a/taken.csv", in: input)
        try Self.setAccessRule(Self.addOnly, on: archive)
        try Self.write("theirs", "a/taken.csv", in: archive)
        // The lock is real: what is inside can be neither renamed nor deleted.
        let taken = archive.appending(path: "a/taken.csv", directoryHint: .notDirectory)
        guard case .failed = AtomicFileWriter.renameWithoutReplacing(taken, to: archive.appending(path: "a/other.csv")) else {
            Issue.record("the folder allowed a rename"); return
        }
        #expect(throws: (any Error).self) { try FileManager.default.removeItem(at: taken) }

        let writer = InboxAgentArchiveWriter(archiveRoot: archive)
        let new = input.appending(path: "a/new.csv"), mine = input.appending(path: "a/taken.csv")
        #expect(writer.add(source: new, expectedSHA256: Self.sha("new"), at: "a/new.csv") == .added)
        #expect(writer.add(source: new, expectedSHA256: Self.sha("new"), at: "3w/PN1 001/0deg/new.csv") == .added)
        #expect(writer.add(source: new, expectedSHA256: Self.sha("new"), at: "a/new.csv") == .alreadyPresent)
        #expect(writer.add(source: mine, expectedSHA256: Self.sha("mine"), at: "a/taken.csv") == .conflict)
        guard case .failed = writer.add(source: new, expectedSHA256: Self.sha("planned"), at: "a/changed.csv") else {
            Issue.record("a changed file was added"); return
        }
        // Exactly the two new files, and no staging copy that could never be removed.
        let files = Self.treeState(archive).filter { $0.value != "dir" }.keys.sorted()
        #expect(files == ["3w/PN1 001/0deg/new.csv", "a/new.csv", "a/taken.csv"])
        #expect(Self.read("a/taken.csv", in: archive) == "theirs")
        #expect(Self.read("a/new.csv", in: input) == "new")
        // What was added is held by the folder's rule too.
        #expect(throws: (any Error).self) { try FileManager.default.removeItem(at: archive.appending(path: "a/new.csv")) }
    }

    @Test("an archive on another volume gets its copy next to the destination, and still replaces nothing")
    func archiveOnAnotherVolume() throws {
        let input = try Self.tempFolder("input")
        let archive = try Self.tempFolder("archive")
        defer { [input, archive].forEach { try? FileManager.default.removeItem(at: $0) } }
        try Self.write("new", "new.csv", in: input)
        try Self.write("mine", "taken.csv", in: input)
        try Self.write("theirs", "a/taken.csv", in: archive)
        var staged: [URL] = []
        var writer = InboxAgentArchiveWriter(archiveRoot: archive)
        // As renamex_np answers when only the archive's own folders are on its volume.
        writer.rename = { from, to in
            staged.append(from)
            return InboxAgentArchivePlanner.isInside(from, of: archive) ? AtomicFileWriter.renameWithoutReplacing(from, to: to) : .otherVolume
        }

        #expect(writer.add(source: input.appending(path: "new.csv"), expectedSHA256: Self.sha("new"), at: "a/new.csv") == .added)
        #expect(writer.add(source: input.appending(path: "taken.csv"), expectedSHA256: Self.sha("mine"), at: "a/taken.csv") == .conflict)
        #expect(Self.treeState(archive).filter { $0.value != "dir" }.keys.sorted() == ["a/new.csv", "a/taken.csv"])
        #expect(Self.read("a/taken.csv", in: archive) == "theirs")
        // Once outside, once next to the destination, and neither copy is left behind.
        #expect(staged.map { InboxAgentArchivePlanner.isInside($0, of: archive) } == [false, true])
        #expect(staged.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test("the no-replace rename refuses a taken name")
    func renameRefusesTakenName() throws {
        let folder = try Self.tempFolder("rename")
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write("one", "one", in: folder)
        try Self.write("two", "two", in: folder)
        #expect(AtomicFileWriter.renameWithoutReplacing(folder.appending(path: "one"), to: folder.appending(path: "two")) == .nameTaken)
        #expect(Self.read("two", in: folder) == "two")
        #expect(Self.read("one", in: folder) == "one")
    }

    // MARK: - Confirmed run

    @Test("a confirmed run archives the whole folder, stores only what is settled, and a second run adds nothing")
    func confirmedRunAndRerun() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeBatch(in: input)
            try Self.write("x", "3w/readme.txt", in: archive)
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            let plan = service.preview(request)
            let main = try #require(plan.measurements.first { $0.analysisInput == "run1/PN501_001_0deg_3w_FT_5K.csv" })
            #expect(main.status == "ready")
            #expect(plan.measurements.first { $0.folder == "run2" }?.status == "duplicateInBatch")
            #expect(plan.measurements.first { $0.folder == "other" }?.status == "needsAnswer")
            let inputBefore = Self.treeState(input)

            let first = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan))

            #expect(first.state == "done")
            #expect(Self.treeState(input) == inputBefore)
            // Every measurement that is not skipped is archived with its companion files, original names and bytes.
            // They are placed by rule under the sample and device folders; the measurement waiting for an answer is not.
            for path in ["run1/PN501_001_0deg_3w_FT_5K.csv", "run1/details/PN501_001_0deg_3w_FT_5K.log", "run2/PN501_001_0deg_3w_FT_5K.csv"] {
                #expect(Self.read("3w/PN501 001/0deg/" + path, in: archive) == Self.read(path, in: input))
            }
            #expect(Self.read("other/PN999_001_0deg_3w_FT_5K.csv", in: archive) == nil)
            #expect(first.archive.added == 3)
            let stored = try #require(first.measurements.first { $0.id == main.id })
            #expect(stored.archive.state == "done")
            #expect(stored.library.source == "stored")
            #expect(stored.library.sourceIDs.count == 1)
            // The duplicate copy and the measurement that waits for an answer are archived, not stored.
            #expect(first.measurements.first { $0.analysisInput.hasPrefix("run2/") }?.library.source == "notRun")
            #expect(first.measurements.first { $0.analysisInput.hasPrefix("other/") }?.library.source == "notRun")
            let shaMain = try #require(main.files.first { $0.role == "analysisInput" }?.sha256)
            let sources = try scenario.service.findSources(sha256: shaMain, ownedBySampleUID: scenario.uidA, rootURL: scenario.root)
            #expect(sources.map(\.id) == stored.library.sourceIDs)

            // The same plan again: nothing new in the archive and no second Source.
            let archiveAfter = Self.treeState(archive)
            let second = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan))
            #expect(second.state == "done")
            #expect(second.archive.added == 0)
            #expect(second.archive.alreadyPresent == 3)
            #expect(second.measurements.first { $0.id == main.id }?.library.sourceIDs == stored.library.sourceIDs)
            #expect(try scenario.service.findSources(sha256: shaMain, ownedBySampleUID: scenario.uidA, rootURL: scenario.root).count == 1)
            #expect(Self.treeState(archive) == archiveAfter)
            #expect(Self.treeState(input) == inputBefore)
            #expect(second.notes.contains { $0.contains("only added") })
        }
    }

    @Test("an empty file is discarded, not archived: it raises no question, is never stored, and the run still finishes")
    func emptyFileIsDiscarded() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeBatch(in: input)
            try Self.write("x", "3w/readme.txt", in: archive)
            try Self.write("", "empty/PN501_001_30deg_3w_FT_5K.csv", in: input)
            try Self.write("", "empty/PN999_001_30deg_3w_FT_5K.csv", in: input)
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            let plan = service.preview(request)
            let empties = plan.measurements.filter { $0.folder == "empty" }
            #expect(empties.count == 2 && empties.allSatisfy { $0.status == "discard" && $0.files.allSatisfy { $0.discard == "emptyMeasurement" } })
            #expect(plan.counts.discarded == 2)
            #expect(!plan.questions.contains { $0.subject.contains("PN501_001_30deg") || $0.subject.contains("empty") })

            var applier = Self.makeApplier(service)
            var trashed: [String] = []
            applier.trashInputFile = { trashed.append($0.lastPathComponent); try FileManager.default.removeItem(at: $0) }
            let result = applier.apply(.init(preview: request, confirmedPlan: plan))

            #expect(result.state == "done")
            #expect(trashed.sorted() == ["PN501_001_30deg_3w_FT_5K.csv", "PN999_001_30deg_3w_FT_5K.csv"])
            #expect(Self.read("3w/PN501 001/30deg/empty/PN501_001_30deg_3w_FT_5K.csv", in: archive) == nil)
            #expect(Self.read("empty/PN999_001_30deg_3w_FT_5K.csv", in: archive) == nil)
            #expect(result.measurements.filter { $0.analysisInput.hasPrefix("empty/") }.allSatisfy { $0.decision == "discard" })
            #expect(result.library.failed == 0)
        }
    }

    @Test("a same-name file with other bytes is left alone; keeping both cannot authorize storing unarchived bytes")
    func archiveConflictKeepsBoth() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeBatch(in: input)
            try Self.write("x", "3w/readme.txt", in: archive)
            try Self.write("older version", "3w/PN501 001/0deg/run1/PN501_001_0deg_3w_FT_5K.csv", in: archive)
            let service = Self.makeService()
            var request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded")

            // Not answered yet: nothing of that measurement is copied and it is not stored.
            let waiting = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: service.preview(request)))
            let pending = try #require(waiting.measurements.first { $0.analysisInput.hasPrefix("run1/") })
            #expect(pending.archive.state == "conflict")
            #expect(pending.library.source == "notRun")
            #expect(Self.read("3w/PN501 001/0deg/run1/details/PN501_001_0deg_3w_FT_5K.log", in: archive) == nil)
            #expect(Self.read("3w/PN501 001/0deg/run1/PN501_001_0deg_3w_FT_5K.csv", in: archive) == "older version")

            request.answers = .init(answers: [.init(question: "archive-conflict:3w/PN501 001/0deg", sampleUID: nil, workflowID: nil, skip: true)])
            let plan = service.preview(request)
            let result = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan))

            #expect(result.state == "partial")
            let main = try #require(result.measurements.first { $0.analysisInput.hasPrefix("run1/") })
            #expect(main.archive.state == "doneSkippingConflicts")
            #expect(main.library.source == "failed")
            #expect(result.library.stored == 0)
            #expect(Self.read(main.analysisInput, in: input) == "t,v\n1,2\n")
            #expect(Self.read("3w/PN501 001/0deg/run1/PN501_001_0deg_3w_FT_5K.csv", in: archive) == "older version")
            #expect(Self.read("3w/PN501 001/0deg/run1/details/PN501_001_0deg_3w_FT_5K.log", in: archive) == "log")
            #expect(main.library.sourceIDs.isEmpty)
        }
    }

    @Test("a file changed after the confirmation writes nothing under the old plan and lists the change")
    func stalePlanWritesNothing() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeBatch(in: input)
            try Self.write("x", "3w/readme.txt", in: archive)
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            let plan = service.preview(request)
            try Self.write("t,v\n9,9\n", "run1/PN501_001_0deg_3w_FT_5K.csv", in: input)
            try Self.write("t,v\n5,6\n", "late/PN502_001_0deg_3w_FT_5K.csv", in: input)
            let before = [Self.treeState(input), Self.treeState(archive), Self.treeState(scenario.root)]

            let result = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan))

            #expect(result.state == "stale")
            #expect([Self.treeState(input), Self.treeState(archive), Self.treeState(scenario.root)] == before)
            #expect(result.measurements.isEmpty)
            let changed = try #require(plan.measurements.first { $0.analysisInput.hasPrefix("run1/") })
            #expect(result.changes.contains { $0.measurementID == changed.id && $0.what.contains("content changed") })
            #expect(result.changes.contains { $0.what.contains("new measurement") })
        }
    }

    @Test("when the app holds the Library, the archive is still added and the Library is not written")
    func libraryHeldByTheApp() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let locks = try Self.tempFolder("locks")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, locks, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeBatch(in: input)
            try Self.write("x", "3w/readme.txt", in: archive)
            let app = LibraryWriteLease(lockDirectory: locks)
            #expect(app.acquire(rootURL: scenario.root) == .writable)
            defer { app.release() }
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            let plan = service.preview(request)
            let libraryBefore = Self.treeState(scenario.root)

            let agentLease = LibraryWriteLease(lockDirectory: locks)
            var applier = Self.makeApplier(service)
            applier.lease = agentLease
            let result = LibraryWriteLease.$testScoped.withValue(agentLease) {
                applier.apply(.init(preview: request, confirmedPlan: plan))
            }

            #expect(result.state == "partial")
            #expect(result.library.state == "readOnly")
            #expect(result.archive.added == 3)
            #expect(Self.treeState(scenario.root) == libraryBefore)
            #expect(result.measurements.first { $0.analysisInput.hasPrefix("run1/") }?.library.source == "readOnly")
        }
    }

    @Test("a folder that is not a V2 Library is never written")
    func notAV2Library() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let library = try Self.tempFolder("library")
            defer { [input, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", "run1/PN501_001_0deg_3w_FT_5K.csv", in: input)
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: library, archiveRoot: nil, answers: nil, rulesBook: "seeded")
            let plan = service.preview(request)

            let result = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan))

            #expect(Self.treeState(library).isEmpty)
            #expect(result.measurements.allSatisfy { !["stored", "alreadyStored"].contains($0.library.source) })
        }
    }

    @Test("several Library samples that fit are offered as candidates, never picked")
    func severalSamplesFit() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            let twin = try AssetTestSupport.makeSample(store: scenario.store, root: scenario.root, batch: "PN501")
            try Self.write("t,v\n1,2\n", "run1/PN501_001_0deg_3w_FT_5K.csv", in: input)

            let preview = Self.makeService().preview(.init(inputRoot: input, libraryRoot: scenario.root, archiveRoot: nil, answers: nil, rulesBook: "seeded"))

            let measurement = try #require(preview.measurements.first)
            #expect(measurement.sample.sampleUID == nil)
            #expect(measurement.status == "needsAnswer")
            let question = try #require(preview.questions.first { $0.kind == "sampleSeveralInLibrary" })
            #expect(Set(question.candidates.map(\.value)) == Set([scenario.uidA, try #require(twin.sampleUID)]))
        }
    }

    @Test("the command line runs a confirmed plan and exits 3 when the plan is stale")
    func commandLineApply() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let out = try Self.tempFolder("out")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, out, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeBatch(in: input)
            try Self.write("x", "3w/readme.txt", in: archive)
            let seeded = Self.treeState(archive)
            var environment = InboxAgentCommandLine.Environment()
            environment.configureRules = { "seeded" }
            environment.isolation = nil
            environment.makeService = { Self.makeService() }
            let common = ["--input", input.path, "--library", scenario.root.path, "--archive-root", archive.path]
            let planURL = out.appending(path: "plan.json")
            _ = try InboxAgentCommandLine.run(command: "preview", arguments: ["SpinLab", "--inbox-agent", "preview"] + common + ["--out", planURL.path], environment: environment)

            #expect(throws: (any Error).self) {
                _ = try InboxAgentCommandLine.run(command: "apply", arguments: ["SpinLab", "--inbox-agent", "apply"] + common, environment: environment)
            }
            #expect(throws: (any Error).self) {
                _ = try InboxAgentCommandLine.run(command: "apply", arguments: ["SpinLab", "--inbox-agent", "apply", "--plan", planURL.path] + common + ["--out", archive.appending(path: "result.json").path], environment: environment)
            }
            #expect(Self.treeState(archive) == seeded)

            try Self.write("t,v\n7,7\n", "other/PN999_001_0deg_3w_FT_5K.csv", in: input)
            let stale = try InboxAgentCommandLine.run(command: "apply", arguments: ["SpinLab", "--inbox-agent", "apply", "--plan", planURL.path] + common, environment: environment)
            #expect(stale.exitCode == 3)
            #expect(stale.output?.contains("\"stale\"") == true)
            #expect(Self.treeState(archive) == seeded)
        }
    }
}
