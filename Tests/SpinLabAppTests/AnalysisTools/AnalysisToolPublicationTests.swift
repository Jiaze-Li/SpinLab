import AnalysisFramework
import AnalysisList
import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// What a topic page shows as SpinLab's calculation comes from SpinLab's own run on the Library when it is saved.
/// Synthetic loops: 3ω is 2 mΩ times a factor that depends on the angle of the device.
@Suite("Research update: results of the analyses", .rulesGlobalState)
struct AnalysisToolPublicationTests {
    typealias T = ThreeOmegaReadOnlyAnalysisTests

    struct Lab {
        let world: ResearchEvidenceFillingTests.World
        var tools: AnalysisToolResults { .init(folder: world.scratch.appending(path: "tools", directoryHint: .isDirectory)) }

        /// One device; its Dataset.
        func measure(_ angle: Int, factor: Double, salt: Int, temperature: String = "30") throws -> String {
            try world.add("\(angle)deg", ScreeningRunTests.thirdScaled(T.csv(salt: salt, temperature: temperature), by: factor), temperature: temperature)
        }

        /// What `tool symmetry --sample` does, and the result of one harmonic.
        func run(harmonic: Int = 3) throws -> AnalysisToolResult {
            let question = AnalysisOfSamples(analysis: try #require(analyses.first { $0.name == "symmetry" }), rootURL: world.e.root, assets: world.e.service)
            let kept = try question.run([.init(uid: world.e.s.uidA, name: "A")]).kept
            try tools.keep(kept)
            return try #require(kept.first { $0.report.conditions.contains("harmonic \(harmonic)") })
        }

        func save(_ ids: [String]) throws -> ResearchSaveResult {
            var draft = world.draft([])
            draft.toolResults = ids
            draft.claims[0].evidence = ids
            return try world.save(draft, filling: ThreeOmegaResearchEvidence.Filling(toolResultsFolder: tools.folder))
        }

        func expectRefused(_ id: String, saying text: String) throws {
            let before = try T().snapshot(world.e.root)
            let result = try save([id])
            #expect(result.state == "refused" && result.problems.contains { $0.contains(id) && $0.contains(text) }, "\(text): \(result.problems)")
            #expect(try T().snapshot(world.e.root) == before)
        }
    }

    @Test("A draft names the id; SpinLab writes the answer and every value with its Dataset")
    func stored() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let datasets = try (0..<12).map { step in
            try lab.measure(step * 30, factor: 1 + 0.5 * cos(2 * Double(step) * .pi / 6), salt: step)
        }
        let report = try lab.run()
        #expect(report.report.summary[0].hasPrefix("结论：2 重"), "\(report.report.summary)")
        let result = try lab.save([report.id])
        let update = try lab.world.update(result)
        let kept = try #require(update.toolResults?.first)
        #expect(update.toolResults?.count == 1 && kept.id == report.id && kept.summary == report.report.summary && kept.state == "conclusion")
        #expect(kept.sampleUID == lab.world.e.s.uidA && kept.title == "对称性" && kept.quantity == "R_AHE" && kept.method == "HFE" && kept.sources?.first?.contains("doi:") == true)
        #expect(kept.conditions?.starts(with: ["harmonic 3", "temperature 30 K"]) == true && kept.table == report.report.table.csv)
        #expect(kept.datasets?.map(\.id) == datasets.sorted() && kept.datasets?.allSatisfy { $0.revision == 1 } == true)
        #expect(update.samples.map(\.uid) == [lab.world.e.s.uidA])
        let topicID = try #require(result.topicID)
        let shown = try #require(try lab.world.service.show(topicID: topicID))
        #expect(shown.datasets.filter { $0.evidenceID == report.id && $0.state == "current" }.count == 12)
        // `analyze list --topic` does not call them new.
        #expect(shown.usedDatasetIDs.isSuperset(of: datasets))
    }

    @Test("A result SpinLab does not get from the Library itself is refused, with the reason")
    func refused() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        for (salt, (angle, factor)) in [(0, 1.5), (30, 1), (60, 0.5), (90, 1.2)].enumerated() { _ = try lab.measure(angle, factor: factor, salt: salt) }
        let report = try lab.run()
        let symmetry = try #require(analyses.first { $0.name == "symmetry" })

        try lab.expectRefused("sym-00000000", saying: "There is no tool result")
        // The same table handed in by somebody, and one with a value changed under the name of the Sample.
        let typed = AnalysisToolResult(try #require(symmetry.run(report.report.table).reports.first))
        try lab.tools.keep([typed])
        try lab.expectRefused(typed.id, saying: "do not come from a Sample of this Library")
        let first = try #require(report.report.table.csv.split(separator: "\n").dropFirst().first).split(separator: ",")
        let changed = report.report.table.csv.replacingOccurrences(of: ",\(first[1]),", with: ",0.5,")
        #expect(changed != report.report.table.csv)
        let forged = AnalysisToolResult(try #require(symmetry.run(.init(csv: changed)).reports.first), sampleUID: lab.world.e.s.uidA, method: "HFE")
        try lab.tools.keep([forged])
        try lab.expectRefused(forged.id, saying: "does not get this result from the Library today")
        // One that an older version kept, without what a result has today.
        try Data(#"{"id": "sym-87654321", "tool": "symmetry"}"#.utf8).write(to: lab.tools.folder.appending(path: "sym-87654321.json"))
        try lab.expectRefused("sym-87654321", saying: "another version of SpinLab")
        try ScreeningRun.encode(report).write(to: lab.tools.folder.appending(path: "sym-12345678.json"))
        try lab.expectRefused("sym-12345678", saying: "holds another one")

        // Words somebody edited are not what is stored: SpinLab's own are, also when it cannot judge.
        try lab.tools.keep([report])
        let file = lab.tools.folder.appending(path: "\(report.id).json")
        try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: report.report.summary[0], with: "结论：3 重对称").write(to: file, atomically: true, encoding: .utf8)
        #expect(try lab.world.update(try lab.save([report.id])).toolResults?.first?.summary == report.report.summary)

        // A Dataset more, and the result of yesterday is not today's.
        _ = try lab.measure(120, factor: 1, salt: 9)
        try lab.expectRefused(report.id, saying: "a Dataset of the Sample was added or corrected")
    }

    @Test("A multi-sample compare result publishes with all participating samples and refuses tampering")
    func publishMultiSampleCompareResult() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let uidA = lab.world.e.s.uidA
        let sampleA = try #require(lab.world.e.service.activeSample(uidA, rootURL: lab.world.e.root))
        let uidB = lab.world.e.s.uidB
        let store = LibraryStore()
        if var sampleB = lab.world.e.service.activeSample(uidB, rootURL: lab.world.e.root) {
            sampleB.substrateDisplay = sampleA.substrateDisplay
            sampleB.substrateRaw = sampleA.substrateRaw
            try store.writeSampleChecked(sampleB, to: store.v2SampleDirectoryURL(lab.world.e.root, sampleUID: uidB))
        }
        try store.growth.commitGrowthAppend(GrowthAppendSubmission(
            operationID: "op-a", batchID: sampleA.batchId, growthTypeID: "pld",
            fields: [.init("frontEnergy", "1.5")], sampleUIDs: [uidA],
            origin: .historical(pldConventions: false), orderCheck: .acknowledged
        ), rootURL: lab.world.e.root)
        let sampleB = try #require(lab.world.e.service.activeSample(uidB, rootURL: lab.world.e.root))
        try store.growth.commitGrowthAppend(GrowthAppendSubmission(
            operationID: "op-b", batchID: sampleB.batchId, growthTypeID: "pld",
            fields: [.init("frontEnergy", "2.5")], sampleUIDs: [uidB],
            origin: .historical(pldConventions: false), orderCheck: .acknowledged
        ), rootURL: lab.world.e.root)

        _ = try T().add(lab.world.e, device: "0deg", csv: ScreeningRunTests.thirdScaled(T.csv(salt: 1, temperature: "30"), by: 1.0), temperature: "30", sampleUID: uidA)
        _ = try T().add(lab.world.e, device: "0deg", csv: ScreeningRunTests.thirdScaled(T.csv(salt: 2, temperature: "30"), by: 2.0), temperature: "30", sampleUID: uidB)

        let compare = try #require(analyses.first { $0.name == "compare" })
        let question = AnalysisOfSamples(analysis: compare, rootURL: lab.world.e.root, assets: lab.world.e.service, parameter: "frontEnergy")
        let kept = try question.run([.init(uid: uidA, name: sampleA.displayName), .init(uid: uidB, name: sampleB.displayName)]).kept
        try lab.tools.keep(kept)
        let third = try #require(kept.first { $0.report.conditions.contains("harmonic 3") })
        #expect(third.id.hasPrefix("com-"))
        #expect(Set(third.sampleUIDs ?? []) == Set([uidA, uidB]))

        let saved = try lab.save([third.id])
        let update = try lab.world.update(saved)
        let stored = try #require(update.toolResults?.first)
        #expect(stored.id == third.id && stored.tool == "compare")
        #expect(Set(stored.sampleUIDs ?? []) == Set([uidA, uidB]))
        #expect(Set(update.samples.map(\.uid)).isSuperset(of: [uidA, uidB]))
        #expect(stored.datasets?.count == 2)

        // Tampered table produces a different id and is refused against today's Library.
        let firstLine = try #require(third.report.table.csv.split(separator: "\n").dropFirst().first).split(separator: ",")
        let tamperedCSV = third.report.table.csv.replacingOccurrences(of: ",\(firstLine[1]),", with: ",0.9999,")
        let tamperedReport = try #require(compare.run(.init(csv: tamperedCSV)).reports.first)
        let tampered = AnalysisToolResult(tamperedReport, sampleUID: uidA, sampleUIDs: [uidA, uidB].sorted(), method: "HFE", parameter: "frontEnergy")
        try lab.tools.keep([tampered])
        try lab.expectRefused(tampered.id, saying: "does not get this result from the Library today")
    }
}
