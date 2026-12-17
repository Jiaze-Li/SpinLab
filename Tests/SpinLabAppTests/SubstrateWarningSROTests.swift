import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #577: a measurement matched to a Library sample whose Registry row lists its substrate gets no false
/// "No substrate candidate" warning; a real mismatch still warns.
/// #590: `SRO001` / `SRO110` is never a sample key on any path, also when the Rules Book lists `SRO` as a batch prefix.
/// Synthetic folders, Registry snapshots and test Libraries only.
@Suite("Substrate warning for SRO face names and SRO never a sample key", .serialized, .rulesGlobalState, .isolatedWriteLease)
struct SubstrateWarningSROTests {
    private static let noCandidate = "No substrate candidate"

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

    /// A Registry holding one row per batch, its substrate cell written as in the real Registry (`STO 001, STO 110`).
    private static func registry(_ substrates: [String: String]) -> SnapshotSampleRegistryIndex {
        let entries = Dictionary(uniqueKeysWithValues: substrates.map { batch, substrate in
            (batch, SampleRegistrySnapshotEntry(sampleID: batch, prefix: "PN", sheetName: "PN", metadata: ["Substrate": substrate]))
        })
        return SnapshotSampleRegistryIndex(snapshot: SampleRegistrySnapshot(sourceFilePath: nil, prefixToSheet: ["PN": "PN"], entriesBySampleID: entries))
    }

    private static func makeService(registry: SnapshotSampleRegistryIndex) -> InboxAgentPreviewService {
        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        return InboxAgentPreviewService(
            importPipeline: pipeline,
            draftBuilder: InboxConfirmationDraftBuilder(
                metadataExtension: pipeline.metadataExtension,
                sampleRegistry: registry,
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

    @Test("PN999_SRO110 matched to PN999 - STO(110) with Registry 'STO 001, STO 110' gets no substrate warning; STO(001) neither")
    func matchedSampleWithRegistryFaceHasNoWarning() throws {
        try withSeededRulesBook { paths, _ in
            try Self.listSROAsBatchPrefix(in: paths)
            let input = try Self.tempFolder("input")
            let library = try Self.makeLibrary(["PN999 STO(110)", "PN999 STO(001)"])
            defer { [input, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", "PN999_SRO110_0deg_123w.csv", in: input)
            try Self.write("t,v\n1,3\n", "PN999_SRO001_0deg_123w.csv", in: input)

            let plan = Self.preview(Self.makeService(registry: Self.registry(["PN999": "STO 001, STO 110"])), input: input, library: library)
            let m110 = try #require(plan.measurements.first { $0.analysisInput == "PN999_SRO110_0deg_123w.csv" })
            let m001 = try #require(plan.measurements.first { $0.analysisInput == "PN999_SRO001_0deg_123w.csv" })
            #expect(m110.sample.match == "matched")
            #expect(m110.sample.libraryDisplayName == "PN999 - STO(110)")
            #expect(m001.sample.libraryDisplayName == "PN999 - STO(001)")
            #expect(!m110.warnings.contains { $0.message.contains(Self.noCandidate) }, "\(m110.warnings)")
            #expect(!m001.warnings.contains { $0.message.contains(Self.noCandidate) }, "\(m001.warnings)")
        }
    }

    @Test("a Registry row with no STO 110 still warns for a SRO110 file")
    func realMismatchStillWarns() throws {
        try withSeededRulesBook { paths, _ in
            try Self.listSROAsBatchPrefix(in: paths)
            let input = try Self.tempFolder("input")
            let library = try Self.makeLibrary(["PN999 STO(110)"])
            defer { [input, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            try Self.write("t,v\n1,2\n", "PN999_SRO110_0deg_123w.csv", in: input)

            let plan = Self.preview(Self.makeService(registry: Self.registry(["PN999": "STO 001"])), input: input, library: library)
            let m = try #require(plan.measurements.first)
            #expect(m.warnings.contains { $0.message.contains(Self.noCandidate) }, "\(m.warnings)")
        }
    }

    @Test("Registry cells are read as compound segments: spaced, bracketed and treated faces; no treatment ≡ origin")
    func registryCellsResolveLikeRegistrySync() throws {
        try withSeededRulesBook { _, provider in
            let book = RegistrySubstrateRuleBook(ruleProvider: provider)
            func resolve(_ cell: String, _ tags: [String], origin: Bool = false) -> RegistrySubstrateResolution {
                book.resolvedSubstrate(sampleID: "PN999", substrateValue: cell, substrateTags: tags, allowsOriginToken: origin)
            }
            #expect(resolve("STO 001, STO 110", ["STO", "110"]).resolvedSubstrate == "STO 110")
            #expect(resolve("STO(001), STO(110)", ["STO", "110"]).resolvedSubstrate == "STO(110)")
            #expect(resolve("STO 001, STO 110", ["STO", "001"]).resolvedSubstrate == "STO 001")
            // A file tagged with the origin treatment matches a cell with no treatment written (#575 rule).
            #expect(resolve("baked STO 110, STO 110", ["o", "STO", "110"], origin: true).resolvedSubstrate == "STO 110")
            #expect(resolve("o STO(110)", ["STO", "110"]).resolvedSubstrate == "o STO(110)")
            // Real differences still warn.
            #expect(resolve("STO 001", ["STO", "110"]).warning?.contains(Self.noCandidate) == true)
            #expect(resolve("baked STO 110", ["o", "STO", "110"], origin: true).warning?.contains(Self.noCandidate) == true)
            #expect(resolve("NGO 110", ["STO", "110"]).warning?.contains(Self.noCandidate) == true)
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
            #expect(RegistryLookupRuleBook().sampleIDCandidates(from: "SRO110_PN999") == ["PN999"])
        }
    }

    @Test("SRO110_… with no PN key proposes no SRO110 sample on the fallback path")
    func fallbackPathProposesNoSROSample() throws {
        try withSeededRulesBook { paths, _ in
            try Self.listSROAsBatchPrefix(in: paths)
            let fileName = "SRO110_0deg_123w.csv"
            #expect(SampleIDParser.extractSampleID(fromFilename: fileName) == nil)
            let registry = Self.registry(["SRO110": "STO 110"])
            #expect(registry.sampleID(from: fileName) == nil)
            #expect(registry.lookup(from: fileName) == nil)

            let input = try Self.tempFolder("fallback")
            defer { try? FileManager.default.removeItem(at: input) }
            try Self.write("t,v\n1,2\n", fileName, in: input)
            let service = Self.makeService(registry: registry)
            let pending = try #require(service.pendingImport(for: input.appending(path: fileName)))
            #expect(pending.parsedHints.sampleIDs.isEmpty)
            let draft = service.draftBuilder.draft(for: pending, suggestedProjectName: nil)
            #expect(!draft.batchName.uppercased().contains("SRO110"), "\(draft.batchName)")
            #expect(!draft.sampleName.uppercased().contains("SRO110"), "\(draft.sampleName)")
        }
    }
}
