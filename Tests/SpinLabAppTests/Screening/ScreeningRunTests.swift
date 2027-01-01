import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// `analyze screen` on a stored Library (#1113): the real question, the saved run and its id. Synthetic data only; the loops are
/// those of `ThreeOmegaReadOnlyAnalysisTests` (1ω 3 Ω, 2ω 1 mΩ, 3ω 2 mΩ).
@Suite("Screening run", .rulesGlobalState)
struct ScreeningRunTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias T = ThreeOmegaReadOnlyAnalysisTests
    let t = ThreeOmegaReadOnlyAnalysisTests()
    static let question = "flat(1w) and (varies(2w) or varies(3w))"

    /// The same file with the 3ω loop `factor` times as high.
    static func thirdScaled(_ csv: Data, by factor: Double) -> Data {
        ThreeOmegaAnalysisFactsTests.edit(csv, set: ["sr830_10_x_v": { T.loop($0, 6e-6, -2e-6) * factor }])
    }

    func cli(_ words: [String], _ e: P2a.Env, runs: URL) throws -> (output: String?, exitCode: Int32) {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.screeningFolder = runs
        return try InboxAgentCommandLine.run(
            command: "analyze", arguments: ["SpinLab", "--inbox-agent", "analyze", "screen"] + words + ["--library", e.root.path], environment: environment
        )
    }

    func decode<Value: Decodable>(_ type: Value.Type, _ text: String?) throws -> Value {
        try JSONDecoder().decode(type, from: Data(try #require(text).utf8))
    }

    @Test("1ω the same and 3ω not is found with its numbers and figures; a Sample without 2ω is not called a no; the Library is untouched")
    func realQuestion() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let runs = FileManager.default.temporaryDirectory.appending(path: "screen-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: runs) }
        _ = try t.add(e, device: "0deg", csv: T.csv())
        _ = try t.add(e, device: "0deg", csv: T.csv(salt: 1))
        _ = try t.add(e, device: "30deg", csv: Self.thirdScaled(T.csv(salt: 2), by: 0.5))
        // Sample B: 1ω and 3ω only, the same at both angles.
        for (salt, device) in [(3, "0deg"), (4, "30deg")] {
            _ = try t.add(e, device: device, csv: T.csv(instruments: ["8", "10"], salt: salt), sampleUID: e.s.uidB)
        }
        let before = try t.snapshot(e.root)

        let ran = try cli(["--where", Self.question], e, runs: runs)
        #expect(ran.exitCode == 0)
        let list = try decode(ScreeningSummary.self, ran.output)
        let (run, listPage) = (try #require(list.run), try #require(list.page))
        #expect(list.counts == ["samples": 2, "matches": 1, "cannotJudge": 1, "nonMatches": 0], "\(list)")
        let match = try #require(list.matches.first)
        #expect(match.sampleUID == e.s.uidA && match.angles == 2 && match.anglesRepeated == 1)
        let at = try #require(match.conditions.first)
        #expect(at.ohmByAngle == ["0°: 1ω 3 / 3, 2ω 0.001 / 0.001, 3ω 0.002 / 0.002", "30°: 1ω 3, 2ω 0.001, 3ω 0.001"], "\(at.ohmByAngle)")
        #expect(at.findings.map { $0.components(separatedBy: ":")[1].hasPrefix(" yes") } == [true, false, true], "\(at.findings)")
        #expect(at.findings.last?.contains("3ω differs by 50.0%") == true)
        #expect(at.figures.count == 3 && at.figures.allSatisfy { FileManager.default.fileExists(atPath: $0) })
        #expect(list.cannotJudge.first?.sampleUID == e.s.uidB && list.cannotJudge.first?.because.joined().contains("2ω is not recorded") == true)
        let page = try String(contentsOfFile: listPage, encoding: .utf8)
        #expect(page.contains(run) && page.contains("Cannot be judged (1)") && page.contains("<img src=\"figures/"))

        // Only matching groups start expanded, with counterexamples still signposted.
        var report = try ScreeningStore(folder: runs).load(run)
        var other = try #require(report.matches.first?.groups.first)
        other.figures = []
        other.verdict = .cannotJudge
        other.temperatureK = 781
        report.matches[0].groups.append(other)
        other.verdict = .no
        other.temperatureK = 782
        report.matches[0].groups.append(other)
        let sections = ScreeningPage.html(report).components(separatedBy: "<details><summary>Measurement records (2)")
        try #require(sections.count == 2)
        #expect(sections[0].contains("<img src="))
        #expect(sections[0].contains("782 K"))
        #expect(!sections[0].contains("781 K"))
        #expect(sections[1].contains("781 K") && sections[1].contains("782 K"))

        // Asked again: the same id, and nothing new saved.
        #expect(try decode(ScreeningSummary.self, cli(["--where", Self.question], e, runs: runs).output).run == run)
        let same = try cli(["--run", run], e, runs: runs)
        #expect(same.exitCode == 0)
        let repeated = try decode(ScreeningRepeat.self, same.output)
        #expect(repeated.state == "same" && repeated.now == run && repeated.changes.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: runs.path) == [run])
        #expect(try t.snapshot(e.root) == before)

        // New data: Sample B now differs at 60°. The old run says so, and a list nobody ran has no run.
        let added = try t.add(e, device: "60deg", csv: Self.thirdScaled(T.csv(instruments: ["8", "10"], salt: 5), by: 2), sampleUID: e.s.uidB)
        let changed = try cli(["--run", run], e, runs: runs)
        let difference = try decode(ScreeningRepeat.self, changed.output)
        #expect(changed.exitCode == 1 && difference.state == "changed" && difference.now != run && difference.datasetsAdded == [added.dataset])
        #expect(difference.changes.map(\.sampleUID) == [e.s.uidB] && difference.changes.first?.was == "cannotJudge" && difference.changes.first?.now == "yes")
        #expect(throws: (any Error).self) { try cli(["--run", "screen-000000000000"], e, runs: runs) }
        #expect(throws: (any Error).self) { try cli(["--run", "../\(run)"], e, runs: runs) }
    }

    @Test("A file that cannot be read keeps its Sample from being a no; the words are checked before anything runs")
    func unreadAndRefused() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let runs = FileManager.default.temporaryDirectory.appending(path: "screen-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: runs) }
        _ = try t.add(e, device: "0deg", csv: T.csv())
        _ = try t.add(e, device: "30deg", csv: T.csv(salt: 1))
        #expect(try decode(ScreeningSummary.self, cli(["--where", "varies(3w)"], e, runs: runs).output).nonMatches.count == 1)
        _ = try t.add(e, device: "60deg", csv: T.csv(harmonics: ["1", "3", "3"], salt: 2))
        let partial = try cli(["--where", "varies(3w)", "--sample", e.s.uidA], e, runs: runs)
        let list = try decode(ScreeningSummary.self, partial.output)
        let run = try #require(list.run)
        #expect(partial.exitCode == 1 && list.state == "partial" && list.nonMatches.isEmpty)
        #expect(list.cannotJudge.first?.because.contains { $0.contains("could not be read") } == true)
        for words in [[], ["--where", "sin4(3w)"], ["--where", "varies(3w)", "--run", run], ["--run", run, "--sample", e.s.uidA]] {
            #expect(throws: (any Error).self, "\(words)") { try cli(words, e, runs: runs) }
        }
    }
}
