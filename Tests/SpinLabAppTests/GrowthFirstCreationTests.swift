import Foundation
import Testing
@testable import SpinLabApp

/// Phase B step 1: New Sample + first Growth as one atomic, recoverable unit (AC1/AC4/AC5/AC10).
@Suite("Growth first creation (phase B)", .serialized)
struct GrowthFirstCreationTests {
    private func makeRoot() throws -> (URL, LibraryStore) {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_FirstGrowth_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = LibraryStore()
        try store.initializeV2Library(at: root)
        return (root, store)
    }

    private let sro: [GrowthRawField] = [
        GrowthRawField("material", "SRO"), GrowthRawField("growthTemperature", "700"), GrowthRawField("oxygenPressure", "100 mT"),
        GrowthRawField("growthPulseCount", "2000"), GrowthRawField("growthDate", "2026-11-30")
    ]

    private func drafts(_ batch: String, _ uids: [String]) -> [CreateNativeSampleDraft] {
        uids.map { CreateNativeSampleDraft(batchId: batch, substrateDescription: "STO(001)", sampleUID: $0) }
    }

    private func uids(_ n: Int, prefix: String = "smp_first") -> [String] {
        (1...n).map { _ in SampleIdentityRule.makeRandomUID() }
    }

    private func sampleDirs(_ root: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "records/samples").path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    @Test("Three Samples share one first Growth; parameters stored once; restart reads the same")
    func createsSamplesAndGrowthTogether() throws {
        let (root, store) = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let ids = uids(3)
        let outcome = NativeSampleCreationService(ruleProvider: FixedRules.bundled).createSamplesWithFirstGrowth(
            drafts: drafts("PN150", ids), growth: FirstGrowthRequest(operationID: "op-1", growthTypeID: "pld", fields: sro),
            rootURL: root, libraryStore: store, settings: .default)
        guard case let .success(result) = outcome else { Issue.record("\(outcome)"); return }
        #expect(result.samples.count == 3 && !result.replayed)
        let reread = try LibraryStore().growth.loadGrowthRecord(batchID: "PN150", rootURL: root)
        #expect(reread.growths.count == 1)
        #expect(Set(reread.growths[0].sampleUIDs) == Set(ids))
        #expect(reread.growths[0].parameters["oxygenPressure"] == .double(100))
        for uid in ids { #expect(reread.layers(forSampleUID: uid).count == 1) }
        // No growth numerics leak into Batch/Sample records.
        let sample = try #require(LibraryStore().decodeSample(from: root.appending(path: "records/samples/\(ids[0])/sample.json")))
        #expect(sample.numericTags.isEmpty)
    }

    @Test("Invalid Growth creates nothing")
    func invalidGrowthCreatesNothing() throws {
        let (root, store) = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let bad = [GrowthRawField("material", "SRO"), GrowthRawField("growthTemperature", "hot")]
        let outcome = NativeSampleCreationService(ruleProvider: FixedRules.bundled).createSamplesWithFirstGrowth(
            drafts: drafts("PN151", uids(2)), growth: FirstGrowthRequest(operationID: "op-bad", growthTypeID: "pld", fields: bad),
            rootURL: root, libraryStore: store, settings: .default)
        guard case let .failure(error) = outcome, case .growthRejected = error else { Issue.record("\(outcome)"); return }
        #expect(sampleDirs(root).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "records/batches/PN151").path))
    }

    @Test("Failure at the Growth write rolls back the Samples this call created and keeps the existing Batch bytes")
    func growthWriteFailureRollsBack() throws {
        let (root, store) = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        // Existing Batch with an unsupported (newer) Growth schema: the Growth commit must refuse.
        let seed = uids(1, prefix: "smp_seed")
        guard case .success = service.createSample(draft: drafts("PN152", seed)[0], rootURL: root, libraryStore: store, settings: .default) else {
            Issue.record("seed failed"); return
        }
        let batchJSON = root.appending(path: "records/batches/PN152/batch.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: batchJSON)) as? [String: Any])
        object[LibraryGrowthStore.growthSchemaKey] = 99
        try JSONSerialization.data(withJSONObject: object).write(to: batchJSON)
        let before = try Data(contentsOf: batchJSON)
        let dirsBefore = sampleDirs(root)

        let outcome = service.createSamplesWithFirstGrowth(
            drafts: drafts("PN152", uids(2)), growth: FirstGrowthRequest(operationID: "op-2", growthTypeID: "pld", fields: sro),
            rootURL: root, libraryStore: store, settings: .default)
        guard case let .failure(error) = outcome, case .growthRejected(.unsupportedGrowthSchema) = error else { Issue.record("\(outcome)"); return }
        #expect(sampleDirs(root) == dirsBefore)
        #expect(try Data(contentsOf: batchJSON) == before)
    }

    @Test("A retry after a crash between Sample and Growth writes completes the Growth once, no duplicate UID")
    func retryCompletesAfterCrash() throws {
        let (root, store) = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let ids = uids(2)
        // Simulated crash: Samples exist, Growth was never written.
        for draft in drafts("PN153", ids) {
            guard case .success = service.createSample(draft: draft, rootURL: root, libraryStore: store, settings: .default) else { Issue.record("seed"); return }
        }
        let request = FirstGrowthRequest(operationID: "op-retry", growthTypeID: "pld", fields: sro)
        guard case let .success(first) = service.createSamplesWithFirstGrowth(drafts: drafts("PN153", ids), growth: request, rootURL: root, libraryStore: store, settings: .default) else {
            Issue.record("retry failed"); return
        }
        #expect(!first.replayed)
        let afterFirst = try LibraryStore().growth.loadGrowthRecord(batchID: "PN153", rootURL: root).growths.map(\.id)
        #expect(afterFirst.count == 1)
        guard case let .success(again) = service.createSamplesWithFirstGrowth(drafts: drafts("PN153", ids), growth: request, rootURL: root, libraryStore: store, settings: .default) else {
            Issue.record("replay failed"); return
        }
        #expect(again.replayed)
        #expect(try LibraryStore().growth.loadGrowthRecord(batchID: "PN153", rootURL: root).growths.map(\.id) == afterFirst)
        #expect(sampleDirs(root).count == 2)
    }

    @Test("A new Sample in an existing Batch joins only its own Growth; history is not extended or copied")
    func newSampleInExistingBatchJoinsOnlyNewGrowth() throws {
        let (root, store) = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)
        let a = uids(2, prefix: "smp_a"), late = uids(1, prefix: "smp_late")
        guard case .success = service.createSamplesWithFirstGrowth(drafts: drafts("PN154", a), growth: FirstGrowthRequest(operationID: "op-a", growthTypeID: "pld", fields: sro),
                                                                   rootURL: root, libraryStore: store, settings: .default) else { Issue.record("a"); return }
        let cobalt = [GrowthRawField("material", "Co"), GrowthRawField("sputterPower", "40 W"), GrowthRawField("filmThickness", "7")]
        guard case .success = service.createSamplesWithFirstGrowth(drafts: drafts("PN154", late), growth: FirstGrowthRequest(operationID: "op-late", growthTypeID: "sputtering", fields: cobalt),
                                                                   rootURL: root, libraryStore: store, settings: .default) else { Issue.record("late"); return }
        let record = try LibraryStore().growth.loadGrowthRecord(batchID: "PN154", rootURL: root)
        #expect(record.growths.count == 2)
        #expect(record.layers(forSampleUID: late[0]).map(\.growthTypeId) == ["sputtering"])
        #expect(record.growths[0].sampleUIDs == a)
    }
}
