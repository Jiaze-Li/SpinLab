import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #638: a measurement with no data and a log with no measurement are discarded (moved to the Trash by a confirmed run),
/// never archived or stored. Synthetic folders and a test Library only; the Trash is a test folder.
@Suite("InboxAgent discards empty measurements and stray logs", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct InboxAgentDiscardTests {
    private static func tempFolder(_ tag: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-agent-discard-\(tag)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private static func write(_ text: String, _ relative: String, in root: URL) throws {
        let url = root.appending(path: relative, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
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

    private static func makeLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Discard_\(UUID().uuidString)", directoryHint: .isDirectory)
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

    private final class TrashSeam: @unchecked Sendable {
        let folder: URL
        private(set) var trashed: [String] = []
        init(_ folder: URL) { self.folder = folder }
        func move(_ url: URL) throws {
            trashed.append(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: folder.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
        }
    }

    private struct Scenario {
        let input: URL, archive: URL, library: URL, trash: URL
        func remove() { [input, archive, library, trash].forEach { try? FileManager.default.removeItem(at: $0) } }
        var request: InboxAgentPreviewService.Request {
            .init(inputRoot: input, libraryRoot: library, archiveRoot: archive, answers: nil, rulesBook: "seeded")
        }
    }

    private static let ts = "PPMS_20260102_0304"
    private static let empty = "BATCH/PN999_run/\(ts)"

    /// (a) empty PPMS run with log, details and snapshot, holding (c) a valid measurement below it; (b) an empty flat csv
    /// with a log; (d) a stray log in a folder with no measurement; (e) a valid measurement with its own log; a batch-level log
    /// above (c) keeps its placement with it.
    private static func scenario() throws -> Scenario {
        let s = Scenario(input: try tempFolder("input"), archive: try tempFolder("archive"), library: try makeLibrary(), trash: try tempFolder("trash"))
        try write("x", "3w/readme.txt", in: s.archive)
        let csv = "PN999_SRO110_0deg_123w.csv"
        try write("", "\(empty)/\(csv)", in: s.input)
        try write("", "\(empty)/details/PN999_SRO110_0deg_123w_full.csv", in: s.input)
        try write("run log", "\(empty)/run.log", in: s.input)
        try write("details log", "\(empty)/details/run.log", in: s.input)
        try write("png", "\(empty)/run_plots_snapshot.png", in: s.input)
        try write("t,v\n1,2\n", "\(empty)/nested/PN999_SRO110_90deg_123w.csv", in: s.input)
        try write("", "flat/PN999_SRO110_30deg_123w.csv", in: s.input)
        try write("flat log", "flat/flat.log", in: s.input)
        try write("stray", "lonely/stray.log", in: s.input)
        try write("batch log", "BATCH/batch.log", in: s.input)
        try write("t,v\n3,4\n", "good/PN999_SRO110_60deg_123w.csv", in: s.input)
        try write("good log", "good/good.log", in: s.input)
        return s
    }

    private static let discardedPaths: Set<String> = [
        "\(empty)/PN999_SRO110_0deg_123w.csv", "\(empty)/details/PN999_SRO110_0deg_123w_full.csv", "\(empty)/run.log",
        "\(empty)/details/run.log", "\(empty)/run_plots_snapshot.png", "flat/PN999_SRO110_30deg_123w.csv", "flat/flat.log", "lonely/stray.log",
    ]

    @Test("the preview discards the empty measurements and the stray log file by file, and plans nothing else for them")
    func previewDiscards() throws {
        try withSeededRulesBook { _, _ in
            let s = try Self.scenario()
            defer { s.remove() }
            let plan = Self.makeService().preview(s.request)

            #expect(Set(plan.discarded.map(\.path)) == Self.discardedPaths)
            let reasons = Dictionary(uniqueKeysWithValues: plan.discarded.map { ($0.path, $0.reason) })
            #expect(reasons["lonely/stray.log"] == "strayLog")
            #expect(reasons["flat/flat.log"] == "emptyMeasurement" && reasons["\(Self.empty)/run_plots_snapshot.png"] == "emptyMeasurement")
            #expect(plan.discarded.allSatisfy { $0.sha256 != nil && $0.bytes != nil && $0.state == "local" })
            #expect(plan.counts.discarded == 8 && plan.counts.emptyMeasurements == 2)
            // (c) and (e) are measurements as before, (e)'s log is its companion.
            #expect(Set(plan.measurements.map(\.analysisInput)) == ["\(Self.empty)/nested/PN999_SRO110_90deg_123w.csv", "good/PN999_SRO110_60deg_123w.csv"])
            #expect(plan.measurements.first { $0.folder == "good" }?.files.map(\.path).contains("good/good.log") == true)
            #expect(plan.otherFiles.contains { $0.path == "BATCH/batch.log" })
            // Nothing discarded is planned for the archive or the cleaning.
            let planned = Set(plan.measurements.flatMap(\.files).map(\.path) + plan.otherFiles.map(\.path) + plan.inputCleanup.map(\.path))
            #expect(planned.isDisjoint(with: Self.discardedPaths))
            #expect(plan.measurements.allSatisfy { $0.status != "emptyFile" })
        }
    }

    @Test("a confirmed run trashes the discarded files only; (c) and (e) are archived and stored; none of the discarded reaches archive or Library")
    func applyTrashesDiscarded() throws {
        try withSeededRulesBook { _, _ in
            let s = try Self.scenario()
            defer { s.remove() }
            let service = Self.makeService()
            let plan = service.preview(s.request)
            let seam = TrashSeam(s.trash)
            var applier = InboxAgentApplyService(previewService: service, workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions)
            applier.trashInputFile = seam.move
            // No --clean-input: discarding does not depend on it.
            let result = applier.apply(.init(preview: s.request, confirmedPlan: plan))

            #expect(result.state == "done")
            let discard = try #require(result.discard)
            #expect(discard.movedToTrash == 8 && discard.kept == 0 && discard.failed == 0)
            #expect(Set(discard.files.map(\.path)) == Self.discardedPaths)
            for path in Self.discardedPaths { #expect(!Self.exists(path, in: s.input)) }
            #expect(Self.exists("\(Self.empty)/nested/PN999_SRO110_90deg_123w.csv", in: s.input))
            #expect(Self.exists("good/good.log", in: s.input))
            #expect(result.cleanup?.requested == false)

            // The archive holds the two valid measurements and the seed file, and nothing of the discarded.
            let archived = (FileManager.default.enumerator(atPath: s.archive.path)?.allObjects as? [String]) ?? []
            #expect(archived.contains { $0.hasSuffix("PN999_SRO110_90deg_123w.csv") } && archived.contains { $0.hasSuffix("good.log") })
            for name in ["run.log", "flat.log", "stray.log", "run_plots_snapshot.png", "PN999_SRO110_30deg_123w.csv", "PN999_SRO110_0deg_123w_full.csv"] {
                #expect(!archived.contains { $0.hasSuffix(name) })
            }
            #expect(result.measurements.count == 2 && result.library.stored == 2)
            // The trash seam holds the moved files; the planned bytes are the ones trashed.
            #expect(seam.trashed.count == 8)
        }
    }

    @Test("a file whose bytes changed after the plan is kept and reported by the discard step")
    func changedFileIsKept() throws {
        let input = try Self.tempFolder("input")
        let trash = try Self.tempFolder("trash")
        defer { [input, trash].forEach { try? FileManager.default.removeItem(at: $0) } }
        try Self.write("one", "a/x.log", in: input)
        try Self.write("two", "a/y.log", in: input)
        func entry(_ path: String, _ text: String) -> InboxAgentPreview.DiscardedFile {
            .init(path: path, role: "other", reason: "strayLog", measurement: nil, bytes: Int64(text.utf8.count), state: "local",
                  sha256: AssetHashing.sha256Hex(Data(text.utf8)))
        }
        try Self.write("changed after the plan", "a/x.log", in: input)
        let seam = TrashSeam(trash)
        let result = InboxAgentDiscardRunner(inputRoot: input, trash: seam.move).run([entry("a/x.log", "one"), entry("a/y.log", "two")])
        #expect(result.movedToTrash == 1 && result.kept == 1 && result.failed == 0)
        #expect(Self.exists("a/x.log", in: input) && !Self.exists("a/y.log", in: input))
        #expect(result.files.first { $0.path == "a/x.log" }?.outcome == "kept")
    }

    @Test("a discarded file that changes after the confirmation makes the plan stale and nothing is trashed")
    func changedAfterConfirmationIsStale() throws {
        try withSeededRulesBook { _, _ in
            let s = try Self.scenario()
            defer { s.remove() }
            let service = Self.makeService()
            let plan = service.preview(s.request)
            try Self.write("edited", "lonely/stray.log", in: s.input)
            let seam = TrashSeam(s.trash)
            var applier = InboxAgentApplyService(previewService: service, workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions)
            applier.trashInputFile = seam.move
            let result = applier.apply(.init(preview: s.request, confirmedPlan: plan))
            #expect(result.state == "stale" && seam.trashed.isEmpty)
            #expect(Self.exists("lonely/stray.log", in: s.input))
        }
    }

    @Test("the one-step run is not stopped by discarded files")
    func runGateIgnoresDiscarded() throws {
        try withSeededRulesBook { _, _ in
            let s = try Self.scenario()
            defer { s.remove() }
            let preview = Self.makeService().preview(s.request)
            #expect(!preview.discarded.isEmpty)
            let judgment = InboxAgentAutoGate.judge(preview)
            #expect(!judgment.problems.contains { Self.discardedPaths.contains($0.subject) })
        }
    }

    @Test("an input folder inside the personal archive discards nothing")
    func inputInsideArchiveKeepsFiles() throws {
        try withSeededRulesBook { _, _ in
            let s = try Self.scenario()
            defer { s.remove() }
            try Self.write("t", "3w/PN999 110/0deg/in/stay.log", in: s.archive)
            try Self.write("", "3w/PN999 110/0deg/in/PN999_SRO110_0deg_123w.csv", in: s.archive)
            var request = s.request
            request.inputRoot = s.archive.appending(path: "3w/PN999 110/0deg/in")
            let plan = Self.makeService().preview(request)
            #expect(plan.discarded.isEmpty)
        }
    }

    @Test("a PPMS run is empty only when its full and slim CSV are both empty; the page and the preview agree")
    func slimCopyDecidesAndPageAgrees() throws {
        try withSeededRulesBook { _, _ in
        let input = try Self.tempFolder("input")
        defer { try? FileManager.default.removeItem(at: input) }
        let name = "PN999_SRO110_0deg_123w"
        try Self.write("", "A/\(name).csv", in: input)
        try Self.write("", "A/details/\(name)_full.csv", in: input)
        try Self.write("t,v\n1,2\n", "B/\(name).csv", in: input)
        try Self.write("", "B/details/\(name)_full.csv", in: input)
        try Self.write("", "C/PN999_SRO110_30deg_123w.csv", in: input)
        try Self.write("t,v\n5,6\n", "D/PN999_SRO110_60deg_123w.csv", in: input)

        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        let page = InboxImportFilterService().scanMeasurementSources(
            from: [input], allowedFileExtensions: pipeline.supportedFileExtensions, ignoredFileExtensions: pipeline.ignoredFileExtensions
        )
        let skipped = Set(page.skippedEmpty.map { InboxAgentMeasurementScanner.relativePath(of: $0, root: input) })
        #expect(skipped == ["A/details/\(name)_full.csv", "C/PN999_SRO110_30deg_123w.csv"])
        #expect(page.files.count == 2)

        let scan = InboxAgentMeasurementScanner().scan(
            inputRoot: input, supportedExtensions: pipeline.supportedFileExtensions, ignoredExtensions: pipeline.ignoredFileExtensions
        )
        let agentEmptyInputs = Set(scan.discarded.filter { $0.reason == "emptyMeasurement" && $0.file.role == "analysisInput" }.map(\.file.relativePath))
        #expect(agentEmptyInputs == skipped)
        #expect(scan.discarded.contains { $0.file.relativePath == "A/\(name).csv" })
        let notice = try #require(InboxFeatureStore.skippedEmptyNotice(for: page.skippedEmpty))
        #expect(notice.contains("2 empty file(s)") && notice.contains("not deleted"))
        }
    }
}
