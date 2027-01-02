import Foundation
import Testing
@testable import AnalysisSymmetry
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
        func measure(_ angle: Int, factor: Double, salt: Int, temperature: String = "30") throws -> SymmetryInput.Point {
            let csv = ScreeningRunTests.thirdScaled(T.csv(salt: salt, temperature: temperature), by: factor)
            let dataset = try world.add("\(angle)deg", csv, temperature: temperature)
            let sweeps = try ThreeOmegaReadOnlyAnalysis.run(selection: .init(datasetIDs: [dataset]), rootURL: world.e.root, service: world.e.service).sweeps
            let value = try #require(sweeps.first { $0.harmonic == 3 }?.raheHFEOhm)
            return .init(angleDeg: Double(angle), value: value, source: dataset)
        }

        /// What `tool symmetry` does.
        func run(_ points: [SymmetryInput.Point], halfTurn: SymmetryInput.HalfTurn? = .same) throws -> SymmetryReport {
            let report = try SymmetryTool.run(.init(points: points, halfTurn: halfTurn))
            try tools.keep(report)
            return report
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
        #expect(report.state == .conclusion && report.fold == 2, "\(report.summary)")
        let result = try lab.save([report.id])
        let update = try lab.world.update(result)
        let kept = try #require(update.toolResults?.first)
        #expect(update.toolResults?.count == 1 && kept.id == report.id && kept.summary == report.summary && kept.state == "conclusion")
        #expect(kept.sampleUID == lab.world.e.s.uidA && kept.harmonic == 3 && kept.method == "HFE" && kept.temperatureK == 30)
        #expect(kept.points.map(\.dataset) == report.input.points.map { .init(id: $0.source ?? "", revision: 1) })
        #expect(kept.points.first?.device == "0deg" && kept.points.allSatisfy { $0.error == nil })
        #expect(kept.notes.contains { $0.contains("1 个值没有用") && $0.contains(again.source ?? "-") }, "\(kept.notes)")
        // The loops of this test have the same value by both methods.
        #expect(kept.notes.contains("3ω WA 的值和这里的相同"), "\(kept.notes)")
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
        func change(_ index: Int, _ edit: (inout SymmetryInput.Point) -> Void) -> [SymmetryInput.Point] {
            var points = points
            edit(&points[index])
            return points
        }

        try lab.expectRefused("sym-00000000", saying: "There is no tool result")
        try lab.expectRefused(try lab.run(change(1) { $0.source = nil }).id, saying: "names no Dataset")
        try lab.expectRefused(try lab.run(change(1) { $0.value *= 1.01 }).id, saying: "its values are not the R_AHE")
        try lab.expectRefused(try lab.run(change(1) { $0.angleDeg = 120 }).id, saying: "is device 30deg, not 120°")
        try lab.expectRefused(try lab.run(change(1) { $0.device = "60deg" }).id, saying: "is device 30deg, not 60deg")
        // 3ω is the same after half a turn: a result that says nothing about it, or something else, is not SpinLab's.
        try lab.expectRefused(try lab.run(points, halfTurn: nil).id, saying: "calculated without saying so")
        try lab.expectRefused(try lab.run(points, halfTurn: .opposite).id, saying: "calculated with opposite")
        try lab.expectRefused(try lab.run(change(1) { $0.source = "dst_nobody" }).id, saying: "not all in this Library")
        let warm = try lab.measure(120, factor: 1, salt: 9, temperature: "60")
        try lab.expectRefused(try lab.run(points + [warm]).id, saying: "one temperature, current and frequency")

        // A kept answer somebody edited, and one under another id.
        let report = try lab.run(points)
        var edited = report
        edited.summary = ["3 重对称"]
        try lab.tools.keep(edited)
        try lab.expectRefused(report.id, saying: "the tool gives another answer")
        try AnalysisToolResults.encode(report).write(to: lab.tools.folder.appending(path: "sym-12345678.json"))
        try lab.expectRefused("sym-12345678", saying: "holds another one")
        // One that an older version kept, without what a result has today.
        try Data(#"{"id": "sym-87654321", "tool": "symmetry"}"#.utf8).write(to: lab.tools.folder.appending(path: "sym-87654321.json"))
        try lab.expectRefused("sym-87654321", saying: "another version of SpinLab")

        // The true one is stored, also when it cannot be judged.
        try lab.tools.keep(report)
        #expect(try lab.world.update(try lab.save([report.id])).toolResults?.first?.state == report.state.rawValue)
    }
}
