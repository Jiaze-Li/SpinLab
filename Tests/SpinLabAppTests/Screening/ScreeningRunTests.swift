import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain
@testable import SpinLabScreening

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

    /// The whole list, which the command writes to `--out`, beside the page it prints.
    func whole(_ words: [String], _ e: P2a.Env, runs: URL) throws -> (list: ScreeningSummary, digest: ScreeningDigest, exitCode: Int32) {
        let file = FileManager.default.temporaryDirectory.appending(path: "screen-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let ran = try cli(words + ["--out", file.path], e, runs: runs)
        return (try JSONDecoder().decode(ScreeningSummary.self, from: Data(contentsOf: file)), try decode(ScreeningDigest.self, ran.output), ran.exitCode)
    }

    func decode<Value: Decodable>(_ type: Value.Type, _ text: String?) throws -> Value {
        try JSONDecoder().decode(type, from: Data(try #require(text).utf8))
    }

    @Test("A screening that ends in an error leaves no answer of an earlier run at --out")
    func noEarlierAnswer() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let file = FileManager.default.temporaryDirectory.appending(path: "screen-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("{}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try cli(["--where", "no such condition", "--out", file.path], e, runs: file.deletingPathExtension()) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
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

        let (list, digest, exitCode) = try whole(["--where", Self.question], e, runs: runs)
        #expect(exitCode == 0)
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
        // What is printed: one line for the match with the numbers that decided, and the reason the other one has.
        #expect(digest.run == run && digest.page == listPage && digest.counts == list.counts && digest.nearTheLimit == nil && digest.buckets == nil)
        #expect(digest.matches.count == 1 && digest.matches[0].hasPrefix("\(match.sample)") && digest.matches[0].contains("2 angles, 1 repeated | 1 condition | 30 K"), "\(digest.matches)")
        #expect(digest.matches[0].contains("3ω differs by 50.0%") && !digest.matches[0].contains("2ω differs"), "\(digest.matches)")
        #expect(digest.cannotJudge == [.init(because: "2ω is not recorded", samples: [list.cannotJudge[0].sample])], "\(digest.cannotJudge)")
        // One Sample of the saved run, whatever its answer; nothing is screened again and nothing new is saved.
        let detail = try decode(ScreeningDetail.self, cli(["--run", run, "--detail", match.sample, "--temperature", "30"], e, runs: runs).output)
        #expect(detail.run == run && detail.samples.map(\.sampleUID) == [e.s.uidA] && detail.samples[0].conditions.map(\.ohmByAngle) == [at.ohmByAngle])
        let other1 = try decode(ScreeningDetail.self, cli(["--run", run, "--detail", e.s.uidB], e, runs: runs).output)
        #expect(other1.samples.map(\.verdict) == ["cannotJudge"] && other1.samples[0].conditions.first?.verdict == "cannotJudge" && other1.samples[0].conditions.first?.ohmByAngle.count == 2)
        #expect(try decode(ScreeningDetail.self, cli(["--run", run, "--detail", e.s.uidA, "--temperature", "70"], e, runs: runs).output).samples[0].conditions.isEmpty)
        for words in [["--run", run, "--detail", "PN999"], ["--run", run, "--detail", e.s.uidA, "--temperature", "warm"], ["--where", "varies(3w)", "--detail", e.s.uidA],
                      ["--run", run, "--temperature", "30"]] {
            #expect(throws: (any Error).self, "\(words)") { try cli(words, e, runs: runs) }
        }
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
        #expect(try decode(ScreeningDigest.self, cli(["--where", Self.question], e, runs: runs).output).run == run)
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
        #expect(try decode(ScreeningDigest.self, cli(["--where", "varies(3w)"], e, runs: runs).output).counts["nonMatches"] == 1)
        _ = try t.add(e, device: "60deg", csv: T.csv(harmonics: ["1", "3", "3"], salt: 2))
        let partial = try whole(["--where", "varies(3w)", "--sample", e.s.uidA], e, runs: runs)
        let list = partial.list
        #expect(partial.digest.cannotJudge.map(\.because) == ["a measurement could not be read"])
        let run = try #require(list.run)
        #expect(partial.exitCode == 1 && list.state == "partial" && list.nonMatches.isEmpty)
        #expect(list.cannotJudge.first?.because.contains { $0.contains("could not be read") } == true)
        for words in [[], ["--where", "sin4(3w)"], ["--where", "varies(3w)", "--run", run], ["--run", run, "--sample", e.s.uidA]] {
            #expect(throws: (any Error).self, "\(words)") { try cli(words, e, runs: runs) }
        }
    }

    @Test("The printed page stays short: every match is one line, near misses are named, and Samples with one reason stand together")
    func digestOfManySamples() {
        func sample(_ n: Int, _ verdict: ScreeningVerdict, score: Double?, because: String) -> ScreeningSampleResult {
            let finding = ScreeningFinding(condition: "c", verdict: verdict, because: because, score: score, bucket: score == nil ? .needsRemeasurement : .evaluable)
            let groups = [30.0, 70].map { ScreeningSampleResult.Group(temperatureK: $0, currentRmsA: 0.002, frequencyHz: 317.3, verdict: verdict, findings: [finding], values: []) }
            return .init(sampleUID: "smp_\(n)", sample: "PN\(n)", batchID: "PN", substrate: "STO", verdict: verdict, because: ["30 K, 2 mA, 317.3 Hz: \(because)"],
                         angles: 3, anglesRepeated: 0, groups: groups, score: score, bucket: finding.bucket)
        }
        let yes = (0..<48).map { sample($0, .yes, score: 99 - Double($0), because: "score \(99 - $0)") }
        let no = (48..<60).map { sample($0, .no, score: 97 - Double($0), because: "score \(97 - $0)") }
        let open = (60..<90).map { sample($0, .cannotJudge, score: nil, because: $0 < 70 ? "1ω control was not recorded" : "reason \($0)") }
        let report = ScreeningReport(id: "screen-1", question: "q", conditions: ["c"], askedSamples: [], comparedWithin: "", state: "done", counts: ["samples": 90],
                                         datasets: [:], matches: yes, cannotJudge: open, nonMatches: no, notes: [])
        let digest = ScreeningDigest(report, page: nil, more: "")
        #expect(digest.run == nil && digest.matches.count == 48 && digest.matches[0] == "PN0 (STO) | score 99.0 | 3 angles, 0 repeated | 2 conditions | 30 K, 2 mA, 317.3 Hz: score 99")
        #expect(digest.nearTheLimit == .init(justIn: ["PN47: 52.0", "PN46: 53.0", "PN45: 54.0"], justOut: ["PN48: 49.0", "PN49: 48.0", "PN50: 47.0"]), "\(String(describing: digest.nearTheLimit))")
        #expect(digest.buckets == ["evaluable": 60, "needsRemeasurement": 30])
        #expect(digest.cannotJudge.count == 13 && digest.cannotJudge.last?.because == "other reasons" && digest.cannotJudge.map(\.samples.count).max() == 10)
        #expect(digest.cannotJudge.flatMap(\.samples).sorted() == open.map(\.sample).sorted(), "no Sample is lost")
    }
}
