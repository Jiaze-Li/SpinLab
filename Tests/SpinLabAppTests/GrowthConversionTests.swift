// Old growth conditions become Growth records from a reviewed plan, and every reader then uses them (#842).
import Foundation
import SpinLabCore
import Testing
@testable import SpinLabApp

@Suite("Old growth conditions become Growth records (#842)", .rulesGlobalState)
struct GrowthConversionTests {
    /// A synthetic V2 Library with two Batches whose first number was cut out of the wrong part of the text.
    private struct World {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Convert_\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = LibraryStore()
        var samples: [String: [LibrarySample]] = [:]
        static let text = ["生长温度": "90mT，710C", "氧压": "55 mT", "日期": "1月2日"]
        static let numbers = ["温度": "90 °C", "氧压": "55 mT", "电阻": "5 kΩ"]

        init() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try store.initializeV2Library(at: root)
            for batch in ["ZZ1", "ZZ2"] {
                samples[batch] = [try AssetTestSupport.makeSample(store: store, root: root, batch: batch), try AssetTestSupport.makeSample(store: store, root: root, batch: batch)]
                try store.batchRecords.save(in: store.v2BatchDirectoryURL(root, batchID: batch)) { existing in
                    var record = try #require(existing)
                    record.metadata = Self.text
                    record.numericDisplay = Self.numbers
                    record.numericTags = ["温度": 90, "氧压": 55, "电阻": 5]
                    return record
                }
            }
        }

        func plan(_ batches: [String] = ["ZZ1", "ZZ2"]) -> GrowthConversionPlan {
            GrowthConversionPlan(schema: GrowthConversionPlan.schemaName, batches: batches.map { batch in
                .init(batchID: batch, growthType: "pld", fields: [
                    .init(key: "growthTemperature", value: "710 C", readFrom: "90mT，710C"),
                    .init(key: "氧压", value: "55 mT"),
                    .init(key: "growthDate", value: "2026-01-02", readFrom: "1月2日", inferred: true)
                ], reviewedBatch: .init(metadata: Self.text, numericDisplay: Self.numbers),
                reviewedSamples: Dictionary(uniqueKeysWithValues: (samples[batch] ?? []).map {
                    ($0.sampleUID ?? $0.id, .init(metadata: $0.metadata, numericDisplay: $0.numericDisplay))
                }))
            })
        }

        func run(_ plan: GrowthConversionPlan, write: Bool) throws -> GrowthConversionReport {
            try GrowthConversion(store: LibraryStore(), rootURL: root, rules: .builtin).run(plan, write: write)
        }

        func bytes(_ batch: String) throws -> Data { try Data(contentsOf: store.v2BatchDirectoryURL(root, batchID: batch).appending(path: "batch.json")) }
        func record(_ batch: String) throws -> GrowthBatchRecord { try LibraryStore().growth.loadGrowthRecord(batchID: batch, rootURL: root) }
        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test("A check writes nothing; a conversion writes one Growth per Batch for all its Samples and keeps the old text; a repeat writes nothing")
    func checkConvertRepeat() throws {
        let w = try World(); defer { w.remove() }
        let before = try w.bytes("ZZ1")
        let checked = try w.run(w.plan(), write: false)
        #expect(checked.state == "checked" && checked.counts == ["ready": 2])
        #expect(try w.bytes("ZZ1") == before)

        let converted = try w.run(w.plan(), write: true)
        #expect(converted.state == "converted" && converted.counts == ["converted": 2])
        #expect(converted.batches.map(\.parameters) == checked.batches.map(\.parameters))
        let growth = try #require(try w.record("ZZ1").growths.first)
        #expect(growth.parameters["growthTemperature"] == .double(710) && growth.parameters["oxygenPressure"] == .double(55))
        #expect(growth.occurredOn == "2026-01-02")
        #expect(growth.provenance["growthDate"] == GrowthProvenance(kind: .inferred, raw: "1月2日", rule: "reviewed-reading"))
        #expect(growth.provenance["growthTemperature"]?.raw == "90mT，710C")
        #expect(growth.sampleUIDs == w.samples["ZZ1"]?.map { $0.sampleUID ?? $0.id }.sorted())
        let batch = try w.store.batchRecords.read(in: w.store.v2BatchDirectoryURL(w.root, batchID: "ZZ1"))
        #expect(batch.metadata == World.text && batch.numericDisplay == World.numbers)

        let after = try w.bytes("ZZ1")
        let repeated = try w.run(w.plan(), write: true)
        #expect(repeated.counts == ["alreadyConverted": 2])
        #expect(try w.bytes("ZZ1") == after)
    }

    @Test("One refused Batch stops the whole conversion: changed text, another set of Samples, a value that cannot be, Growths already there, a different second plan")
    func refusals() throws {
        let w = try World(); defer { w.remove() }
        let before = try w.bytes("ZZ1")
        func refuses(_ change: (inout GrowthConversionPlan.Batch) -> Void, _ reason: String) throws {
            var plan = w.plan()
            change(&plan.batches[1])
            let report = try w.run(plan, write: true)
            #expect(report.state == "refused" && report.counts == ["ready": 1, "refused": 1])
            #expect(report.batches[1].reason?.contains(reason) == true, "\(report.batches[1].reason ?? "no reason")")
            #expect(try w.bytes("ZZ1") == before)
        }
        try refuses({ $0.reviewedBatch.metadata["氧压"] = "60 mT" }, "not the one that was reviewed")
        try refuses({ $0.reviewedBatch.numericDisplay["氧压"] = "60 mT" }, "not the one that was reviewed")
        try refuses({ plan in plan.reviewedSamples = plan.reviewedSamples.filter { $0.key == plan.reviewedSamples.keys.sorted()[0] } }, "Samples of this Batch")
        try refuses({ $0.fields.append(.init(key: "growthTemperature", value: "90 C")) }, "two different values")
        try refuses({ $0.batchID = "ZZ9" }, "not found")
        try refuses({ $0.fields[1].readFrom = "55 mT (gauge)" }, "needs a Tag ID")

        #expect(try w.run(w.plan(["ZZ2"]), write: true).state == "converted")
        try refuses({ $0.fields[0].value = "720 C" }, "already used")
    }

    @Test("Growths a person recorded are never converted over")
    func existingGrowth() throws {
        let w = try World(); defer { w.remove() }
        try w.store.growth.commitGrowthAppend(GrowthAppendSubmission(
            operationID: "by-hand", batchID: "ZZ1", growthTypeID: "pld", fields: [GrowthRawField("material", "SRO")],
            sampleUIDs: [w.samples["ZZ1"]![0].sampleUID!], origin: .historical(pldConventions: true), orderCheck: .observedTail(nil)
        ), rootURL: w.root)
        let report = try w.run(w.plan(), write: true)
        #expect(report.state == "refused" && report.batches[0].state == "refused")
        #expect(try w.record("ZZ1").growths.count == 1)
        #expect(try w.record("ZZ2").growths.isEmpty)
    }

    @Test("After the conversion the Workbench, the Sample page and the search preview show the Growth values, never the old numbers")
    func readersUseGrowths() async throws {
        let w = try World(); defer { w.remove() }
        let sample = try #require(w.samples["ZZ1"]?.first)
        let actor = SpinLabDataActor()
        func workbench() async throws -> [String: String] {
            try await actor.lookupSampleNumericDisplay(libraryRootPath: w.root.path, sampleKey: sample.sampleUID ?? sample.id)
        }
        #expect(try await workbench()["温度"] == "90 °C")
        _ = try w.run(w.plan(), write: true)
        #expect(try await workbench() == ["温度": "710 °C", "氧压": "55 mTorr", "电阻": "5 kΩ"])

        let batch = try w.store.batchRecords.read(in: w.store.v2BatchDirectoryURL(w.root, batchID: "ZZ1"))
        let service = LibraryViewComputationService()
        let record = try w.record("ZZ1")
        let preview = service.makeDetailSections(for: sample, batch: batch, growths: record).numericFields
        #expect(preview.first { $0.label == "温度" }?.value == "710 °C")
        // The Sample page lists the layers themselves.
        #expect(service.makeDetailSections(for: sample, batch: batch, growths: record, listsLayers: true).numericFields.map(\.label) == ["电阻"])
        #expect(service.makeDetailSections(for: sample, batch: batch, growths: .init(schemaVersion: nil, growths: []), listsLayers: true).numericFields.count == 3)
    }

    @Test("A condition that differs between layers has no single number")
    func layersThatDiffer() throws {
        let w = try World(); defer { w.remove() }
        _ = try w.run(w.plan(["ZZ1"]), write: true)
        let sample = try #require(w.samples["ZZ1"]?.first)
        let first = try #require(try w.record("ZZ1").growths.first)
        try w.store.growth.commitGrowthAppend(GrowthAppendSubmission(
            operationID: "second", batchID: "ZZ1", growthTypeID: "pld", fields: [GrowthRawField("growthTemperature", "650"), GrowthRawField("oxygenPressure", "55")],
            sampleUIDs: [sample.sampleUID!], origin: .historical(pldConventions: true), orderCheck: .observedTail(first.id)
        ), rootURL: w.root)
        let shown = GrowthNumericFields.display(sample: sample, batch: nil, record: try w.record("ZZ1"))
        #expect(shown["温度"] == nil && shown["生长温度"] == nil && shown["氧压"] == "55 mTorr")
    }

    @Test("The command checks without writing, converts, and refuses an unknown action, a missing plan and a held Library")
    func command() throws {
        let w = try World(); defer { w.remove() }
        let planURL = FileManager.default.temporaryDirectory.appending(path: "plan-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: planURL) }
        try JSONEncoder().encode(w.plan()).write(to: planURL)
        let locks = FileManager.default.temporaryDirectory.appending(path: "locks-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: locks) }
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "test" }
        environment.isolation = nil
        environment.lease = LibraryWriteLease(lockDirectory: locks)
        func run(_ words: String...) throws -> (output: String?, exitCode: Int32) {
            try InboxAgentCommandLine.run(command: "growths", arguments: ["SpinLab", "--inbox-agent", "growths"] + words, environment: environment)
        }
        func state(_ output: String?) throws -> String {
            try JSONDecoder().decode(GrowthConversionReport.self, from: Data(try #require(output).utf8)).state
        }
        #expect(throws: (any Error).self) { try run("undo", "--plan", planURL.path) }
        #expect(throws: (any Error).self) { try run("convert", "--library", w.root.path) }

        let checked = try run("check", "--plan", planURL.path, "--library", w.root.path)
        #expect(checked.exitCode == 0)
        #expect(try state(checked.output) == "checked")
        #expect(try w.record("ZZ1").growths.isEmpty)

        let other = LibraryWriteLease(lockDirectory: locks)
        #expect(other.acquire(rootURL: w.root) == .writable)
        #expect(throws: (any Error).self) { try run("convert", "--plan", planURL.path, "--library", w.root.path) }
        other.release()
        #expect(try w.record("ZZ1").growths.isEmpty)

        #expect(try state(run("convert", "--plan", planURL.path, "--library", w.root.path).output) == "converted")
        #expect(try w.record("ZZ1").growths.count == 1)
    }
}
