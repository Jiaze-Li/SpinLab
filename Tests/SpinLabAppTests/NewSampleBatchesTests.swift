// New Batches, their Samples and first Growth are created from a plan, like in the New Sample window (#894).
import Foundation
import SpinLabCore
import Testing
@testable import SpinLabApp

@Suite("New Batches from a plan (#894)", .rulesGlobalState)
struct NewSampleBatchesTests {
    private struct World {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_New_\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = LibraryStore()

        init() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try store.initializeV2Library(at: root)
            _ = try AssetTestSupport.makeSample(store: store, root: root, batch: "ZZ1")
        }

        func run(_ plan: NewSamplePlan, write: Bool) throws -> NewSampleReport {
            try NewSampleBatches(store: LibraryStore(), rootURL: root, settings: .default, rules: .builtin,
                                 choices: .init(treatments: ["HF", "o"], materials: ["STO", "NbSTO"], orientations: ["001", "110"], defaultTreatment: "o"),
                                 labOptions: ["Lab A"], materialOptions: ["NNO"]).run(plan, write: write)
        }

        func index() throws -> LibraryIndex { try LibraryStore().readOnlyCompleteIndex(rootURL: root) }
        func samples(_ batch: String) throws -> [LibrarySample] { try index().samples.filter { $0.batchId == batch } }
        func growths(_ batch: String) throws -> [LibraryGrowth] { try LibraryStore().growth.loadGrowthRecord(batchID: batch, rootURL: root).growths }

        /// Every record file with its bytes.
        func records() throws -> [String: Data] {
            let folder = root.appending(path: "records", directoryHint: .isDirectory)
            var files: [String: Data] = [:]
            for case let path as String in FileManager.default.enumerator(atPath: folder.path) ?? .init() where path.hasSuffix(".json") {
                files[path] = try Data(contentsOf: folder.appending(path: path))
            }
            return files
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private static func plan() -> NewSamplePlan {
        let growth = ["growthDate": "2026-01-02", "lab": "Lab A", "material": "NNO", "growthTemperature": "750", "oxygenPressure": "140",
                      "laserVoltage": "25.8", "attenuator": "yes", "growthPulseCount": "2000", "growthPulseFrequency": "2", "frontEnergy": "unknown"]
        return NewSamplePlan(schema: NewSamplePlan.schemaName, batches: [
            .init(submissionID: UUID().uuidString, batchID: "ZZ2", substrates: [.init(treatment: "o", material: "STO", orientation: "001"),
                                                                                .init(treatment: "", material: "NbSTO", orientation: "110")],
                  growthType: "pld", growth: growth, note: "row as written"),
            .init(submissionID: UUID().uuidString, batchID: "ZZ3", substrates: [.init(treatment: "HF", material: "STO", orientation: "001")],
                  growthType: "pld", growth: growth, note: nil)
        ])
    }

    @Test("A check writes nothing; a creation writes the Samples, one Growth and the Note; a repeat writes nothing")
    func checkCreateRepeat() throws {
        let w = try World(); defer { w.remove() }
        let plan = Self.plan()
        let before = try w.records()
        let checked = try w.run(plan, write: false)
        #expect(checked.state == "checked" && checked.counts == ["ready": 2])
        #expect(checked.batches[0].samples.map(\.substrate) == ["o STO(001)", "o NbSTO(110)"])
        #expect(checked.batches[0].notGiven.contains("sampleHeight") && checked.batches[0].notGiven.contains("frontEnergy") && !checked.batches[0].notGiven.contains("lab"))
        #expect(try w.records() == before)

        let created = try w.run(plan, write: true)
        #expect(created.state == "created" && created.counts == ["created": 2])
        #expect(created.batches.map(\.parameters) == checked.batches.map(\.parameters))
        let samples = try w.samples("ZZ2")
        #expect(Set(samples.map(\.id)) == Set(checked.batches[0].samples.map(\.sampleUID)))
        #expect(Set(samples.map(\.origin)) == ["native"] && samples.allSatisfy { $0.notes == "row as written" })
        #expect(try w.samples("ZZ3").map(\.notes) == [nil])
        let growth = try #require(try w.growths("ZZ2").first)
        #expect(try w.growths("ZZ2").count == 1 && Set(growth.sampleUIDs) == Set(samples.map(\.id)))
        #expect(growth.occurredOn == "2026-01-02" && growth.pending.isEmpty)
        #expect(growth.parameters["laserVoltage"] == .double(25.8) && growth.parameters["attenuator"] == .boolean(true))
        #expect(growth.parameters.mapValues(\.canonicalText) == checked.batches[0].parameters)

        let after = try w.records()
        #expect(before.allSatisfy { after[$0.key] == $0.value })
        let repeated = try w.run(plan, write: true)
        #expect(repeated.counts == ["alreadyCreated": 2])
        #expect(try w.records() == after)
    }

    @Test("One refused Batch stops the whole plan and says why")
    func refusals() throws {
        let w = try World(); defer { w.remove() }
        let before = try w.records()
        func refuses(_ reason: String, _ change: (inout NewSamplePlan.Batch) -> Void) throws {
            var plan = Self.plan()
            change(&plan.batches[1])
            let report = try w.run(plan, write: true)
            #expect(report.state == "refused" && report.batches.map(\.state) == ["ready", "refused"], "\(reason)")
            #expect(report.batches[1].reason?.contains(reason) == true, "\(report.batches[1].reason ?? "")")
            #expect(try w.records() == before)
        }
        try refuses("already in the Library") { $0.batchID = "zz1" }
        try refuses("not a UUID") { $0.submissionID = "row-3" }
        try refuses("no substrate") { $0.substrates = [] }
        try refuses("material 'XTO' is not in the Rules Book") { $0.substrates[0].material = "XTO" }
        try refuses("orientation '' is not in the Rules Book") { $0.substrates[0].orientation = "" }
        try refuses("Lab 'Lab B' is not in the Rules Book") { $0.growth["lab"] = "Lab B" }
        try refuses("'oxygen' is not a field") { $0.growth["oxygen"] = "140" }
        try refuses("Unknown Growth Type") { $0.growthType = "mbe" }
        try refuses("Could not read '1月2日'") { $0.growth["growthDate"] = "1月2日" }
        try refuses("material") { $0.growth["material"] = nil }
        try refuses("relative traversal") { $0.batchID = "../ZZ3" }
    }

    @Test("A plan that repeats a Batch or a submission, or is another file, is no plan")
    func malformedPlans() throws {
        let w = try World(); defer { w.remove() }
        var sameBatch = Self.plan(); sameBatch.batches[1].batchID = "zz2"
        var sameSubmission = Self.plan(); sameSubmission.batches[1].submissionID = sameSubmission.batches[0].submissionID.lowercased()
        var otherFile = Self.plan(); otherFile.schema = GrowthConversionPlan.schemaName
        var empty = Self.plan(); empty.batches = []
        for plan in [sameBatch, sameSubmission, otherFile, empty] {
            #expect(throws: (any Error).self) { try w.run(plan, write: true) }
        }
    }

    @Test("A changed plan for a created Batch is refused; a Batch left without its Growth is completed; a used submission names no second Batch")
    func afterCreation() throws {
        let w = try World(); defer { w.remove() }
        let plan = Self.plan()
        _ = try w.run(plan, write: true)
        let after = try w.records()
        var changed = plan; changed.batches[0].growth["growthTemperature"] = "700"
        #expect(try w.run(changed, write: true).state == "refused")
        var renamed = plan; renamed.batches[0].batchID = "ZZ9"
        #expect(try w.run(renamed, write: true).batches[0].reason?.contains("already used for Batch ZZ2") == true)
        #expect(try w.records() == after)

        let growth = try #require(try w.growths("ZZ3").first)
        try w.store.growth.removeGrowthOfFailedCreation(growth.id, batchID: "ZZ3", rootURL: w.root)
        #expect(try w.growths("ZZ3").isEmpty)
        #expect(try w.run(plan, write: true).batches.map(\.state) == ["alreadyCreated", "created"])
        #expect(try w.growths("ZZ3").map(\.id) == [growth.id] && w.samples("ZZ3").count == 1)
    }

    @Test("The command checks without writing, creates, and refuses an unknown action, a missing plan and a held Library")
    func command() throws {
        let w = try World(); defer { w.remove() }
        let locks = FileManager.default.temporaryDirectory.appending(path: "locks-\(UUID().uuidString)", directoryHint: .isDirectory)
        let planURL = FileManager.default.temporaryDirectory.appending(path: "plan-\(UUID().uuidString).json")
        defer { for url in [locks, planURL] { try? FileManager.default.removeItem(at: url) } }
        try withSeededRulesBook { _, _ in
            // The lists the command itself reads.
            let choices = NativeSampleSubstrateChoices.current()
            var plan = Self.plan()
            for index in plan.batches.indices {
                plan.batches[index].substrates = [.init(treatment: "", material: try #require(choices.materials.first), orientation: try #require(choices.orientations.first))]
                plan.batches[index].growth["lab"] = NewSampleFields.labOptions().first
                plan.batches[index].growth["material"] = NewSampleFields.growthMaterialOptions().first ?? "NNO"
            }
            try JSONEncoder().encode(plan).write(to: planURL)
            var environment = InboxAgentCommandLine.Environment()
            environment.configureRules = { "test" }
            environment.isolation = nil
            environment.lease = LibraryWriteLease(lockDirectory: locks)
            func run(_ words: String...) throws -> (output: String?, exitCode: Int32) {
                try InboxAgentCommandLine.run(command: "new-samples", arguments: ["SpinLab", "--inbox-agent", "new-samples"] + words, environment: environment)
            }
            func state(_ output: String?) throws -> String {
                try JSONDecoder().decode(NewSampleReport.self, from: Data(try #require(output).utf8)).state
            }
            #expect(throws: (any Error).self) { try run("add", "--plan", planURL.path) }
            #expect(throws: (any Error).self) { try run("create", "--library", w.root.path) }
            withUnconfiguredRules { #expect(throws: (any Error).self) { try run("check", "--plan", planURL.path, "--library", w.root.path) } }

            let checked = try run("check", "--plan", planURL.path, "--library", w.root.path)
            #expect(checked.exitCode == 0)
            #expect(try state(checked.output) == "checked")
            #expect(try w.samples("ZZ2").isEmpty)

            let other = LibraryWriteLease(lockDirectory: locks)
            #expect(other.acquire(rootURL: w.root) == .writable)
            #expect(throws: (any Error).self) { try run("create", "--plan", planURL.path, "--library", w.root.path) }
            other.release()
            #expect(try w.samples("ZZ2").isEmpty)

            #expect(try state(run("create", "--plan", planURL.path, "--library", w.root.path).output) == "created")
            #expect(try w.samples("ZZ2").count == 1 && w.growths("ZZ2").count == 1)
        }
    }
}
