import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #577: a measurement matched to a Library sample gets no false substrate warning; a file whose substrate no
/// Library sample of its batch has still warns.
/// #590: `SRO001` / `SRO110` is never a sample key on any path, also when the Rules Book lists `SRO` as a batch prefix.
/// Synthetic folders and test Libraries only.
@Suite("Substrate warning for SRO face names and SRO never a sample key", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct SubstrateWarningSROTests {
    private static let noCandidate = "No Library sample of PN999"

    private static func tempFolder(_ tag: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-577-\(tag)-\(UUID().uuidString)", directoryHint: .isDirectory)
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
                workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions
            )
        )
    }

    /// A test Library; each entry is "<batch> <substrate>".
    private static func makeLibrary(_ entries: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_577_\(UUID().uuidString)", directoryHint: .isDirectory)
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

    /// The researcher's Rules Book lists `SRO` as a batch prefix next to `PN` (#572); the bundled book does not.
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

    private static func preview(_ service: InboxAgentPreviewService, input: URL, library: URL) -> InboxAgentPreview {
        service.preview(.init(inputRoot: input, libraryRoot: library, archiveRoot: nil, answers: nil, rulesBook: "seeded"))
    }

    // MARK: - #577 no false substrate warning

    @Test("PN999_SRO110 matched to PN999 - STO(110) gets no substrate warning; STO(001) neither")
    func matchedSampleHasNoWarning() throws {
        try withSeededRulesBook { paths, _ in
            try Self.listSROAsBatchPrefix(in: paths)
            let input = try Self.tempFolder("input")
            let library = try Self.makeLibrary(["PN999 STO(110)", "PN999 STO(001)"])
            defer { [input, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", "PN999_SRO110_0deg_123w.csv", in: input)
            try Self.write("t,v\n1,3\n", "PN999_SRO001_0deg_123w.csv", in: input)

            let plan = Self.preview(Self.makeService(), input: input, library: library)
            let m110 = try #require(plan.measurements.first { $0.analysisInput == "PN999_SRO110_0deg_123w.csv" })
            let m001 = try #require(plan.measurements.first { $0.analysisInput == "PN999_SRO001_0deg_123w.csv" })
            #expect(m110.sample.match == "matched")
            #expect(m110.sample.libraryDisplayName == "PN999 - STO(110)")
            #expect(m001.sample.libraryDisplayName == "PN999 - STO(001)")
            #expect(!m110.warnings.contains { $0.message.contains(Self.noCandidate) }, "\(m110.warnings)")
            #expect(!m001.warnings.contains { $0.message.contains(Self.noCandidate) }, "\(m001.warnings)")
        }
    }

    @Test("a batch with no STO(110) sample in the Library warns for a SRO110 file; a batch the Library lacks does not")
    func realMismatchStillWarns() throws {
        try withSeededRulesBook { paths, _ in
            try Self.listSROAsBatchPrefix(in: paths)
            let input = try Self.tempFolder("input")
            let library = try Self.makeLibrary(["PN999 STO(001)"])
            defer { [input, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", "PN999_SRO110_0deg_123w.csv", in: input)
            try Self.write("t,v\n1,3\n", "PN998_SRO110_0deg_123w.csv", in: input)

            let plan = Self.preview(Self.makeService(), input: input, library: library)
            let known = try #require(plan.measurements.first { $0.analysisInput.hasPrefix("PN999") })
            let unknown = try #require(plan.measurements.first { $0.analysisInput.hasPrefix("PN998") })
            #expect(known.warnings.contains { $0.source == "librarySubstrate" && $0.message.contains(Self.noCandidate) }, "\(known.warnings)")
            #expect(unknown.sample.match == "notInLibrary")
            #expect(!unknown.warnings.contains { $0.source == "librarySubstrate" }, "\(unknown.warnings)")
        }
    }

    @Test("a batch ID with two names is found by either name")
    func batchWithTwoNamesIsFoundByEither() throws {
        try withSeededRulesBook { _, _ in
            let routing = InboxRoutingState(routingCapabilities: .live, ruleRuntime: DefaultRuleRuntimeCapability())
            let sample = LibrarySample(
                id: "PN999/SRO3|STO|001", displayName: "PN999/SRO3 - STO(001)", batchId: "PN999/SRO3",
                substrateRaw: "STO 001, STO 110", substrateDisplay: "STO(001)", substrateTokens: ["STO", "001"], substrateTags: ["STO", "001"],
                metadata: [:], numericTags: [:], numericDisplay: [:], updatedAt: .now
            )
            routing.rebuildDrawerMatchCandidates(from: [sample])
            func warning(_ id: String, _ tags: [String]) -> String? {
                routing.pendingRoutingSnapshot(for: SpinLabDomain.PendingImport(
                    fileName: "\(id)_x.csv", sourceFilePath: "/nonexistent/\(id)_x.csv",
                    parsedHints: SpinLabDomain.ParsedFilenameHints(sampleIDs: [id], substrateTags: tags)
                )).substrateWarning
            }
            #expect(warning("PN999", ["STO", "110"]) != nil)
            #expect(warning("sro3", ["STO", "110"]) != nil)
            #expect(warning("PN999", ["STO", "001"]) == nil)
            #expect(warning("PN99", ["STO", "110"]) == nil, "another batch")
            routing.clearDrawerMatchCandidates()
            #expect(warning("PN999", ["STO", "110"]) == nil)
        }
    }

    @Test("Library substrates are read as compound segments: spaced, bracketed and treated faces; no treatment ≡ origin")
    func librarySubstratesResolveLikeSampleCreation() throws {
        try withSeededRulesBook { _, provider in
            let book = SubstrateMatchRuleBook(ruleProvider: provider)
            func warning(_ library: [String], _ tags: [String], origin: Bool = false) -> String? {
                book.warning(batchName: "PN999", librarySubstrates: library, fileSubstrateTags: tags, allowsOriginToken: origin)
            }
            #expect(warning(["STO 001", "STO 110"], ["STO", "110"]) == nil)
            #expect(warning(["STO(001)", "STO(110)"], ["STO", "110"]) == nil)
            // A file tagged with the origin treatment matches a sample with no treatment written (#575 rule).
            #expect(warning(["baked STO 110", "STO 110"], ["o", "STO", "110"], origin: true) == nil)
            #expect(warning(["o STO(110)"], ["STO", "110"]) == nil)
            // Real differences still warn.
            #expect(warning(["STO 001"], ["STO", "110"])?.contains(Self.noCandidate) == true)
            #expect(warning(["baked STO 110"], ["o", "STO", "110"], origin: true)?.contains(Self.noCandidate) == true)
            #expect(warning(["NGO 110"], ["STO", "110"])?.contains(Self.noCandidate) == true)
        }
    }

    // MARK: - #580 nothing is filled in from outside the file name

    @Test("temperature and device stay empty when the file name does not state them")
    func unstatedConditionsStayEmpty() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.tempFolder("blank")
            defer { try? FileManager.default.removeItem(at: input) }
            try Self.write("t,v\n1,2\n", "PN999_123w.csv", in: input)
            let plan = Self.makeService().preview(.init(inputRoot: input, libraryRoot: nil, archiveRoot: nil, answers: nil, rulesBook: "seeded"))
            let m = try #require(plan.measurements.first)
            #expect(m.conditions[ConditionFieldCatalog.temperatureID] == nil)
            #expect(m.conditions[ConditionFieldCatalog.deviceID] == nil)
            #expect(m.conditions.values.allSatisfy { $0.source == "rule" }, "\(m.conditions)")
        }
    }

    // MARK: - #590 SRO face names never a sample key

    @Test("the shared sample-key reader drops SRO001/SRO110, keeps SRO1 and PN keys, and its sources stay aligned")
    func sharedReaderDropsSROFaces() throws {
        try withSeededRulesBook { paths, _ in
            try Self.listSROAsBatchPrefix(in: paths)
            let ruleSet = RuleLoader.shared.reloadCached().ruleSet
            let tokens = ["SRO110", "SRO001", "sro110", "SRO1", "PN999"]
            #expect(ruleSet.sampleIDs(from: tokens) == ["SRO1", "PN999"])
            #expect(ruleSet.sampleIDsWithSources(from: tokens).map(\.value) == ruleSet.sampleIDs(from: tokens))
        }
    }

    @Test("SRO110_… with no PN key proposes no SRO110 sample on the fallback path")
    func fallbackPathProposesNoSROSample() throws {
        try withSeededRulesBook { paths, _ in
            try Self.listSROAsBatchPrefix(in: paths)
            let fileName = "SRO110_0deg_123w.csv"
            #expect(SampleIDParser.extractSampleID(fromFilename: fileName) == nil)

            let input = try Self.tempFolder("fallback")
            defer { try? FileManager.default.removeItem(at: input) }
            try Self.write("t,v\n1,2\n", fileName, in: input)
            let service = Self.makeService()
            let pending = try #require(service.pendingImport(for: input.appending(path: fileName)))
            #expect(pending.parsedHints.sampleIDs.isEmpty)
            let draft = service.draftBuilder.draft(for: pending, suggestedProjectName: nil)
            #expect(!draft.batchName.uppercased().contains("SRO110"), "\(draft.batchName)")
            #expect(!draft.sampleName.uppercased().contains("SRO110"), "\(draft.sampleName)")
        }
    }
}
