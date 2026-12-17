import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #563: flat input is placed in the personal archive by rule, and verified input files are deleted. Synthetic folders and test Libraries only.
@Suite("InboxAgent flat archive", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct InboxAgentFlatArchiveTests {
    private static func tempFolder(_ tag: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-agent-flat-\(tag)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private static func write(_ text: String, _ relative: String, in root: URL) throws {
        let url = root.appending(path: relative, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static func read(_ relative: String, in root: URL) -> String? {
        (try? Data(contentsOf: root.appending(path: relative, directoryHint: .notDirectory))).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func exists(_ relative: String, in root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: relative).path)
    }

    private static func makeService() -> InboxAgentPreviewService {
        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        return InboxAgentPreviewService(
            importPipeline: pipeline,
            draftBuilder: InboxConfirmationDraftBuilder(
                metadataExtension: pipeline.metadataExtension,
                sampleRegistry: SnapshotSampleRegistryIndex(snapshot: .empty()),
                workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions
            )
        )
    }

    private static func makeApplier(_ service: InboxAgentPreviewService) -> InboxAgentApplyService {
        InboxAgentApplyService(previewService: service, workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions)
    }

    private static let main = "PN501_001_0deg_3w_FT_5K.csv"
    private static let other = "PN501_001_30deg_3w_FT_5K.csv"
    private static let unknownSample = "PN999_001_0deg_3w_FT_5K.csv"

    /// A flat input: two measurements of sample PN501, one of a sample the Library does not have, and a loose note.
    private static func writeFlat(in input: URL) throws {
        try write("t,v\n1,2\n", main, in: input)
        try write("t,v\n3,4\n", other, in: input)
        try write("t,v\n5,6\n", unknownSample, in: input)
        try write("note", "notes.pdf", in: input)
    }

    @Test("flat input gets its archive destination by rule, reusing existing folders, with each part's source")
    func previewPlacesFlatInput() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeFlat(in: input)
            try Self.write("old", "3w/PN501 001/90deg/x.csv", in: archive)
            let before = try Self.tree(input) + Self.tree(archive)

            let plan = Self.makeService().preview(.init(inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded"))

            #expect(try Self.tree(input) + Self.tree(archive) == before)
            let m = try #require(plan.measurements.first { $0.analysisInput == Self.main })
            #expect(m.status == "ready")
            #expect(m.personalArchive.plan == "copy")
            #expect(m.personalArchive.destination == "3w/PN501 001/0deg")
            #expect(m.files.first?.archivePath == "3w/PN501 001/0deg/\(Self.main)")
            let parts = try #require(m.personalArchive.segments)
            #expect(parts.typeFolder.source == "folder" && parts.sampleFolder.source == "folder")
            #expect(parts.deviceFolder.value == "0deg" && parts.deviceFolder.source == "rule")
            // The sample the Library lacks is asked about, not guessed, and has no destination.
            let missing = try #require(plan.measurements.first { $0.analysisInput == Self.unknownSample })
            #expect(missing.status == "needsAnswer")
            #expect(missing.personalArchive.plan == "pending" && missing.personalArchive.destination == nil)
            #expect(plan.questions.contains { $0.kind == "sampleNotInLibrary" })
            #expect(plan.unplacedFiles == ["notes.pdf"])
            let cleanup = Dictionary(uniqueKeysWithValues: plan.inputCleanup.map { ($0.path, $0.action) })
            #expect(cleanup[Self.main] == "clean" && cleanup[Self.unknownSample] == "keep" && cleanup["notes.pdf"] == "keep")
        }
    }

    @Test("with no matching archive folder the type is asked, and an answer places the file")
    func missingTypeFolderIsAsked() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", Self.main, in: input)
            try Self.write("x", "AHE/readme.txt", in: archive)
            let service = Self.makeService()
            var request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded")

            let asked = service.preview(request)
            let question = try #require(asked.questions.first { $0.kind == "archiveTypeFolder" })
            #expect(question.candidates.map(\.value) == ["AHE"])
            #expect(asked.measurements[0].status == "needsAnswer")
            #expect(asked.measurements[0].personalArchive.plan == "pending")

            request.answers = .init(answers: [.init(question: question.id, archiveFolder: "3w")])
            let answered = service.preview(request)
            #expect(answered.questions.isEmpty)
            #expect(answered.measurements[0].personalArchive.destination == "3w/PN501 001/0deg")
            #expect(answered.measurements[0].personalArchive.segments?.typeFolder.source == "answer")
            #expect(answered.measurements[0].personalArchive.segments?.sampleFolder.source == "rule")
        }
    }

    @Test("a confirmed run archives by rule, deletes only verified input, leaves the rest, and a rerun is quiet")
    func cleanVerifiedInput() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeFlat(in: input)
            try Self.write("t,v\n3,4\n", "3w/PN501 001/30deg/\(Self.other)", in: archive)
            try Self.write("theirs", "3w/PN501 001/0deg/\(Self.main)", in: archive)
            let service = Self.makeService()
            var request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            // The first file's archive name is taken by other bytes: kept, and the researcher keeps both.
            request.answers = .init(answers: [.init(question: "archive-conflict:3w/PN501 001/0deg", skip: true)])
            let plan = service.preview(request)
            #expect(plan.measurements.first { $0.analysisInput == Self.main }?.personalArchive.plan == "copySkippingConflicts")
            let archiveBefore = try Self.tree(archive)

            // Without --clean-input nothing is deleted.
            let plain = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan))
            #expect(plain.cleanup?.requested == false)
            #expect(Self.exists(Self.other, in: input) && Self.exists(Self.main, in: input))
            #expect(Self.read("3w/PN501 001/0deg/\(Self.main)", in: archive) == "theirs")
            #expect(Self.read("3w/PN501 001/30deg/\(Self.other)", in: archive) == "t,v\n3,4\n")
            #expect(plain.archive.added == 0)
            #expect(try Self.tree(archive) == archiveBefore)

            let done = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan, cleanInput: true))
            #expect(done.cleanup?.deleted == 1)
            // Verified (archive bytes match, Source stored): gone. Conflict, waiting and loose files: still there.
            #expect(!Self.exists(Self.other, in: input))
            #expect(Self.exists(Self.main, in: input) && Self.exists(Self.unknownSample, in: input) && Self.exists("notes.pdf", in: input))
            #expect(done.cleanup?.files.first { $0.path == Self.main }?.outcome == "kept")
            #expect(done.measurements.first { $0.analysisInput == Self.other }?.library.source == "stored")
            #expect(try Self.tree(archive) == archiveBefore)
            #expect(done.otherFiles.first { $0.path == "notes.pdf" }?.outcome == "notPlaced")

            // A fresh preview of what is left; its run deletes nothing more and stores nothing twice.
            let again = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: service.preview(request), cleanInput: true))
            #expect(again.cleanup?.deleted == 0)
            #expect(try Self.tree(archive) == archiveBefore)
        }
    }

    @Test("input fully cleaned by an earlier run: running the same plan again changes nothing and reports done")
    func rerunAfterFullCleanIsIdempotent() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", Self.main, in: input)
            try Self.write("t,v\n3,4\n", Self.other, in: input)
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            let plan = service.preview(request)
            try? FileManager.default.createDirectory(at: archive.appending(path: "3w"), withIntermediateDirectories: true)

            let plan2 = service.preview(request)
            let first = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan2, cleanInput: true))
            #expect(first.state == "done")
            #expect(first.cleanup?.deleted == 2)
            #expect(try Self.tree(input).isEmpty)
            #expect(Self.read("3w/PN501 001/0deg/\(Self.main)", in: archive) == "t,v\n1,2\n")
            _ = plan

            let archiveAfter = try Self.tree(archive)
            let second = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan2, cleanInput: true))
            #expect(second.state == "done")
            #expect(second.archive.added == 0 && second.cleanup?.deleted == 0)
            #expect(try Self.tree(archive) == archiveAfter)
        }
    }

    @Test("a Source that is not in the Library keeps the input file; an input that is the archive is never cleaned")
    func unverifiedAndArchiveInputAreKept() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", Self.main, in: input)
            try Self.write("", "empty/PN501_001_60deg_3w_FT_5K.csv", in: input)
            try Self.write("a", "3w/x.csv", in: archive)
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: nil, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            let plan = service.preview(request)

            // No Library: the measurement cannot be stored, so its input stays even though the archive copy is checked.
            let result = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan, cleanInput: true))
            #expect(Self.exists(Self.main, in: input))
            #expect(result.cleanup?.files.first { $0.path == Self.main }?.outcome == "kept")

            // The input folder inside the archive: those files are the archive.
            let inside = InboxAgentPreviewService.Request(inputRoot: archive.appending(path: "3w"), libraryRoot: nil, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            let archived = Self.makeApplier(service).apply(.init(preview: inside, confirmedPlan: service.preview(inside), cleanInput: true))
            #expect(Self.read("3w/x.csv", in: archive) == "a")
            #expect(archived.cleanup?.requested == false || archived.cleanup?.deleted == 0)
        }
    }

    @Test("an emptied input does not read as done when the archive no longer holds the confirmed files")
    func emptyInputWithMissingArchiveIsStale() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", Self.main, in: input)
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            try FileManager.default.createDirectory(at: archive.appending(path: "3w"), withIntermediateDirectories: true)
            let plan = service.preview(request)
            #expect(Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan, cleanInput: true)).cleanup?.deleted == 1)

            try FileManager.default.removeItem(at: archive.appending(path: "3w/PN501 001"))
            let again = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan, cleanInput: true))
            #expect(again.state == "stale")
        }
    }

    @Test("a folder named like a measurement file is never an input and never deleted")
    func folderWithMeasurementNameIsNotAnInput() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            defer { [input, archive].forEach { try? FileManager.default.removeItem(at: $0) } }
            try FileManager.default.createDirectory(at: input.appending(path: Self.main), withIntermediateDirectories: true)
            try Self.write("", ".\(Self.main).icloud", in: input)
            let plan = Self.makeService().preview(.init(inputRoot: input, libraryRoot: nil, archiveRoot: archive, answers: nil, rulesBook: "seeded"))
            #expect(plan.measurements.isEmpty)
            #expect(plan.inputCleanup.allSatisfy { $0.action != "clean" })
        }
    }

    private static func tree(_ root: URL) throws -> [String] {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])?.compactMap { $0 as? URL } ?? []
        return files.compactMap { url -> String? in
            guard !url.lastPathComponent.hasSuffix("-wal"), !url.lastPathComponent.hasSuffix("-shm") else { return nil }
            let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            let data = isFile ? ((try? Data(contentsOf: url)).map { AssetHashing.sha256Hex($0) } ?? "") : "dir"
            return InboxAgentMeasurementScanner.relativePath(of: url, root: root) + "=" + data
        }.sorted()
    }
}
