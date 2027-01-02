import Foundation
import Testing
@testable import SpinLabApp

@Suite("Growth projection (phase B)", .serialized)
struct GrowthProjectionTests {
    @Test("Projection carries English labels, units, per-sample layers, tail, fingerprint and published forms; V1 gets none")
    func projection() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Proj_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore()
        try store.initializeV2Library(at: root)
        let ids = (0..<3).map { _ in SampleIdentityRule.makeRandomUID() }
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let sro = [GrowthRawField("material", "SRO"), GrowthRawField("oxygenPressure", "100 mT"), GrowthRawField("growthPulseCount", "2000")]
        guard case .success = service.createSamplesWithFirstGrowth(
            drafts: ids.map { CreateNativeSampleDraft(batchId: "PN400", substrateDescription: "STO(001)", sampleUID: $0) },
            growth: FirstGrowthRequest(operationID: "op1", growthTypeID: "pld", fields: sro), rootURL: root, libraryStore: store, settings: .default) else { Issue.record("create"); return }
        let tail = try store.growth.loadGrowthRecord(batchID: "PN400", rootURL: root).growths[0].id
        _ = try store.growth.commitGrowthAppend(GrowthAppendSubmission(operationID: "op2", batchID: "PN400", growthTypeID: "sputtering",
            fields: [GrowthRawField("material", "Co"), GrowthRawField("filmThickness", "7")], sampleUIDs: [ids[0], ids[1]], origin: .interactive, orderCheck: .observedTail(tail)), rootURL: root)

        let url = try #require(try GrowthProjection.write(rootURL: root, store: store, rules: .builtin, labOptions: ["Lab A"], materialOptions: ["SRO"]))
        let projection = try JSONDecoder().decode(GrowthProjection.self, from: Data(contentsOf: url))
        #expect(projection.growths.count == 2 && projection.batches.first?.tailGrowthId == projection.growths[1].id)
        let first = projection.growths[0]
        #expect(first.parameters.first { $0.tag == "oxygenPressure" }?.display == "100 mTorr")
        #expect(first.parameters.first { $0.tag == "growthPulseCount" }?.label == "Growth Pulses")
        #expect(first.operationIds == ["op1"] && !first.fingerprint.isEmpty)
        #expect(projection.layers(forSampleUID: ids[0]).map(\.layer) == [1, 2] && projection.layers(forSampleUID: ids[2]).map(\.layer) == [1])
        // The whole Tag Dictionary is published, even for Tags no Sample has a value for (no laser energy here).
        #expect(projection.tags.count == GrowthTagDictionary.tags.count)
        #expect(projection.tags.first { $0.id == "frontEnergy" } == .init(id: "frontEnergy", label: "Front Energy", kind: "double", unit: "mJ"))
        #expect(projection.tags.first { $0.id == "laserOutputEnergy" }?.label == "Laser Output Energy")
        #expect(GrowthSearchFacts.tagIDs(forField: "能量") == ["frontEnergy"])
        let pld = try #require(projection.forms.first { $0.growthType == "pld" })
        #expect(pld.fields.first { $0.tag == "material" }?.options == ["SRO"] && pld.fields.first { $0.tag == "lab" }?.options == ["Lab A"])
    }

    @Test("A rejected root leaves its projection untouched and a supported root needs valid rules")
    func projectionRequiresSupportedRoot() throws {
        struct Broken: Error {}
        func broken() throws -> GrowthRules { throw Broken() }
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_ProjV1_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore()
        try FileManager.default.createDirectory(at: root.appending(path: "batches"), withIntermediateDirectories: true)
        let file = store.indexDirectoryURL(root).appending(path: GrowthProjection.fileName)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: file)
        #expect(throws: LibraryLayoutError.legacyLibrary) { try GrowthProjection.write(rootURL: root, store: store, rules: broken()) }
        #expect(try Data(contentsOf: file) == Data("keep".utf8))
        let v2 = root.appending(path: "v2", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: v2, withIntermediateDirectories: true)
        try store.initializeV2Library(at: v2)
        #expect(throws: Broken.self) { try GrowthProjection.write(rootURL: v2, store: store, rules: broken()) }
    }
}

private extension GrowthProjection {
    /// Growth rows that a Sample took part in, in real growth order, with that Sample's own layer number.
    func layers(forSampleUID uid: String) -> [(layer: Int, growth: Growth)] {
        growths.filter { $0.participants.contains { $0.uid == uid } }
            .sorted { ($0.batchId, $0.order) < ($1.batchId, $1.order) }
            .enumerated().map { ($0 + 1, $1) }
    }
}
