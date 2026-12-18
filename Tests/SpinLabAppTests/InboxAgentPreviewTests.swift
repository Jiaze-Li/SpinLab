import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #528 phase 1: the local Agent's read-only preview. Synthetic folders only.
@Suite("InboxAgent preview", .serialized, .rulesGlobalState)
struct InboxAgentPreviewTests {
    // MARK: - Fixtures

    private static func tempFolder(_ tag: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-agent-\(tag)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private static func write(_ text: String, _ relative: String, in root: URL) throws {
        let url = root.appending(path: relative, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// Every file and folder under `root` with its size and content hash. SQLite's transient
    /// `-wal`/`-shm` side files are left out: they are created by any reader of the Library, the app included.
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

    private static func makeService(probe: InboxAgentFileProbe = InboxAgentFileProbe()) -> InboxAgentPreviewService {
        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        var service = InboxAgentPreviewService(
            importPipeline: pipeline,
            draftBuilder: InboxConfirmationDraftBuilder(
                metadataExtension: pipeline.metadataExtension,
                sampleRegistry: SnapshotSampleRegistryIndex(snapshot: .empty()),
                workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions
            )
        )
        service.scanner.probe = probe
        return service
    }

    private static let run = "PN501_001_0deg_3w_FT_100K-5K"

    /// A PPMS run folder (slim CSV, full CSV, log, picture), and a folder with two measurements, a note
    /// and a measurement iCloud has not downloaded.
    private static func writeBatch(in input: URL) throws {
        try write("slim", "123w/\(run)/\(run).csv", in: input)
        try write("full,1\n", "123w/\(run)/details/\(run)_full.csv", in: input)
        try write("log", "123w/\(run)/details/\(run).log", in: input)
        try write("png", "123w/\(run)/\(run)_plots_snapshot.png", in: input)
        try write("a,1\n", "flat/PN999_001_0deg_3w_FT_100K.csv", in: input)
        try write("b,2\n", "flat/PN999_001_30deg_3w_FT_100K.csv", in: input)
        try write("note", "flat/notes.pdf", in: input)
        try write("", "flat/.PN999_001_60deg_3w_FT_100K.csv.icloud", in: input)
    }

    // MARK: - Tests

    @Test("a preview writes nothing to the input folder, the archive or the Library")
    func previewWritesNothing() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, archive, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeBatch(in: input)
            try Self.write("different", "3w/PN501 001/0deg/\(Self.run)/\(Self.run).csv", in: archive)
            try Self.write("note", "flat/notes.pdf", in: archive)
            let before = [Self.treeState(input), Self.treeState(archive), Self.treeState(scenario.root)]

            let preview = Self.makeService().preview(.init(
                inputRoot: input, libraryRoot: scenario.root, archiveRoot: archive, answers: nil, rulesBook: "seeded"
            ))

            #expect([Self.treeState(input), Self.treeState(archive), Self.treeState(scenario.root)] == before)
            #expect(preview.library.state == "ready")
            #expect(preview.library.activeSampleCount == 2)
            #expect(preview.counts.measurements == 4)
            let full = try #require(preview.measurements.first { $0.analysisInput.hasSuffix("details/\(Self.run)_full.csv") })
            #expect(full.folder == "123w/\(Self.run)")
            #expect(full.files.first { $0.path.hasSuffix("/\(Self.run).csv") }?.role == "slimCopy")
            #expect(Set(full.files.filter { $0.role == "companion" }.map(\.path)) == [
                "123w/\(Self.run)/details/\(Self.run).log", "123w/\(Self.run)/\(Self.run)_plots_snapshot.png",
            ])
            // The run is placed by rule; the archive holds other bytes under one of its names, so that is asked, not replaced.
            #expect(full.personalArchive.plan == "conflict")
            #expect(full.personalArchive.destination == "3w/PN501 001/0deg")
            #expect(full.files.first { $0.path.hasSuffix("details/\(Self.run).log") }?.archivePath == "3w/PN501 001/0deg/\(Self.run)/details/\(Self.run).log")
            #expect(full.status == "needsAnswer")
            #expect(preview.questions.contains { $0.id == "archive-conflict:3w/PN501 001/0deg" && $0.measurementIDs.contains(full.id) })
            // The note in a folder with several measurements is archived, not imported; the archived copy is identical.
            #expect(preview.otherFiles.map(\.path).contains("flat/notes.pdf"))
            #expect(!preview.questions.contains { $0.subject == "flat/notes.pdf" })
            // The iCloud placeholder is a measurement that is not downloaded, never a missing one.
            let placeholder = try #require(preview.measurements.first { $0.analysisInput == "flat/PN999_001_60deg_3w_FT_100K.csv" })
            #expect(placeholder.status == "notDownloaded")
            #expect(placeholder.files.first?.sha256 == nil)
            #expect(preview.counts.notDownloaded == 1)
            #expect(preview.notes.contains { $0.contains("cloud placeholders") })
            #expect(!preview.planDigest.isEmpty)
        }
    }

    @Test("the same inputs give the same plan digest")
    func digestIsStable() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            defer { try? FileManager.default.removeItem(at: input) }
            try Self.writeBatch(in: input)
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: nil, archiveRoot: nil, answers: nil, rulesBook: "seeded")
            let first = service.preview(request)
            let second = service.preview(request)
            #expect(first.planDigest == second.planDigest)
            try Self.write("full,changed\n", "123w/\(Self.run)/details/\(Self.run)_full.csv", in: input)
            #expect(service.preview(request).planDigest != first.planDigest)
        }
    }

    @Test("a cloud placeholder is never read")
    func placeholderIsNotRead() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            defer { try? FileManager.default.removeItem(at: input) }
            try Self.write("x,1\n", "run/PN501_001_0deg_3w_FT_5K.csv", in: input)
            let file = input.appending(path: "run/PN501_001_0deg_3w_FT_5K.csv")
            // Unreadable on disk: if the preview tried to read it, the state would become "unreadable".
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
            var probe = InboxAgentFileProbe()
            probe.state = { $0.lastPathComponent == file.lastPathComponent ? .notDownloaded : InboxAgentFileProbe.liveState($0) }

            let preview = Self.makeService(probe: probe).preview(.init(inputRoot: input, libraryRoot: nil, archiveRoot: nil, answers: nil, rulesBook: "seeded"))

            let measurement = try #require(preview.measurements.first)
            #expect(measurement.status == "notDownloaded")
            #expect(measurement.files.first?.state == "notDownloaded")
            #expect(measurement.files.first?.sha256 == nil)
            #expect(measurement.library.plan == "notChecked")
        }
    }

    @Test("one doubt is asked once for every file it affects, and an answer settles it for this batch")
    func questionsAreAskedOnceAndAnswered() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeBatch(in: input)
            let service = Self.makeService()
            var request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: nil, answers: nil, rulesBook: "seeded")

            let preview = service.preview(request)
            let flat = preview.measurements.filter { $0.folder == "flat" }
            #expect(flat.count == 3)
            let sampleQuestions = preview.questions.filter { $0.kind == "sampleNotInLibrary" || $0.kind == "sampleUnknown" }
            let shared = try #require(sampleQuestions.first { Set($0.measurementIDs) == Set(flat.map(\.id)) })
            #expect(sampleQuestions.filter { $0.id == shared.id }.count == 1)
            #expect(preview.questions.filter { $0.kind == "archiveRoot" }.count == 1)

            request.answers = .init(answers: [
                .init(question: shared.id, sampleUID: scenario.uidA, workflowID: nil, skip: nil),
                .init(question: "sample:nothing-like-this", sampleUID: scenario.uidA, workflowID: nil, skip: nil),
            ])
            let answered = service.preview(request)
            #expect(!answered.questions.contains { $0.id == shared.id })
            #expect(answered.unusedAnswers == ["sample:nothing-like-this"])
            for measurement in answered.measurements where measurement.folder == "flat" {
                #expect(measurement.sample.match == "answered")
                #expect(measurement.sample.source == "answer")
                #expect(measurement.sample.sampleUID == scenario.uidA)
            }

            request.answers = .init(answers: [.init(question: shared.id, sampleUID: "no-such-sample", workflowID: nil, skip: nil)])
            let wrong = service.preview(request)
            #expect(wrong.questions.first { $0.id == shared.id }?.why.contains("does not fit") == true)

            request.answers = .init(answers: [.init(question: shared.id, sampleUID: nil, workflowID: nil, skip: true)])
            let skipped = service.preview(request)
            #expect(skipped.measurements.filter { $0.folder == "flat" }.allSatisfy { $0.status == "skipped" })
        }
    }

    @Test("same bytes are imported once; same name with other bytes is not a duplicate")
    func duplicatesAreJudgedByContent() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            defer { try? FileManager.default.removeItem(at: input) }
            try Self.write("same,1\n", "a/PN501_001_0deg_3w_FT_5K.csv", in: input)
            try Self.write("same,1\n", "b/PN501_001_0deg_3w_FT_5K.csv", in: input)
            try Self.write("other,2\n", "c/PN501_001_0deg_3w_FT_5K.csv", in: input)

            let preview = Self.makeService().preview(.init(inputRoot: input, libraryRoot: nil, archiveRoot: nil, answers: nil, rulesBook: "seeded"))

            #expect(preview.measurements.map(\.status).filter { $0 == "duplicateInBatch" }.count == 1)
            #expect(preview.measurements.first { $0.folder == "b" }?.status == "duplicateInBatch")
            #expect(preview.measurements.first { $0.folder == "c" }?.status != "duplicateInBatch")
        }
    }

    @Test("a skipped file does not make a later copy of the same bytes a duplicate")
    func skippedFileIsNotTheBatchCopy() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let scenario = try AssetTestSupport.makeScenario()
            defer { [input, scenario.root].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("same,1\n", "a/PN999_001_0deg_3w_FT_5K.csv", in: input)
            try Self.write("same,1\n", "b/PN501_001_0deg_3w_FT_5K.csv", in: input)
            let service = Self.makeService()
            var request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: scenario.root, archiveRoot: nil, answers: nil, rulesBook: "seeded")
            let first = service.preview(request)
            #expect(first.measurements.first { $0.folder == "b" }?.status == "duplicateInBatch")
            let question = try #require(first.questions.first { $0.kind == "sampleNotInLibrary" })

            request.answers = .init(answers: [.init(question: question.id, sampleUID: nil, workflowID: nil, skip: true)])
            let skipped = service.preview(request)
            #expect(skipped.measurements.first { $0.folder == "a" }?.status == "skipped")
            #expect(skipped.measurements.first { $0.folder == "a" }?.library.plan == "skipped")
            #expect(skipped.measurements.first { $0.folder == "b" }?.status != "duplicateInBatch")
            #expect(skipped.measurements.first { $0.folder == "b" }?.library.plan == "newSource")
        }
    }

    @Test("an input folder inside the archive is reused in place, and an archive inside the input is refused")
    func archiveContainment() throws {
        try withSeededRulesBook { _, _ in
            let archive = try Self.tempFolder("archive")
            defer { try? FileManager.default.removeItem(at: archive) }
            try Self.write("x,1\n", "2026/run/PN501_001_0deg_3w_FT_5K.csv", in: archive)
            let service = Self.makeService()

            let reuse = service.preview(.init(inputRoot: archive.appending(path: "2026"), libraryRoot: nil, archiveRoot: archive, answers: nil, rulesBook: "seeded"))
            #expect(reuse.archive.state == "inputIsArchive")
            #expect(reuse.measurements.first?.personalArchive.plan == "inputIsArchive")
            #expect(reuse.measurements.first?.personalArchive.destination == "2026/run")

            let inside = service.preview(.init(inputRoot: archive, libraryRoot: nil, archiveRoot: archive.appending(path: "2026"), answers: nil, rulesBook: "seeded"))
            #expect(inside.archive.state == "archiveInsideInput")
            #expect(inside.measurements.first?.personalArchive.plan == "blocked")
            #expect(inside.questions.contains { $0.kind == "archiveRoot" })
        }
    }

    @Test("the preview suggests what the Inbox page suggests for the same file")
    @MainActor
    func previewMatchesInboxPage() throws {
        try withSeededRulesBook { paths, _ in
            let input = try Self.tempFolder("input")
            defer { try? FileManager.default.removeItem(at: input) }
            try Self.writeBatch(in: input)
            let internalPaths = RuleLoader.currentInternalPaths
            let appState = SpinLabAppState(
                persistence: InboxAgentNoPersistence(),
                libraryArchiveScan: LibraryArchiveScanService(rootURL: try Self.tempFolder("scan"))
            )
            // The app state points the rules at the default Rules Book; put the seeded one back so the
            // page and the preview read the same rules.
            RuleLoader.configure(bookPaths: paths, internalPaths: internalPaths)
            _ = RuleLoader.shared.reloadCached()
            let service = InboxAgentPreviewService(importPipeline: appState.importPipeline, draftBuilder: appState.confirmationDraftBuilder)
            let preview = service.preview(.init(inputRoot: input, libraryRoot: nil, archiveRoot: nil, answers: nil, rulesBook: "seeded"))
            #expect(!preview.measurements.isEmpty)

            for measurement in preview.measurements {
                let url = input.appending(path: measurement.analysisInput)
                let pending = try #require(appState.importPipeline.importFiles([
                    ImportedMeasurementFile(fileName: url.lastPathComponent, sourceFileURL: url, originalFileURL: url),
                ]).first)
                let draft = appState.defaultConfirmationDraft(for: pending)
                let page = appState.pendingRoutePresentation(for: pending)
                #expect(measurement.sample.name == (draft.sampleName.isEmpty ? nil : draft.sampleName))
                #expect(measurement.workflow.value == (draft.workflowID.isEmpty ? nil : draft.workflowID))
                #expect(measurement.measurementName == draft.measurementName)
                #expect(measurement.conditions.compactMapValues(\.value) == draft.conditionValues.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty })
                #expect(measurement.routeStatus == page.verdict.rawValue)
                #expect(measurement.warnings.map(\.message) == page.warningItems.map(\.message))
            }
        }
    }

    @Test("the command line refuses to write its output into the folders it reads")
    func commandLineProtectsInputs() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let library = try Self.tempFolder("library")
            let out = try Self.tempFolder("out")
            defer { [input, library, out].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeBatch(in: input)
            var environment = InboxAgentCommandLine.Environment()
            environment.configureRules = { "seeded" }
            environment.isolation = nil
            environment.makeService = { Self.makeService() }
            let base = ["SpinLab", "--inbox-agent", "preview", "--input", input.path, "--library", library.path]

            #expect(throws: (any Error).self) {
                _ = try InboxAgentCommandLine.run(command: "preview", arguments: base + ["--out", input.appending(path: "plan.json").path], environment: environment).output
            }
            // Without --library the Library comes from the app's settings, and it is protected the same way.
            let settings = try Self.tempFolder("settings")
            defer { try? FileManager.default.removeItem(at: settings) }
            var withSettings = environment
            withSettings.settingsStore = LibrarySettingsStore(settingsURL: settings.appending(path: "library_settings.json"))
            var stored = withSettings.settingsStore.load()
            stored.rootPath = library.path
            try withSettings.settingsStore.save(stored)
            let fromSettings = ["SpinLab", "--inbox-agent", "preview", "--input", input.path]
            #expect(throws: (any Error).self) {
                _ = try InboxAgentCommandLine.run(command: "preview", arguments: fromSettings + ["--out", library.appending(path: "plan.json").path], environment: withSettings).output
            }
            #expect(!FileManager.default.fileExists(atPath: library.appending(path: "plan.json").path))

            let before = Self.treeState(input)
            let target = out.appending(path: "plan.json")
            #expect(try InboxAgentCommandLine.run(command: "preview", arguments: base + ["--out", target.path], environment: environment).output == nil)
            let written = try JSONDecoder.iso8601().decode(InboxAgentPreview.self, from: Data(contentsOf: target))
            #expect(written.schema == InboxAgentPreview.schemaName)
            #expect(Self.treeState(input) == before)

            let printed = try #require(try InboxAgentCommandLine.run(command: "samples", arguments: ["SpinLab", "--inbox-agent", "samples", "--library", library.path], environment: environment).output)
            #expect(printed.contains(InboxAgentSampleList.schemaName))
        }
    }
}

private extension JSONDecoder {
    static func iso8601() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private final class InboxAgentNoPersistence: SpinLabPersistence {
    func loadPendingImports() -> [SpinLabDomain.PendingImport] { [] }
    func savePendingImports(_ imports: [SpinLabDomain.PendingImport]) {}
    func loadArchivedRecords() -> [SpinLabDomain.ArchivedRecord] { [] }
    func saveArchivedRecords(_ records: [SpinLabDomain.ArchivedRecord]) {}
    func loadProjects() -> [SpinLabDomain.Project] { [] }
    func saveProjects(_ projects: [SpinLabDomain.Project]) {}
    func loadInteractionSnapshot() -> SpinLabInteractionSnapshot { SpinLabInteractionSnapshot() }
    func saveInteractionSnapshot(_ snapshot: SpinLabInteractionSnapshot) {}
}
