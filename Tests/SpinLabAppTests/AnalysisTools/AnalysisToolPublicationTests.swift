import Foundation
import Testing
import Analyses
@testable import AnalysisCommon
@testable import SpinLabApp
@testable import SpinLabCore

/// What a topic page shows as SpinLab's calculation is calculated again and checked against the Datasets when it is saved.
/// Synthetic loops: 3ω is 2 mΩ times a factor that depends on the angle of the device.
@Suite("Research update: results of the analysis tools", .rulesGlobalState)
struct AnalysisToolPublicationTests {
    typealias T = ThreeOmegaReadOnlyAnalysisTests

    struct Lab {
        let world: ResearchEvidenceFillingTests.World
        var tools: AnalysisToolResults { .init(folder: world.scratch.appending(path: "tools", directoryHint: .isDirectory)) }

        /// One device; the point an agent would read from `analyze run`.
        func measure(_ angle: Int, factor: Double, salt: Int, temperature: String = "30") throws -> AnalysisPoint {
            let csv = ScreeningRunTests.thirdScaled(T.csv(salt: salt, temperature: temperature), by: factor)
            let dataset = try world.add("\(angle)deg", csv, temperature: temperature)
            let sweeps = try ThreeOmegaReadOnlyAnalysis.run(selection: .init(datasetIDs: [dataset]), rootURL: world.e.root, service: world.e.service).sweeps
            let value = try #require(sweeps.first { $0.harmonic == 3 }?.raheHFEOhm)
            return .init(quantity: "R_AHE", harmonic: 3, method: "HFE", value: value, angleDeg: Double(angle), source: dataset)
        }

        /// What `tool symmetry` does.
        func run(_ points: [AnalysisPoint], by name: String = "symmetry") throws -> AnalysisToolResult {
            try tools.keep(#require(Analyses.all.first { $0.name == name }).run(.init(points: points)))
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

    @Test("A draft names the id; SpinLab writes the answer, every point with its Dataset, and the values left out")
    func stored() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let points = try (0..<12).map { step in
            try lab.measure(step * 30, factor: 1 + 0.5 * cos(2 * Double(step) * .pi / 6), salt: step)
        }
        let again = try lab.measure(0, factor: 0.4, salt: 20)
        let report = try lab.run(points)
        #expect(report.report.summary[0].hasPrefix("结论：2 重"), "\(report.report.summary)")
        let result = try lab.save([report.id])
        let update = try lab.world.update(result)
        let kept = try #require(update.toolResults?.first)
        #expect(update.toolResults?.count == 1 && kept.id == report.id && kept.summary == report.report.summary && kept.title == "对称性" && kept.sources?.first?.contains("doi:") == true && kept.state == "conclusion")
        #expect(kept.sampleUID == lab.world.e.s.uidA && kept.harmonic == 3 && kept.method == "HFE" && kept.temperatureK == 30)
        #expect(kept.points.map(\.dataset) == report.report.input.points.map { .init(id: $0.source ?? "", revision: 1) })
        #expect(kept.points.first?.device == "0deg" && kept.points.allSatisfy { $0.error == nil })
        #expect(kept.notes.contains { $0.contains("1 个值没有用") && $0.contains(again.source ?? "-") }, "\(kept.notes)")
        #expect(update.samples.map(\.uid) == [lab.world.e.s.uidA])
        let topicID = try #require(result.topicID)
        let shown = try #require(try lab.world.service.show(topicID: topicID))
        #expect(shown.datasets.filter { $0.evidenceID == report.id && $0.state == "current" }.count == 12)
        // `analyze list --topic` does not call them new.
        #expect(shown.usedDatasetIDs.isSuperset(of: points.compactMap(\.source)))
    }

    @Test("A result that SpinLab cannot calculate again from its own values is refused, with the reason")
    func refused() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let points = try [(0, 1.5), (30, 1), (60, 0.5), (90, 1.2)].enumerated().map { try lab.measure($1.0, factor: $1.1, salt: $0) }
        func change(_ index: Int, _ edit: (inout AnalysisPoint) -> Void) -> [AnalysisPoint] {
            var points = points
            edit(&points[index])
            return points
        }

        try lab.expectRefused("sym-00000000", saying: "There is no tool result")
        try lab.expectRefused(try lab.run(change(1) { $0.source = nil }).id, saying: "names no Dataset")
        try lab.expectRefused(try lab.run(change(1) { $0.value *= 1.01 }).id, saying: "is not the R_AHE(3ω) HFE")
        try lab.expectRefused(try lab.run(points.map { var point = $0; point.quantity = nil; return point }).id, saying: "does not say that it is R_AHE")
        // 2ω changes its sign with half a turn, so a 3ω value under its name would get the wrong rule.
        try lab.expectRefused(try lab.run(points.map { var point = $0; point.harmonic = 2; return point }).id, saying: "is not the R_AHE(2ω) HFE")
        try lab.expectRefused(try lab.run(change(1) { $0.temperatureK = 31 }).id, saying: "was measured at 30 K, not 31")
        try lab.expectRefused(try lab.run(change(1) { $0.currentRmsA = 0.0021 }).id, saying: "A, not 0.0021")
        try lab.expectRefused(try lab.run(change(1) { $0.frequencyHz = 5 }).id, saying: "Hz, not 5")
        try lab.expectRefused(try lab.run(change(1) { $0.angleDeg = 120 }).id, saying: "is device 30deg, not 120°")
        try lab.expectRefused(try lab.run(change(1) { $0.device = "60deg" }).id, saying: "is device 30deg, not 60deg")
        try lab.expectRefused(try lab.run(change(1) { $0.source = "dst_nobody" }).id, saying: "not all in this Library")
        let warm = try lab.measure(120, factor: 1, salt: 9, temperature: "60")
        try lab.expectRefused(try lab.run(points + [warm]).id, saying: "not all measured and read alike but for the angle")

        // A kept answer somebody edited, and one under another id.
        let report = try lab.run(points)
        let file = lab.tools.folder.appending(path: "\(report.id).json")
        let honest = try String(contentsOf: file, encoding: .utf8)
        try honest.replacingOccurrences(of: report.report.state, with: "certain").write(to: file, atomically: true, encoding: .utf8)
        try lab.expectRefused(report.id, saying: "the tool gives another answer")
        try Data(honest.utf8).write(to: lab.tools.folder.appending(path: "sym-12345678.json"))
        try lab.expectRefused("sym-12345678", saying: "holds another one")
        // One that an older version kept, without what a result has today.
        try Data(#"{"id": "sym-87654321", "tool": "symmetry"}"#.utf8).write(to: lab.tools.folder.appending(path: "sym-87654321.json"))
        try lab.expectRefused("sym-87654321", saying: "another version of SpinLab")

        // The true one is stored, also when it cannot be judged.
        try lab.tools.keep(report.report)
        #expect(try lab.world.update(try lab.save([report.id])).toolResults?.first?.state == report.report.state)
    }
}
