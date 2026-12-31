import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #576, #592, #587: files of no single measurement follow their nearest measurement, emptied input folders are removed,
/// unreadable folders are reported, and a partly finished cleanup points to a new preview. Synthetic folders and test
/// Libraries only.
@Suite("InboxAgent other files, emptied folders and unreadable folders", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct InboxAgentOtherFilesTests {
    private static func tempFolder(_ tag: String) throws -> URL {
        try makeTestInputFolder("spinlab-agent-other-\(tag)")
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
        FileManager.default.fileExists(atPath: relative == "." ? root.path : root.appending(path: relative).path)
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

    /// A test Library with the sample PN999 on STO(110).
    private static func makeLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Other_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = LibraryStore()
        try store.initializeV2Library(at: root)
        let outcome = NativeSampleCreationService().createSample(
            draft: CreateNativeSampleDraft(batchId: "PN999", substrateDescription: "STO(110)", sampleUID: SampleIdentityRule.makeRandomUID()),
            rootURL: root, libraryStore: store, settings: .default
        )
        guard case .success = outcome else { throw AppError.state("sample creation failed: \(outcome)") }
        return root
    }

    /// Every file and folder under `root` with its bytes' hash, so "unchanged" means unchanged.
    private static func tree(_ root: URL) -> [String] {
        let urls = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])?.compactMap { $0 as? URL } ?? []
        return urls.compactMap { url -> String? in
            guard !url.lastPathComponent.hasSuffix("-wal"), !url.lastPathComponent.hasSuffix("-shm") else { return nil }
            let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            let data = isFile ? ((try? Data(contentsOf: url)).map { AssetHashing.sha256Hex($0) } ?? "") : "dir"
            return InboxAgentMeasurementScanner.relativePath(of: url, root: root) + "=" + data
        }.sorted()
    }

    private struct Folders {
        let input: URL, archive: URL, library: URL
        func remove() {
            [input, archive, library].forEach { try? FileManager.default.removeItem(at: $0) }
        }
        var request: InboxAgentPreviewService.Request {
            .init(inputRoot: input, libraryRoot: library, archiveRoot: archive, answers: nil, rulesBook: "seeded")
        }
    }

    private static func folders() throws -> Folders {
        let folders = Folders(input: try tempFolder("input"), archive: try tempFolder("archive"), library: try makeLibrary())
        try write("x", "3w/readme.txt", in: folders.archive)
        return folders
    }

    private static let ts = "PPMS_20260102_0304"
    private static let csv = "PN999_SRO110_0deg_123w.csv"
    private static let dest = "3w/PN999 110/0deg"

    /// A layered input as it comes off the instrument: a batch folder with its own log, a measurement folder with its
    /// log, and the instrument run folder.
    private static func writeLayered(in input: URL) throws {
        try write("t,v\n1,2\n", "BATCH/PN999_run/\(ts)/\(csv)", in: input)
        try write("full\n", "BATCH/PN999_run/\(ts)/details/\(csv.replacingOccurrences(of: ".csv", with: "_full.csv"))", in: input)
        try write("log", "BATCH/PN999_run/\(ts)/details/run.log", in: input)
        try write("png", "BATCH/PN999_run/\(ts)/run_plots_snapshot.png", in: input)
        try write("batch log", "BATCH/batch.notes", in: input)
        try write("measurement log", "BATCH/PN999_run/measure.notes", in: input)
    }

    // MARK: - #576 other files follow the nearest measurement

    @Test("batch-level and measurement-level logs go under type/batch face/device; nothing lands at the archive root")
    func layeredLogsFollowTheirMeasurement() throws {
        try withSeededRulesBook { _, _ in
            let f = try Self.folders()
            defer { f.remove() }
            try Self.writeLayered(in: f.input)
            try Self.write("", "BATCH/PN999_run/.DS_Store", in: f.input)
            try Self.write("", "BATCH/.DS_Store", in: f.input)
            let service = Self.makeService()

            let plan = service.preview(f.request)
            let other = Dictionary(uniqueKeysWithValues: plan.otherFiles.map { ($0.path, $0.archivePath) })
            #expect(other["BATCH/batch.notes"] == "\(Self.dest)/batch.notes")
            #expect(other["BATCH/PN999_run/measure.notes"] == "\(Self.dest)/measure.notes")
            #expect(plan.unplacedFiles.isEmpty)
            #expect(plan.inputCleanup.count == 6 && plan.inputCleanup.allSatisfy { $0.action == "clean" })

            let result = Self.makeApplier(service).apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            #expect(result.state == "done")
            #expect(Self.read("\(Self.dest)/batch.notes", in: f.archive) == "batch log")
            #expect(Self.read("\(Self.dest)/measure.notes", in: f.archive) == "measurement log")
            #expect(Self.read("\(Self.dest)/\(Self.ts)/details/run.log", in: f.archive) == "log")
            #expect((try FileManager.default.contentsOfDirectory(atPath: f.archive.path)).sorted() == ["3w"])
            #expect(result.cleanup?.deleted == 6)

            // #576 (Jack 2026-12-17): the emptied input tree, .DS_Store-only folders included, is gone up to the input root.
            #expect(!Self.exists(".", in: f.input))
            #expect(Set(result.cleanup?.removedFolders ?? []) == [
                "BATCH/PN999_run/\(Self.ts)/details", "BATCH/PN999_run/\(Self.ts)", "BATCH/PN999_run", "BATCH", ".",
            ])

            // Running the same plan again finds nothing to do, reports done and changes nothing.
            let archiveAfter = Self.tree(f.archive)
            let again = Self.makeApplier(service).apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            #expect(again.state == "done")
            #expect(again.archive.added == 0 && again.cleanup?.deleted == 0)
            #expect(Self.tree(f.archive) == archiveAfter)
        }
    }

    @Test("a log at a level shared by two devices has no destination, is kept with its reason, and preview and run agree")
    func logSharedByTwoDevicesIsKept() throws {
        try withSeededRulesBook { _, _ in
            let f = try Self.folders()
            defer { f.remove() }
            try Self.write("t,v\n1,2\n", "BATCH/r0/PN999_SRO110_0deg_123w.csv", in: f.input)
            try Self.write("t,v\n3,4\n", "BATCH/r90/PN999_SRO110_90deg_123w.csv", in: f.input)
            try Self.write("batch log", "BATCH/batch.notes", in: f.input)
            let service = Self.makeService()

            let plan = service.preview(f.request)
            #expect(Set(plan.measurements.compactMap(\.personalArchive.destination)) == ["3w/PN999 110/0deg", "3w/PN999 110/90deg"])
            #expect(plan.unplacedFiles == ["BATCH/batch.notes"])
            #expect(plan.otherFiles.first { $0.path == "BATCH/batch.notes" }?.archivePath == nil)
            let entry = try #require(plan.inputCleanup.first { $0.path == "BATCH/batch.notes" })
            #expect(entry.action == "keep")
            #expect(entry.reason?.contains("different archive folders") == true)

            let result = Self.makeApplier(service).apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            #expect(Self.read("BATCH/batch.notes", in: f.input) == "batch log")
            #expect(result.otherFiles.first { $0.path == "BATCH/batch.notes" }?.outcome == "notPlaced")
            #expect(!Self.exists("BATCH", in: f.archive) && !Self.exists("batch.notes", in: f.archive))
            // Every file: "clean" in the preview is "deleted" in the run, "keep" is "kept".
            let outcomes = Dictionary(uniqueKeysWithValues: (result.cleanup?.files ?? []).map { ($0.path, $0.outcome) })
            #expect(outcomes.count == plan.inputCleanup.count)
            for planned in plan.inputCleanup {
                #expect(outcomes[planned.path] == (planned.action == "clean" ? "deleted" : "kept"), "\(planned.path)")
            }
            // The device folders were emptied and removed; the batch folder still holds the log and stays.
            #expect(!Self.exists("BATCH/r0", in: f.input) && !Self.exists("BATCH/r90", in: f.input))
            #expect(Set(result.cleanup?.removedFolders ?? []) == ["BATCH/r0", "BATCH/r90"])
        }
    }

    @Test("a folder that still holds a file stays, with every folder above it")
    func folderWithRemainingFileStays() throws {
        try withSeededRulesBook { _, _ in
            let f = try Self.folders()
            defer { f.remove() }
            try Self.writeLayered(in: f.input)
            try Self.write("", "BATCH/PN999_run/.DS_Store", in: f.input)
            // A hidden file is never part of a plan, so it is never deleted, and its folder stays.
            try Self.write("mine", "BATCH/keep/.private", in: f.input)
            let service = Self.makeService()
            let plan = service.preview(f.request)
            let result = Self.makeApplier(service).apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            #expect(result.cleanup?.deleted == 6)
            #expect(Self.read("BATCH/keep/.private", in: f.input) == "mine")
            #expect(!Self.exists("BATCH/PN999_run", in: f.input))
            #expect(Set(result.cleanup?.removedFolders ?? []) == ["BATCH/PN999_run/\(Self.ts)/details", "BATCH/PN999_run/\(Self.ts)", "BATCH/PN999_run"])
        }
    }

    @Test("a hidden folder in the input is never removed: it and every folder above it stay; .DS_Store is still ignored")
    func hiddenFolderStays() throws {
        try withSeededRulesBook { _, _ in
            let f = try Self.folders()
            defer { f.remove() }
            try Self.writeLayered(in: f.input)
            try Self.write("", "BATCH/PN999_run/\(Self.ts)/details/.DS_Store", in: f.input)
            try FileManager.default.createDirectory(
                at: f.input.appending(path: "BATCH/PN999_run/\(Self.ts)/.Trashes", directoryHint: .isDirectory), withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(at: f.input.appending(path: ".Spotlight-V100", directoryHint: .isDirectory), withIntermediateDirectories: true)
            let service = Self.makeService()
            let plan = service.preview(f.request)
            let result = Self.makeApplier(service).apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            #expect(result.cleanup?.deleted == 6)
            #expect(Self.exists("BATCH/PN999_run/\(Self.ts)/.Trashes", in: f.input))
            #expect(Self.exists(".Spotlight-V100", in: f.input))
            #expect(!Self.exists("BATCH/PN999_run/\(Self.ts)/details", in: f.input))
            #expect(Set(result.cleanup?.removedFolders ?? []) == ["BATCH/PN999_run/\(Self.ts)/details"])
        }
    }

    @Test("input already in the archive layout: a file at a level with no single measurement keeps its path and is cleaned")
    func archiveLayoutKeepsItsPath() throws {
        try withSeededRulesBook { _, _ in
            let f = try Self.folders()
            defer { f.remove() }
            try Self.write("t,v\n1,2\n", "3w/PN999 110/0deg/\(Self.ts)/PN999_SRO110_0deg_123w.csv", in: f.input)
            try Self.write("t,v\n3,4\n", "3w/PN999 110/90deg/PPMS_20260102_0305/PN999_SRO110_90deg_123w.csv", in: f.input)
            try Self.write("notes", "3w/PN999 110/notes.notes", in: f.input)
            let service = Self.makeService()

            let plan = service.preview(f.request)
            #expect(Set(plan.measurements.compactMap(\.personalArchive.destination)) == ["3w/PN999 110/0deg", "3w/PN999 110/90deg"])
            #expect(plan.unplacedFiles.isEmpty, "\(plan.unplacedFiles) \(plan.otherFiles.map(\.path))")
            #expect(plan.otherFiles.first { $0.path == "3w/PN999 110/notes.notes" }?.archivePath == "3w/PN999 110/notes.notes")
            #expect(plan.inputCleanup.first { $0.path == "3w/PN999 110/notes.notes" }?.action == "clean")

            let result = Self.makeApplier(service).apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            #expect(result.state == "done")
            #expect(Self.read("3w/PN999 110/notes.notes", in: f.archive) == "notes")
            #expect(!Self.exists("3w/PN999 110/notes.notes", in: f.input))
        }
    }

    @Test("input whose outer folders are not the measurements' type and batch face: a shared-level file stays with its reason")
    func otherLayoutSharedFileIsKept() throws {
        try withSeededRulesBook { _, _ in
            let f = try Self.folders()
            defer { f.remove() }
            try Self.write("t,v\n1,2\n", "3w/PN999 001/r0/PN999_SRO110_0deg_123w.csv", in: f.input)
            try Self.write("t,v\n3,4\n", "3w/PN999 001/r90/PN999_SRO110_90deg_123w.csv", in: f.input)
            try Self.write("notes", "3w/PN999 001/notes.notes", in: f.input)
            let service = Self.makeService()

            let plan = service.preview(f.request)
            #expect(plan.unplacedFiles == ["3w/PN999 001/notes.notes"], "\(plan.otherFiles.map(\.path)) \(plan.measurements.compactMap(\.personalArchive.destination))")
            let entry = try #require(plan.inputCleanup.first { $0.path == "3w/PN999 001/notes.notes" })
            #expect(entry.action == "keep" && entry.reason?.contains("different archive folders") == true)
            let result = Self.makeApplier(service).apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            #expect(Self.read("3w/PN999 001/notes.notes", in: f.input) == "notes")
            #expect(!Self.exists("3w/PN999 001", in: f.archive))
            #expect(result.otherFiles.first { $0.path == "3w/PN999 001/notes.notes" }?.outcome == "notPlaced")
        }
    }

    // MARK: - #592 unreadable folders are reported

    @Test("an unreadable subfolder is listed, never cleaned, and its parents stay", .enabled(if: getuid() != 0))
    func unreadableFolderIsReported() throws {
        try withSeededRulesBook { _, _ in
            let f = try Self.folders()
            let locked = f.input.appending(path: "BATCH/locked", directoryHint: .isDirectory)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
                f.remove()
            }
            try Self.write("t,v\n1,2\n", "BATCH/run/\(Self.csv)", in: f.input)
            try Self.write("secret", "BATCH/locked/secret.log", in: f.input)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
            let service = Self.makeService()

            let plan = service.preview(f.request)
            #expect(plan.unreadable == ["BATCH/locked"])
            #expect(plan.counts.unreadable >= 1)
            #expect(plan.inputCleanup.first { $0.path == "BATCH/locked" }?.action == "keep")
            #expect(plan.notes.contains { $0.contains("could not be read") })

            let result = Self.makeApplier(service).apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            #expect(result.cleanup?.deleted == 1)
            #expect(result.cleanup?.files.first { $0.path == "BATCH/locked" }?.outcome == "kept")
            #expect(Self.exists("BATCH/locked", in: f.input))
            #expect(Set(result.cleanup?.removedFolders ?? []) == ["BATCH/run"])
        }
    }

    // MARK: - #587 a partly finished cleanup points to a new preview

    @Test("cleanup checks the next input again after removing the first")
    func changedDuringCleanup() throws {
        try withSeededRulesBook { _, _ in
            let f = try Self.folders()
            defer { f.remove() }
            try Self.writeLayered(in: f.input)
            let service = Self.makeService()
            let plan = service.preview(f.request)
            let next = try #require(plan.inputCleanup.filter { $0.action == "clean" }.dropFirst().first)
            var applier = Self.makeApplier(service)
            var first = true
            applier.removeInputFile = { url in
                try FileManager.default.removeItem(at: url)
                if first {
                    first = false
                    try Self.write("changed", next.path, in: f.input)
                }
            }
            let result = applier.apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            let kept = try #require(result.cleanup?.files.first { $0.path == next.path })
            #expect(kept.outcome == "kept")
            #expect(kept.reason == "The input file changed or cannot be read.")
            #expect(try Data(contentsOf: f.input.appending(path: next.path)) == Data("changed".utf8))
        }
    }

    @Test("a delete that fails on the second file: partial, says preview again, and the old plan is stale")
    func partialCleanupSaysPreviewAgain() throws {
        try withSeededRulesBook { _, _ in
            let f = try Self.folders()
            defer { f.remove() }
            try Self.writeLayered(in: f.input)
            let service = Self.makeService()
            let plan = service.preview(f.request)

            var applier = Self.makeApplier(service)
            var calls = 0
            applier.removeInputFile = { url in
                calls += 1
                if calls == 2 { throw AppError.state("injected delete failure") }
                try FileManager.default.removeItem(at: url)
            }
            let result = applier.apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            #expect(result.state == "partial")
            #expect(result.cleanup?.failed == 1 && result.cleanup?.deleted == 5)
            #expect(result.detail?.contains("preview again") == true)
            #expect(result.notes.contains { $0.contains("Preview the input folder again") })
            #expect(!result.notes.contains { $0.contains("Run the same plan again") })

            let archiveBefore = Self.tree(f.archive), libraryBefore = Self.tree(f.library), inputBefore = Self.tree(f.input)
            let rerun = Self.makeApplier(service).apply(.init(preview: f.request, confirmedPlan: plan, cleanInput: true))
            #expect(rerun.state == "stale")
            #expect(Self.tree(f.archive) == archiveBefore && Self.tree(f.library) == libraryBefore && Self.tree(f.input) == inputBefore)

            // The new plan finishes it without a second archive copy or Source.
            let fresh = service.preview(f.request)
            let finished = Self.makeApplier(service).apply(.init(preview: f.request, confirmedPlan: fresh, cleanInput: true))
            #expect(finished.state == "done")
            #expect(finished.archive.added == 0)
            #expect(!Self.exists(".", in: f.input))
        }
    }

    // MARK: - Placement rule

    @Test("placement: an instrument folder level keeps its folder; no measurement or a shared target means no destination")
    func placementRule() {
        func measurement(_ folder: String, _ destination: String?) -> InboxAgentPreview.Measurement {
            var m = InboxAgentPreview.Measurement.placeholder
            m.folder = folder
            m.personalArchive = .init(plan: destination == nil ? "pending" : "copy", destination: destination, detail: nil)
            return m
        }
        func file(_ path: String) -> InboxAgentPreview.FileEntry {
            .init(path: path, role: "other", bytes: 1, state: "local", sha256: "x")
        }
        let measurements = [measurement("B/run/\(Self.ts)", Self.dest)]
        let placed = InboxAgentOtherFilePlacement.place(
            [file("B/run/\(Self.ts)/extra.log"), file("B/notes/a.txt"), file("B/run/a.txt"), file("elsewhere.txt")],
            measurements: measurements, archiveState: "given"
        )
        let paths = Dictionary(uniqueKeysWithValues: placed.files.map { ($0.path, $0.archivePath) })
        #expect(paths["B/run/\(Self.ts)/extra.log"] == "\(Self.dest)/\(Self.ts)/extra.log")
        #expect(paths["B/notes/a.txt"] == "\(Self.dest)/notes/a.txt")
        #expect(paths["B/run/a.txt"] == "\(Self.dest)/a.txt")
        // At the root, the one measurement is still the nearest one.
        #expect(paths["elsewhere.txt"] == "\(Self.dest)/elsewhere.txt")

        let colliding = InboxAgentOtherFilePlacement.place(
            [file("B/a.log"), file("B/run/A.log")], measurements: measurements, archiveState: "given"
        )
        #expect(Set(colliding.unplaced.keys) == ["B/a.log", "B/run/A.log"])
        #expect(colliding.files.allSatisfy { $0.archivePath == nil })

        let waiting = InboxAgentOtherFilePlacement.place(
            [file("B/a.log")], measurements: measurements + [measurement("B/other", nil)], archiveState: "given"
        )
        #expect(waiting.unplaced["B/a.log"]?.contains("no archive destination yet") == true)

        // Already in the archive layout: the first two folders are every measurement's type folder and batch face.
        let staged = [measurement("3w/PN999 110/0deg/\(Self.ts)", Self.dest), measurement("3w/PN999 110/90deg/r", "3w/PN999 110/90deg")]
        #expect(InboxAgentOtherFilePlacement.isArchiveLayout("3w/PN999 110/notes.notes", measurements: staged))
        #expect(!InboxAgentOtherFilePlacement.isArchiveLayout("3W/PN999 110/notes.notes", measurements: [measurement("3W/PN999 110/0deg/r", Self.dest)]))
        #expect(!InboxAgentOtherFilePlacement.isArchiveLayout("3w/notes.notes", measurements: staged))
        #expect(!InboxAgentOtherFilePlacement.isArchiveLayout(
            "3w/PN999 110/notes.notes", measurements: staged + [measurement("3w/PN999 110/x", nil)]
        ))

        let none = InboxAgentOtherFilePlacement.place([file("a.log")], measurements: [], archiveState: "given")
        #expect(none.unplaced["a.log"]?.contains("No measurement") == true)
        // Without a separate archive nothing is placed by this rule.
        #expect(InboxAgentOtherFilePlacement.place([file("a.log")], measurements: [], archiveState: "notGiven").unplaced.isEmpty)
    }
}
