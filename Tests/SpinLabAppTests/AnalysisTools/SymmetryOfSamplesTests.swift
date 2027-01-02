import Foundation
import Testing
@testable import AnalysisSymmetry
@testable import SpinLabApp
@testable import SpinLabCore

/// `tool symmetry --sample`: from the name of a Sample to results, with no number copied by anybody. Synthetic loops as in
/// `AnalysisToolPublicationTests`.
@Suite("Symmetry of a Sample", .rulesGlobalState)
struct SymmetryOfSamplesTests {
    typealias Lab = AnalysisToolPublicationTests.Lab

    func ask(_ lab: Lab, _ words: [String]) throws -> (answer: SymmetryOfSamples.Answer, exitCode: Int32) {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.toolResultsFolder = lab.tools.folder
        environment.progress = { _ in }
        let ran = try InboxAgentCommandLine.run(
            command: "tool", arguments: ["SpinLab", "--inbox-agent", "tool", "symmetry"] + words + ["--library", lab.world.e.root.path], environment: environment
        )
        return (try JSONDecoder().decode(SymmetryOfSamples.Answer.self, from: Data(try #require(ran.output).utf8)), ran.exitCode)
    }

    @Test("A Sample gives one result for each temperature and harmonic, each with its own rule, and it can be published as it is")
    func fromTheLibrary() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let before = try (0..<6).map { try lab.measure($0 * 30, factor: 1 + 0.5 * cos(2 * Double($0) * .pi / 6), salt: $0) }
        let other = try lab.measure(180, factor: 1.5, salt: 20)
        let warm = try [(0, 1.0), (30, 1.2)].enumerated().map { try lab.measure($1.0, factor: $1.1, salt: 30 + $0, temperature: "60") }
        let alone = try lab.measure(0, factor: 1, salt: 40, temperature: "90")
        let unchanged = try ThreeOmegaReadOnlyAnalysisTests().snapshot(lab.world.e.root)

        let uid = lab.world.e.s.uidA
        let (answer, exitCode) = try ask(lab, ["--sample", uid])
        #expect(exitCode == 0 && answer.samples.map(\.uid) == [uid])
        #expect(answer.results.map(\.harmonic) == [1, 1, 2, 2, 3, 3] && answer.results.map { $0.temperatureK.rounded() } == [30, 60, 30, 60, 30, 60])
        #expect(answer.results.map(\.halfTurn) == ["same", "same", "opposite", "opposite", "same", "same"])
        let third = try #require(answer.results.first { $0.harmonic == 3 && $0.temperatureK < 40 })
        let report: SymmetryReport = try lab.tools.load(third.id)
        #expect(report.state == .conclusion && report.fold == 2 && third.summary == report.summary && third.state == "conclusion", "\(report.summary)")
        // Every value with its Dataset and device; 180° is a second device of the direction 0°.
        #expect(Set(report.input.points.compactMap(\.source)) == Set((before + [other]).compactMap(\.source)))
        #expect(report.input.points.map(\.device) == ["0deg", "30deg", "60deg", "90deg", "120deg", "150deg", "180deg"])
        #expect(report.angles == 6 && report.opposites?.map(\.agree) == [true] && report.devices?.single == [30, 60, 90, 120, 150])
        #expect(answer.results.contains { Set((try? lab.tools.load($0.id) as SymmetryReport)?.input.points.compactMap(\.source) ?? []) == Set(warm.compactMap(\.source)) })
        // The only device at 90 K is in no result, and the answer says so for each harmonic.
        #expect(answer.leftOut.filter { $0.datasetID == alone.source }.map(\.reason) == Array(repeating: "the only direction measured under this condition", count: 3))
        #expect(try ThreeOmegaReadOnlyAnalysisTests().snapshot(lab.world.e.root) == unchanged)

        // What it gives can go into a research update, each harmonic, also when nothing can be judged.
        let ids = answer.results.map(\.id)
        let stored = try lab.world.update(try lab.save(ids))
        #expect(stored.toolResults?.map(\.id) == ids && stored.toolResults?.map(\.harmonic) == [1, 1, 2, 2, 3, 3])
        #expect(stored.toolResults?.contains { $0.state == "cannotJudge" } == true)

        // Of a topic: its Samples, by the same way.
        let topic = try ask(lab, ["--topic", stored.topicID, "--harmonic", "3", "--temperature", "30"]).answer
        #expect(topic.results.map(\.id) == [third.id] && topic.samples.map(\.uid) == [uid])
    }

    @Test("A name finds its Samples; what cannot be found or has nothing to analyse is said")
    func names() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        _ = try lab.measure(0, factor: 1, salt: 1)
        let question = SymmetryOfSamples(store: lab.tools, rootURL: lab.world.e.root, assets: lab.world.e.service)
        let named = try #require(try question.samples(named: lab.world.e.s.uidA).first)
        #expect(try question.samples(named: named.name.lowercased()).contains(named))
        for wrong in ["nobody", ""] { #expect(throws: AppError.self, "\(wrong)") { try question.samples(named: wrong) } }
        let (answer, exitCode) = try ask(lab, ["--sample", named.uid, "--harmonic", "3"])
        #expect(exitCode == 3 && answer.results.isEmpty && answer.leftOut.map(\.harmonic) == [3])
        #expect(throws: AppError.self) { try ask(lab, ["--sample", named.uid, "--harmonic", "4"]) }
        #expect(throws: AppError.self) { try ask(lab, ["--sample", named.uid, "--method", "best"]) }
    }
}
