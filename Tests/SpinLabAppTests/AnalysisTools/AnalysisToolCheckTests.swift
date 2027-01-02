import Foundation
import Testing
@testable import AnalysisSymmetry
@testable import SpinLabApp
@testable import SpinLabCore

/// Publishing knows no tool: a tool that is not in SpinLab brings its own check and its results are stored by the same way, and what
/// publishing promises about every result does not depend on the check being right.
@Suite("Analysis tools: every tool brings its own check", .rulesGlobalState)
struct AnalysisToolCheckTests {
    typealias Lab = AnalysisToolPublicationTests.Lab

    /// A stand-in for the next tool: the difference between two devices.
    struct DifferenceReport: AnalysisToolReport {
        var id = "dif-00000001"
        var first: SymmetryInput.Point
        var second: SymmetryInput.Point
        var difference: Double
    }

    struct DifferenceCheck: AnalysisToolCheck {
        let tool = "difference"
        let idPrefix = "dif"
        /// A mistake in a check, made on purpose.
        var mistake: (inout ResearchToolResult) -> Void = { _ in }

        func calculatedAgain(_ kept: DifferenceReport) throws -> DifferenceReport {
            guard kept.first.angleDeg != kept.second.angleDeg else { throw AppError.validation("one device has no difference") }
            return .init(id: kept.id, first: kept.first, second: kept.second, difference: kept.second.value - kept.first.value)
        }

        func checked(_ report: DifferenceReport, in library: AnalysisToolLibrary) throws -> ResearchToolResult {
            let points = [report.first, report.second]
            let uid = try library.sample(of: points.compactMap(\.source))
            guard report.first.value < 1 else { throw AnalysisToolRefusal("its first value is not in the Library") }
            var result = ResearchToolResult(
                id: report.id, tool: tool, toolVersion: 1, sampleUID: uid, sample: nil, quantity: "R_AHE", harmonic: 3, method: "HFE", unit: "Ω",
                temperatureK: 30, currentRmsA: 0.002, frequencyHz: nil, state: "conclusion", summary: ["差 \(report.difference) Ω"],
                points: points.map { .init(angleDeg: $0.angleDeg, value: $0.value, error: nil, device: "a", dataset: .init(id: $0.source ?? "", revision: 1)) }, notes: []
            )
            mistake(&result)
            return result
        }
    }

    func publication(_ lab: Lab, _ check: DifferenceCheck = .init()) -> AnalysisToolPublication {
        .init(store: lab.tools, library: .init(rootURL: lab.world.e.root, assets: lab.world.e.service), checks: [SymmetryCheck(), check])
    }

    @Test("A second tool is kept, calculated again and published by the same way, beside the first")
    func another() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let points = try [1, 1.5, 0.7].enumerated().map { try lab.measure($0 * 30, factor: $1, salt: $0) }
        let report = DifferenceReport(first: points[0], second: points[1], difference: points[1].value - points[0].value)
        try lab.tools.keep(report)
        let symmetry = try lab.run(points)
        let found = try publication(lab).results([report.id, symmetry.id])
        #expect(found.problems.isEmpty && found.results.map(\.tool) == ["difference", "symmetry"], "\(found.problems)")
        #expect(found.results.first?.sampleUID == lab.world.e.s.uidA)
        // Without its check in the list, SpinLab does not take the id, and says which it takes.
        let unknown = try AnalysisToolPublication(store: lab.tools, library: .init(rootURL: lab.world.e.root, assets: lab.world.e.service)).results([report.id])
        #expect(unknown.results.isEmpty && unknown.problems.first?.contains("ids start with sym-") == true, "\(unknown.problems)")
    }

    @Test("What is the same for every tool is checked whatever the tool's own check does")
    func guards() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let points = try [1, 1.5].enumerated().map { try lab.measure($0 * 30, factor: $1, salt: $0) }
        let report = DifferenceReport(first: points[0], second: points[1], difference: points[1].value - points[0].value)
        func expectRefused(_ report: DifferenceReport, _ check: DifferenceCheck = .init(), saying text: String) throws {
            try lab.tools.keep(report)
            let found = try publication(lab, check).results([report.id])
            #expect(found.results.isEmpty && found.problems.contains { $0.contains(text) }, "\(text): \(found.problems)")
        }
        var edited = report
        edited.difference *= 2
        try expectRefused(edited, saying: "the tool gives another answer")
        var alone = report
        alone.second = alone.first
        try expectRefused(alone, saying: "one device has no difference")
        var large = report
        large.first.value = 2
        large.difference = large.second.value - 2
        try expectRefused(large, saying: "its first value is not in the Library")
        try expectRefused(report, .init { $0.points = [] }, saying: "gave the result of something else")
        try expectRefused(report, .init { $0.id = "dif-00000002" }, saying: "gave the result of something else")
        try expectRefused(report, .init { $0.tool = "symmetry" }, saying: "gave the result of something else")
        try expectRefused(report, .init { $0.points[1].dataset.revision = 2 }, saying: "at the revision it was read from")
        try expectRefused(report, .init { $0.points[1].dataset.id = "dst_nobody" }, saying: "is not in this Library")
        try expectRefused(report, .init { $0.sampleUID = lab.world.e.s.uidB }, saying: "is not in this Library under Sample")
        let gone = try publication(lab).results(["dif-99999999"])
        #expect(gone.problems.contains { $0.contains("There is no tool result") }, "\(gone.problems)")
    }

    @Test("The tools in SpinLab have names and ids of their own")
    func registered() {
        let checks = AnalysisToolPublication.checks
        #expect(Set(checks.map(\.tool)).count == checks.count && Set(checks.map(\.idPrefix)).count == checks.count)
    }
}
