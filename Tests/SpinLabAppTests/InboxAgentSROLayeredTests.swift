import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #567: SRO001/SRO110 in a file name are the STO substrate, and layered input is archived by the same rule as flat input.
/// Synthetic folders and test Libraries only.
@Suite("InboxAgent SRO substrate and layered archive", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct InboxAgentSROLayeredTests {
    private static func tempFolder(_ tag: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-agent-sro-\(tag)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private static func write(_ text: String, _ relative: String, in root: URL) throws {
        let url = root.appending(path: relative, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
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

    /// A test Library; each entry is "<batch> <substrate>".
    private static func makeLibrary(_ entries: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_SRO_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = LibraryStore()
        try store.initializeV2Library(at: root)
        for entry in entries {
            let batch = String(entry.prefix(5)), substrate = String(entry.dropFirst(6))
            let outcome = NativeSampleCreationService().createSample(
                draft: CreateNativeSampleDraft(batchId: batch, substrateDescription: substrate, sampleUID: SampleIdentityRule.makeRandomUID()),
                rootURL: root, libraryStore: store, settings: .default
            )
            guard case .success = outcome else { throw AppError.state("sample creation failed: \(outcome)") }
        }
        return root
    }

    private static func makeApplier(_ service: InboxAgentPreviewService) -> InboxAgentApplyService {
        InboxAgentApplyService(previewService: service, workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions)
    }

    private static func exists(_ relative: String, in root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appending(path: relative).path)
    }

    private static func preview(
        _ service: InboxAgentPreviewService, input: URL, library: URL, archive: URL? = nil
    ) -> InboxAgentPreview {
        service.preview(.init(inputRoot: input, libraryRoot: library, archiveRoot: archive, answers: nil, rulesBook: "seeded"))
    }

    // MARK: - SRO001 / SRO110 are the STO substrate

    @Test("SRO110 and SRO001 in a file name read as STO(110) and STO(001) and pick the matching Library sample")
    func sroIsStoSubstrate() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let library = try Self.makeLibrary(["PN999 STO(110)", "PN999 STO(001)", "PN998 STO(001)"])
            defer { [input, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", "PN999_SRO110_0deg_123w.csv", in: input)
            try Self.write("t,v\n1,3\n", "PN999_SRO001_0deg_123w.csv", in: input)
            try Self.write("t,v\n1,4\n", "PN998_SRO001_0deg_123w.csv", in: input)
            // A face the Library does not have for this batch is a question, not a guess.
            try Self.write("t,v\n1,5\n", "PN998_SRO110_0deg_123w.csv", in: input)

            let plan = Self.preview(Self.makeService(), input: input, library: library)
            func sample(_ name: String) throws -> InboxAgentPreview.SampleTarget { try #require(plan.measurements.first { $0.analysisInput == name }).sample }
            #expect(try sample("PN999_SRO110_0deg_123w.csv").libraryDisplayName == "PN999 - STO(110)")
            #expect(try sample("PN999_SRO001_0deg_123w.csv").libraryDisplayName == "PN999 - STO(001)")
            #expect(try sample("PN998_SRO001_0deg_123w.csv").libraryDisplayName == "PN998 - STO(001)")
            #expect(try sample("PN999_SRO110_0deg_123w.csv").match == "matched")
            #expect(try sample("PN998_SRO110_0deg_123w.csv").match == "notInLibrary")
            #expect(plan.questions.filter { $0.kind == "sampleNotInLibrary" }.count == 1)
            #expect(!plan.questions.contains { $0.kind == "sampleSeveralInLibrary" })
        }
    }

    /// The Rules Book a researcher has lists `SRO` as a batch prefix next to `PN`, so `SRO110` also reads as a
    /// sample key unless the parser sets it aside (#572). The bundled book does not list it, so add it here.
    private static func listSROAsBatchPrefix(in paths: RulesConfigPaths) throws {
        let url = paths.configDirectoryURL.appending(path: "sample_identification.json")
        var root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var sampleId = try #require(root["sampleId"] as? [String: Any])
        var matches = try #require(sampleId["matches"] as? [[String: Any]])
        matches.append(["type": "starts-with", "value": "SRO"])
        sampleId["matches"] = matches
        root["sampleId"] = sampleId
        try JSONSerialization.data(withJSONObject: root).write(to: url)
        _ = RuleLoader.shared.reloadCached()
    }

    @Test("a batch folder PN999_SRO110_0deg_123w holding PPMS_<time>/PPMS_<time>.csv matches the STO(110) sample when the Rules Book lists SRO as a prefix (#572)")
    func sroInFolderNameWithSROPrefixRule() throws {
        try withSeededRulesBook { paths, _ in
            try Self.listSROAsBatchPrefix(in: paths)
            let input = try Self.tempFolder("input")
            let library = try Self.makeLibrary(["PN999 STO(110)", "PN999 STO(001)"])
            defer { [input, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", "20261212_SRO110/PN999_SRO110_0deg_123w/PPMS_20261212_130547/PPMS_20261212_130547.csv", in: input)
            try Self.write("t,v\n1,3\n", "20261126_SRO001/PN999_SRO001_0deg_123w/PPMS_20261126_100000/PPMS_20261126_100000.csv", in: input)
            let plan = Self.preview(Self.makeService(), input: input, library: library)
            func sample(_ part: String) throws -> InboxAgentPreview.SampleTarget { try #require(plan.measurements.first { $0.analysisInput.contains(part) }).sample }
            #expect(try sample("SRO110").libraryDisplayName == "PN999 - STO(110)")
            #expect(try sample("SRO001").libraryDisplayName == "PN999 - STO(001)")
            #expect(try sample("SRO110").match == "matched")
            #expect(!plan.questions.contains { $0.kind == "sampleNotInLibrary" || $0.kind == "sampleSeveralInLibrary" })
        }
    }

    @Test("without a substrate written in the name, several samples of a batch are still asked")
    func severalCandidatesStillAsked() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let library = try Self.makeLibrary(["PN999 STO(110)", "PN999 STO(001)"])
            defer { [input, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", "PN999_0deg_123w.csv", in: input)
            let plan = Self.preview(Self.makeService(), input: input, library: library)
            #expect(plan.questions.contains { $0.kind == "sampleSeveralInLibrary" })
        }
    }

    // MARK: - Layered input goes by the archive convention

    private static let ts = "PPMS_20260102_0304"
    private static let csv = "PN999_SRO110_0deg_123w.csv"

    private static func writeLayered(in input: URL, folder: String = "PN999_run") throws {
        try write("t,v\n1,2\n", "\(folder)/\(ts)/\(csv)", in: input)
        try write("full\n", "\(folder)/\(ts)/details/\(csv.replacingOccurrences(of: ".csv", with: "_full.csv"))", in: input)
        try write("log", "\(folder)/\(ts)/details/run.log", in: input)
        try write("png", "\(folder)/\(ts)/run_plots_snapshot.png", in: input)
    }

    @Test("a layered instrument folder goes under type/batch face/device with its own layout kept")
    func layeredInputIsPlacedByRule() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let library = try Self.makeLibrary(["PN999 STO(110)"])
            defer { [input, archive, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeLayered(in: input)
            try Self.write("x", "3w/readme.txt", in: archive)

            let plan = Self.preview(Self.makeService(), input: input, library: library, archive: archive)
            let m = try #require(plan.measurements.first)
            #expect(m.status == "ready")
            #expect(m.personalArchive.destination == "3w/PN999 110/0deg")
            #expect(m.personalArchive.plan == "copy")
            let placed = Set(m.files.map(\.archivedAs))
            #expect(placed.contains("3w/PN999 110/0deg/\(Self.ts)/\(Self.csv)"))
            #expect(placed.contains("3w/PN999 110/0deg/\(Self.ts)/details/run.log"))
            #expect(placed.contains("3w/PN999 110/0deg/\(Self.ts)/run_plots_snapshot.png"))
            #expect(placed.count == m.files.count && m.files.count == 4)
            #expect(plan.inputCleanup.allSatisfy { $0.action == "clean" })
        }
    }

    @Test("a confirmed run archives the layered folder by rule, then deletes the verified input")
    func layeredInputIsArchivedAndCleaned() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let library = try Self.makeLibrary(["PN999 STO(110)"])
            defer { [input, archive, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeLayered(in: input)
            try Self.write("x", "3w/readme.txt", in: archive)
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: library, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            let plan = service.preview(request)

            let result = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan, cleanInput: true))
            #expect(Self.exists("3w/PN999 110/0deg/\(Self.ts)/\(Self.csv)", in: archive))
            #expect(Self.exists("3w/PN999 110/0deg/\(Self.ts)/details/run.log", in: archive))
            #expect(!Self.exists("PN999_run", in: archive) && !Self.exists(Self.ts, in: archive))
            #expect(result.cleanup?.deleted == 4)
            #expect(!Self.exists("PN999_run/\(Self.ts)/\(Self.csv)", in: input))
        }
    }

    @Test("an incomplete destination is asked, nothing is copied and the input is kept")
    func incompleteDestinationKeepsInput() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let library = try Self.makeLibrary(["PN998 STO(001)"])
            defer { [input, archive, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeLayered(in: input)
            try Self.write("x", "3w/readme.txt", in: archive)
            let service = Self.makeService()
            let request = InboxAgentPreviewService.Request(inputRoot: input, libraryRoot: library, archiveRoot: archive, answers: nil, rulesBook: "seeded")
            let plan = service.preview(request)
            let m = try #require(plan.measurements.first)
            #expect(m.personalArchive.plan == "pending" && m.personalArchive.destination == nil)
            #expect(plan.inputCleanup.allSatisfy { $0.action == "keep" })

            let result = Self.makeApplier(service).apply(.init(preview: request, confirmedPlan: plan, cleanInput: true))
            #expect(result.cleanup?.deleted == 0)
            #expect(Self.exists("PN999_run/\(Self.ts)/\(Self.csv)", in: input))
            #expect(!Self.exists("PN999 110", in: archive))
        }
    }

    @Test("a folder name that disagrees with the file name loses: the file name decides, with a warning")
    func folderNameDisagreesWithFileName() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let library = try Self.makeLibrary(["PN999 STO(110)", "PN998 STO(110)"])
            defer { [input, archive, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.writeLayered(in: input, folder: "PN998_run")
            try Self.write("x", "3w/readme.txt", in: archive)
            let plan = Self.preview(Self.makeService(), input: input, library: library, archive: archive)
            let m = try #require(plan.measurements.first)
            #expect(m.sample.libraryDisplayName == "PN999 - STO(110)")
            #expect(m.personalArchive.destination == "3w/PN999 110/0deg")
            #expect(!m.warnings.isEmpty)
        }
    }

    @Test("input already laid out as type/batch face/device keeps its result")
    func organizedInputIsUnchanged() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("input")
            let archive = try Self.tempFolder("archive")
            let library = try Self.makeLibrary(["PN999 STO(110)"])
            defer { [input, archive, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", "3w/PN999 110/0deg/\(Self.csv)", in: input)
            try Self.write("x", "3w/readme.txt", in: archive)
            let plan = Self.preview(Self.makeService(), input: input, library: library, archive: archive)
            let m = try #require(plan.measurements.first)
            #expect(m.personalArchive.destination == "3w/PN999 110/0deg")
            #expect(m.files.map(\.archivedAs) == ["3w/PN999 110/0deg/\(Self.csv)"])
        }
    }

    // MARK: - placedPath never repeats a segment or leaves the destination (F-04ce5eb4, F-de836e21)

    @Test("placedPath: a loosely spelled or partial destination prefix is not repeated")
    func placedPathNeverRepeatsOrEscapes() {
        let dest = "3w/PN999 110/0deg"
        func placed(_ path: String, _ folder: String) -> String {
            InboxAgentPreviewService.placedPath(of: path, folder: folder, destination: dest)
        }
        // Same folders, different spelling of the type and batch folders.
        #expect(placed("3W/PN999_110/0deg/\(Self.ts)/a.csv", "3W/PN999_110/0deg/\(Self.ts)") == "\(dest)/\(Self.ts)/a.csv")
        #expect(placed("3w /pn999-110/0deg/a.csv", "3w /pn999-110/0deg") == "\(dest)/a.csv")
        // Input folder is only the start of the destination.
        #expect(placed("3w/PN999_110/a.csv", "3w/PN999_110") == "\(dest)/a.csv")
        #expect(placed("3W/a.csv", "3W") == "\(dest)/a.csv")
        // Partly matching prefix: no segment is taken as the destination's own.
        #expect(placed("3w/PN998 110/\(Self.ts)/a.csv", "3w/PN998 110/\(Self.ts)") == "\(dest)/\(Self.ts)/a.csv")
        // Flat, and a generic instrument folder, stay as they are.
        #expect(placed("a.csv", ".") == "\(dest)/a.csv")
        #expect(placed("run/flat/a.csv", "run/flat") == "\(dest)/flat/a.csv")
        for path in ["3W/PN999_110/0deg/x/a.csv", "3w/PN999_110/a.csv", "q/3w/PN999 110/0deg/a.csv", "3w/PN998 110/a.csv"] {
            let folder = path.split(separator: "/").dropLast().joined(separator: "/")
            let result = placed(path, folder)
            #expect(result.hasPrefix(dest + "/") && !result.contains(".."))
            #expect(!result.dropFirst(dest.count + 1).lowercased().hasPrefix("3w/"))
        }
    }
}
