import Foundation
import Testing
import Analyses
import AnalysisCommon
@testable import SpinLabApp
@testable import SpinLabCore

/// `tool <name> --sample`: from the name of a Sample to results, with no number copied by anybody. Synthetic loops as in
/// `AnalysisToolPublicationTests`.
@Suite("Analysis of a Sample", .rulesGlobalState)
struct AnalysisOfSamplesTests {
    typealias Lab = AnalysisToolPublicationTests.Lab

    func ask(_ lab: Lab, _ words: [String]) throws -> (answer: AnalysisOfSamples.Answer, exitCode: Int32) {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.toolResultsFolder = lab.tools.folder
        environment.progress = { _ in }
        let ran = try InboxAgentCommandLine.run(
            command: "tool", arguments: ["SpinLab", "--inbox-agent", "tool", "symmetry"] + words + ["--library", lab.world.e.root.path], environment: environment
        )
        return (try JSONDecoder().decode(AnalysisOfSamples.Answer.self, from: Data(try #require(ran.output).utf8)), ran.exitCode)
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
        #expect(answer.results.flatMap(\.harmonics) == [1, 1, 2, 2, 3, 3] && answer.results.map { $0.temperatureK?.rounded() } == [30, 60, 30, 60, 30, 60])
        // Each harmonic with its own rule for half a turn.
        #expect(answer.results.map { $0.summary.contains { $0.contains("数值相同") } } == [true, true, false, false, true, true])
        let third = try #require(answer.results.first { $0.harmonics == [3] && ($0.temperatureK ?? 99) < 40 })
        let report = try lab.tools.load(third.id).report
        #expect(report.state == "conclusion" && report.summary[0].hasPrefix("结论：2 重") && third.summary == report.summary && third.state == report.state && third.score == report.score, "\(report.summary)")
        // Every value with its Dataset and device; 180° is a second device of the direction 0°.
        #expect(Set(report.input.points.compactMap(\.source)) == Set((before + [other]).compactMap(\.source)))
        #expect(report.input.points.map(\.device) == ["0deg", "30deg", "60deg", "90deg", "120deg", "150deg", "180deg"])
        #expect(report.input.points.allSatisfy { $0.quantity == "R_AHE" && $0.harmonic == 3 && $0.method == "HFE" && $0.currentRmsA != nil && $0.temperatureK != nil })
        #expect(answer.results.contains { Set((try? lab.tools.load($0.id))?.report.input.points.compactMap(\.source) ?? []) == Set(warm.compactMap(\.source)) })
        // The only device at 90 K is in no result, and the answer says so for each harmonic.
        #expect(answer.leftOut.filter { $0.datasetID == alone.source }.map(\.reason) == Array(repeating: "fewer than 2 angles were measured with everything else the same", count: 3))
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
        let question = AnalysisOfSamples(tool: try #require(Analyses.all.first { $0.name == "symmetry" }), store: lab.tools, rootURL: lab.world.e.root, assets: lab.world.e.service)
        let named = try #require(try question.samples(named: lab.world.e.s.uidA).first)
        #expect(try question.samples(named: named.name.lowercased()).contains(named))
        for wrong in ["nobody", ""] { #expect(throws: AppError.self, "\(wrong)") { try question.samples(named: wrong) } }
        let (answer, exitCode) = try ask(lab, ["--sample", named.uid, "--harmonic", "3"])
        #expect(exitCode == 3 && answer.results.isEmpty && answer.leftOut.map(\.harmonic) == [3])
        #expect(throws: AppError.self) { try ask(lab, ["--sample", named.uid, "--harmonic", "4"]) }
        #expect(throws: AppError.self) { try ask(lab, ["--sample", named.uid, "--method", "best"]) }
    }
}
