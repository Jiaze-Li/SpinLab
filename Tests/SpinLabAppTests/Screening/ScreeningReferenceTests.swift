import CryptoKit
import Foundation
import Testing
@testable import SpinLabApp

/// The answers of the screening engine over made-up Samples, compared word for word with those of v7.91.1 (#1167): every
/// condition, its limits from both sides, every reason for a "cannot judge", the order, the scores and a saved run.
///
/// A difference means that the same data get another answer, or another text, than before. That is a change of the results, never
/// a side effect of moving code. When it is intended, the new text is in the file the failure names.
@Suite("Screening: answers as before")
struct ScreeningReferenceTests {
    static let questions = [
        "flat(1w)", "flat(1w, 5%, WA)", "flat(3w, 200%)", "varies(1w)", "varies(2w)", "varies(3w)", "varies(3w, 30%, WA)",
        "above(1w, 3)", "above(3w, 1, WA)", "below(1w, 3)", "below(2ω, 0.5)",
        "higheronly(2w, 3w)", "higheronly(3w)", "higheronly(3w, 40%, 5%, 10)", "higheronly(3w, 30%, 10%, 200)",
        "scorehigher(2w, 3w)", "scorehigher(3w, bottleneck, 80)", "scorehigher(2w) or scorehigher(3w)",
        "flat(1w) and (varies(2w) or varies(3w))", "not varies(3w)", "not higheronly(2w, 3w) and above(1w, 1)",
        "higheronly(3w) and scorehigher(3w, bottleneck, 60)", "(flat(1w) or below(1w, 0.5)) and not (varies(2w) or varies(3w, 50%))",
    ]
    static let refused = [
        "", "sin4(3w)", "flat", "flat(1w", "flat(1w) varies(3w)", "flat()", "flat(4w)", "flat(1w, 10)", "varies(3w, 0%)", "varies(3w, 201%)", "flat(1w, 1%, 2%)",
        "above(1w)", "above(1w, -1)", "flat(1w) and", "flat(1w,)", "(flat(1w)", "higheronly(1w)", "higheronly(30%)", "higheronly(3w, 30%)", "higheronly(3w, 10%, 30%, 8)",
        "higheronly(3w, 30%, 10%, x)", "scorehigher(1w)", "scorehigher(2w, 2w)", "scorehigher(2w, unknown)", "scorehigher(2w, bottleneck, 120)", "scorehigher(2w, bottleneck, 0)",
    ]

    // MARK: Made-up data

    /// One sweep as the source hands it over: an HFE and a WA value, and the loop behind them.
    struct Sweep {
        var n: Int, angle: Double?, hfe: Double?, wa: Double?, error: Double?, noise: Double?, even: Double?, quantity = "R_AHE"
    }

    /// Signal-to-noise about 100 and an error of 1 % unless said. The noise depends on the angle: two loops of exactly the same
    /// quality leave the order to chance.
    static func sweep(
        _ n: Int, _ angle: Double?, _ hfe: Double?, wa: Double?? = .none, error: Double?? = .none, noise: Double?? = .none, even: Double? = 0, quantity: String = "R_AHE"
    ) -> Sweep {
        let wa: Double? = wa ?? (hfe ?? 1), size = abs(wa ?? hfe ?? 1)
        return Sweep(n: n, angle: angle, hfe: hfe, wa: wa, error: error ?? abs(hfe ?? 1) / 100, noise: noise ?? size / (100 + (angle ?? 0) / 10), even: even, quantity: quantity)
    }

    static func group(_ sweeps: [Sweep], _ kelvin: Double = 50, current: Double = 1e-3, hertz: Double? = 317.3) -> ScreeningGroup {
        var values: [ScreeningValue] = [], loops: [ScreeningLoop] = []
        for (at, sweep) in sweeps.enumerated() {
            let device = sweep.angle.map { String(format: "%gdeg", $0) } ?? "device1", dataset = String(format: "ds-%g-%02d", kelvin, at)
            func add(_ method: String, _ value: Double?) {
                values.append(.init(quantity: sweep.quantity, harmonic: sweep.n, method: method, device: device, angleDeg: sweep.angle, value: value,
                                    absent: value == nil ? "the loop is still open" : nil, unit: "ohm", datasetID: dataset, datasetRevision: 1))
            }
            add("HFE", sweep.hfe)
            add("WA", sweep.wa)
            guard let wa = sweep.wa else { continue }
            loops.append(.init(harmonic: sweep.n, device: device, angleDeg: sweep.angle, waOhm: wa,
                               quality: .init(hfe: sweep.hfe, hfeError: sweep.error, noise: sweep.noise, even: sweep.even), datasetID: dataset, datasetRevision: 1))
        }
        return ScreeningGroup(temperatureK: kelvin, currentRmsA: current, frequencyHz: hertz, values: values, loops: loops)
    }

    static func sample(_ name: String, _ groups: [ScreeningGroup], unread: [String] = []) -> ScreeningEngine.Sample {
        .init(uid: "smp-\(name)", name: name, batchID: "B", substrate: "STO(111)", groups: groups, unread: unread)
    }

    /// One Sample for each limit and special case, by name.
    static var cases: [ScreeningEngine.Sample] {
        let s = { (n: Int, angle: Double?, hfe: Double?) in sweep(n, angle, hfe) }
        let one = [s(1, 0, 3), s(1, 30, 3.05)]
        let three = [s(1, 0, 3), s(1, 30, 3.05), s(1, 60, 2.95)]
        let yes = [s(3, 0, 2), s(3, 30, 1)]
        func pair(_ n: Int, _ first: Double, _ second: Double) -> [Sweep] { [s(n, 0, first), s(n, 30, second)] }
        var all: [ScreeningEngine.Sample] = []
        func add(_ name: String, _ sweeps: [Sweep]...) { all.append(sample(name, sweeps.enumerated().map { group($1, 50 + 20 * Double($0)) })) }

        // The difference and its limits.
        add("3w half", one + yes)
        add("2w changes sign", one + pair(2, 2, -1))
        add("2w and 3w", one + pair(2, 0.4, 0.1) + yes)
        add("2w same, 3w half", one + pair(2, 0.4, 0.401) + yes)
        for (name, low) in [("at 30", 1.4), ("below 30", 1.401), ("above 30", 1.399), ("at 50", 1.0), ("at 40", 1.2), ("same", 1.99)] { add("3w \(name)", one + pair(3, 2, low)) }
        for (name, low) in [("at 10", 2.7), ("above 10", 2.69), ("below 10", 2.71), ("at 5", 2.85), ("at 12", 2.64), ("half", 1.5)] { add("1w \(name)", pair(1, 3, low) + yes) }
        add("negative", pair(1, -3, -3.05) + pair(3, -2, -1))
        add("zero 3w", one + pair(3, 0, 0))
        add("zero 1w", pair(1, 0, 0) + yes)
        add("zero at one angle", one + pair(3, 2, 0))
        // The two methods disagree.
        add("3w only by HFE", one + [s(3, 0, 2), sweep(3, 30, 1, wa: 1.8)])
        add("3w only by WA", one + [s(3, 0, 2), sweep(3, 30, 1.9, wa: 1)])
        add("1w only by WA", [s(1, 0, 3), sweep(1, 30, 3, wa: 2)] + yes)
        // The quality of the loops.
        for (name, ratio) in [("8", 8.0), ("7.99", 7.99), ("10", 10), ("5", 5), ("1", 1)] {
            add("signal-to-noise \(name)", one + [sweep(3, 0, 2, noise: 2 / ratio), sweep(3, 30, 1, noise: 1.02 / ratio)])
        }
        add("noise unknown", one + [sweep(3, 0, 2, noise: .some(nil)), sweep(3, 30, 1, noise: .some(nil))])
        add("no noise", one + [sweep(3, 0, 2, noise: 0)])
        add("weak angle is small", one + [s(3, 0, 2), sweep(3, 30, 0.1, noise: 0.05)])
        add("weak angle is large", one + [s(3, 0, 2), sweep(3, 30, 4, wa: 1, noise: 0.5)])
        add("one loop open", three + [s(3, 0, 2), s(3, 30, 1.9), s(3, 60, nil)])
        add("one of two open", one + [s(3, 0, 2), sweep(3, 30, nil, wa: 1.5)])
        add("every loop open", one + [sweep(3, 0, nil, wa: 2), sweep(3, 30, nil, wa: 1)])
        add("1w open", [sweep(1, 0, nil, wa: 3), sweep(1, 30, nil, wa: 3.05)] + yes)
        for (name, even) in [("below", 1.99), ("at", 2.0), ("above", 2.01)] { add("even part \(name)", three + [s(3, 0, 2), s(3, 30, 1.98), sweep(3, 60, 1, even: even)]) }
        add("even part unknown", one + [sweep(3, 0, 2, even: nil), sweep(3, 30, 1, even: nil)])
        for (name, error) in [("0.9", 1 / 0.9), ("1", 1.0), ("1.1", 1 / 1.1), ("2.9", 1 / 2.9), ("3.1", 1 / 3.1)] {
            add("\(name) errors", one + [sweep(3, 0, 2, error: error), sweep(3, 30, 1, error: 0)])
        }
        add("error unknown", one + [sweep(3, 0, 2, error: .some(nil)), sweep(3, 30, 1, error: .some(nil))])
        // Scale and sign of 1w.
        for (name, high) in [("2.79", 2.79), ("2.8", 2.8), ("3.1", 3.1), ("3.4", 3.4), ("3.41", 3.41)] {
            add("scale \(name)", [s(1, 0, 1), s(1, 30, 1), s(1, 60, high), s(3, 0, 2), s(3, 30, 1), s(3, 60, 2.1)])
        }
        add("scale two and two", [s(1, 0, 1), s(1, 30, 1.01), s(1, 60, 3), s(1, 90, 3.02), s(3, 0, 2), s(3, 30, 1), s(3, 60, 2.1), s(3, 90, 2.2)])
        add("scale seen at one temperature", [s(1, 0, 1), s(1, 30, 1), s(1, 60, 3.1), s(3, 0, 2), s(3, 30, 2.01), s(3, 60, 1)],
            [s(1, 0, 1), s(1, 30, 1), s(1, 60, 1), s(3, 0, 2), s(3, 30, 2.01), s(3, 60, 1)])
        add("one angle reversed", [s(1, 0, 3), s(1, 30, 3.01), s(1, 60, -3), s(3, 0, 2), s(3, 30, 1), s(3, 60, -2.1)])
        add("only the reversed angle differs", [s(1, 0, 3), s(1, 30, 3.01), s(1, 60, -3), s(3, 0, 2), s(3, 30, 2.01), s(3, 60, -1)])
        add("signs without a majority", [s(1, 0, 3), s(1, 30, -3.01)] + yes)
        // Repeats and several devices.
        add("repeats agree", one + [s(1, 30, 3.02)] + yes + [s(3, 30, 1.02)])
        add("limit within the repeats", [s(1, 0, 3), s(1, 0, 2.6), s(1, 30, 3.05), s(3, 0, 1), s(3, 0, 1.4), s(3, 30, 2)])
        add("repeats overlap", one + [s(3, 0, 1), s(3, 0, 2), s(3, 30, 1.5)])
        add("one of two repeats open", one + yes + [s(3, 30, nil)])
        add("nearly the same angle", [s(1, 15.02, 3), s(1, 15.04, 3.05), s(3, 15.02, 2), s(3, 15.04, 1)])
        // What was not measured.
        add("no value at all", [0.0, 30].flatMap { angle in [1, 3].map { Sweep(n: $0, angle: angle, hfe: nil, wa: nil, error: nil, noise: nil, even: nil) } })
        all.append(sample("nothing", []))
        all.append(sample("nothing, unread", [], unread: ["could not be read: a.csv (broken)"]))
        all.append(sample("no, unread", [group(one + pair(3, 2, 1.99))], unread: ["could not be read: a.csv (broken)", "could not be read: b.csv (broken)"]))
        all.append(sample("yes, unread", [group(one + yes)], unread: ["could not be read: a.csv (broken)"]))
        add("one angle", [s(1, 0, 3), s(3, 0, 2)])
        add("one angle, noise", [s(1, 0, 3), sweep(3, 0, 2, noise: 1)])
        add("one angle, noise, clear elsewhere", [s(1, 0, 3), sweep(3, 0, 2, noise: 1)], [s(1, 0, 3), s(3, 0, 2)])
        add("one angle, then two", [s(1, 0, 3), s(3, 0, 2)], one + yes)
        add("no angle", [s(1, nil, 3), s(3, nil, 2), s(3, nil, 1)])
        add("no angle beside two", one + yes + [s(3, nil, 5)])
        add("1w not recorded", yes)
        add("1w not recorded, 3w same", pair(3, 2, 1.99))
        add("1w at one angle only", [s(1, 0, 3)] + yes)
        add("1w only", one)
        add("3w at one angle only", one + [s(3, 0, 2)])
        add("3w without HFE", one + [Sweep(n: 3, angle: 0, hfe: 2, wa: nil, error: nil, noise: nil, even: nil), s(3, 30, 1)])
        add("another quantity", [sweep(1, 0, 3, quantity: "rho_xx"), sweep(1, 30, 1, quantity: "rho_xx")])
        all.append(sample("angles at other currents", [group([s(1, 0, 3), s(3, 0, 2)], current: 1e-3), group([s(1, 30, 3), s(3, 30, 1)], current: 2e-3)]))
        all.append(sample("angles at other frequencies", [group([s(1, 0, 3), s(3, 0, 2)], hertz: 17.2), group([s(1, 30, 3), s(3, 30, 1)], hertz: nil)]))
        // Several temperatures.
        add("yes at every temperature", one + yes, one + yes, one + yes, one + yes, one + yes)
        add("yes at one of three", one + pair(3, 2, 1.99), one + yes, one + pair(3, 2, 1.98))
        add("no beside open", one + pair(3, 2, 1.99), one + [s(3, 0, 2), s(3, 30, nil)])
        all.append(sample("the same temperature twice", [group(one + yes, 50.1), group(one + yes, 50.4, current: 2e-3)]))
        all.append(sample("no frequency", [group(one + yes, hertz: nil)]))
        // The same answer twice: the name decides, then the id.
        for uid in ["b", "a"] { var twin = sample("twin", [group(one + yes)]); twin.uid = "smp-\(uid)"; all.append(twin) }
        return all
    }

    /// Many more Samples, drawn from a fixed series, with everything mixed. The noise is unknown at 30° only: with two such angles
    /// `scorehigher` takes the even part of either one, whichever comes first that day (#1169).
    static func mixed(_ count: Int, seed: UInt64 = 1167) -> [ScreeningEngine.Sample] {
        var state = seed
        func draw() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
        func pick<Value>(_ of: [Value]) -> Value { of[min(of.count - 1, Int(draw() * Double(of.count)))] }
        return (0..<count).map { at in
            let angles = Array([0.0, 30, 60, 90].prefix(pick([1, 2, 2, 3, 3, 4, 4])))
            let groups = (0..<pick([1, 1, 2, 3])).map { place -> ScreeningGroup in
                var sweeps: [Sweep] = []
                for n in 1...3 where draw() > 0.1 {
                    let height = pick([3.0, 1, 0.02]), spread = n == 1 ? pick([0.02, 0.1, 0.4]) : pick([0.02, 0.3, 0.8]), ratio = pick([3.0, 8, 30, 200])
                    for angle in angles where draw() > 0.08 {
                        for _ in 0..<pick([1, 1, 1, 2, 3]) {
                            let turned = draw() < 0.04 ? -1.0 : 1, scaled = n == 1 && draw() < 0.06 ? 3.1 : 1
                            let hfe = height * turned * scaled * (1 - spread * draw()), wa = hfe * (1 + 0.1 * (draw() - 0.5))
                            sweeps.append(Sweep(
                                n: n, angle: draw() < 0.03 ? nil : angle, hfe: draw() < 0.07 ? nil : hfe, wa: draw() < 0.04 ? nil : wa, error: draw() < 0.05 ? nil : abs(hfe) * 0.3 * draw(),
                                noise: draw() < 0.12 && angle == 30 ? nil : abs(wa) / ratio * (0.5 + draw()), even: draw() < 0.04 ? nil : abs(wa) * pick([0.05, 0.5, 1.5]) * draw()
                            ))
                        }
                    }
                }
                return group(sweeps, 10 + 30 * Double(place), current: pick([1e-3, 2e-3]), hertz: pick([317.3, 17.2, nil]))
            }
            return sample(String(format: "M%03d", at), groups, unread: draw() < 0.05 ? ["could not be read: x.csv (broken)"] : [])
        }
    }

    // MARK: The answers as text

    private static func number(_ value: Double?) -> String { value.map { String(format: "%.9g", $0) } ?? "-" }

    private static func score(_ score: Double?, _ parts: HigherOrderScoreBreakdown?, _ bucket: ScreeningBucket?, _ strategy: String?) -> String {
        guard strategy != nil || score != nil || bucket != nil else { return "" }
        var numbers = "-"
        if let parts { numbers = [parts.effect, parts.significance, parts.controlFlatness, parts.quality, parts.multiTemperatureFactor].map { number($0) }.joined(separator: " ") }
        return " | \(strategy ?? "-") \(bucket?.rawValue ?? "-") \(number(score)) [\(numbers)]"
    }

    /// Everything a result says but the values it was given, which `text` checks for themselves.
    private static func text(_ result: ScreeningSampleResult) -> String {
        let head = "\(result.sample) <\(result.sampleUID)>: \(result.verdict.rawValue), \(result.angles) angles, \(result.anglesRepeated) repeated"
            + score(result.score, result.scoreBreakdown, result.bucket, result.strategy) + (result.caveats.map { " | caveats: " + $0.joined(separator: "; ") } ?? "")
        let groups = result.groups.map { group in
            "  \(ScreeningEngine.place(group)): \(group.verdict.rawValue)" + group.findings.map { finding in
                "\n    \(finding.condition) \(finding.verdict.rawValue)\(finding.nothingToCompare ? " (nothing to compare)" : ""): \(finding.because)"
                    + (finding.differenceInErrors.map { " | \(number($0)) errors" } ?? "") + (finding.loops.map { " | \($0.count) loops: " + $0.map { "\($0.harmonic)w \($0.datasetID)" }.joined(separator: " ") } ?? "")
                    + score(finding.score, finding.scoreBreakdown, finding.bucket, finding.strategy)
            }.joined()
        }
        return ([head] + result.because.map { "  = \($0)" } + groups).joined(separator: "\n")
    }

    private static func answers(_ text: String, _ samples: [ScreeningEngine.Sample]) throws -> (text: String, counts: String) {
        let question = try ScreeningQuestion.parse(text)
        let given = Dictionary(samples.map { ($0.uid, $0.groups) }, uniquingKeysWith: { first, _ in first })
        let results = ScreeningEngine.ordered(samples.map { ScreeningEngine.judge($0, question: question) })
        for result in results { #expect(result.groups.map(\.values) == given[result.sampleUID]?.map(\.values), "the values of \(result.sample) are handed on as they are") }
        let counts = Dictionary(grouping: results, by: \.verdict.rawValue).sorted { $0.key < $1.key }.map { "\($0.value.count) \($0.key)" }
        return (results.map(Self.text).joined(separator: "\n"), counts.joined(separator: ", "))
    }

    private static func reference(_ name: String) throws -> Data {
        try Data(contentsOf: try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "TestData/Screening")))
    }

    /// Compares with the stored file and names the first line that differs.
    private func compare(_ now: String, with name: String) throws {
        let then = String(decoding: (try? Self.reference(name)) ?? Data(), as: UTF8.self)
        guard now != then else { return }
        let file = FileManager.default.temporaryDirectory.appending(path: name)
        try Data(now.utf8).write(to: file)
        let (old, new) = (then.components(separatedBy: "\n"), now.components(separatedBy: "\n"))
        let at = zip(old, new).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(old.count, new.count)
        Issue.record("\(name), line \(at + 1): before \"\(old.indices.contains(at) ? old[at] : "")\", now \"\(new.indices.contains(at) ? new[at] : "")\". The whole new text: \(file.path)")
    }

    /// The questions whose answers are stored in full, so that a difference can be read; of the others only a checksum.
    private static let inFull = ["flat(1w)", "varies(3w)", "above(1w, 3)", "below(2ω, 0.5)", "higheronly(2w, 3w)", "scorehigher(2w, 3w)", "flat(1w) and (varies(2w) or varies(3w))"]

    @Test("Every special case gets the answer it had, word for word")
    func specialCases() throws {
        let cases = Self.cases
        try compare(Self.inFull.map { "# \($0)\n" + (try Self.answers($0, cases)).text + "\n" }.joined(), with: "cases.txt")
    }

    @Test("Every question gets the answers it had, over the special cases and 400 mixed Samples")
    func everyQuestion() throws {
        let sets = [("cases", Self.cases), ("mixed", Self.mixed(400))]
        let lines = try Self.questions.flatMap { question in
            try sets.map { name, samples -> String in
                let answers = try Self.answers(question, samples)
                return "\(question) | \(name): \(answers.counts) | \(SHA256.hash(data: Data(answers.text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined())"
            }
        }
        try compare(lines.joined(separator: "\n") + "\n", with: "questions.txt")
    }

    @Test("The conditions, their settings and every refusal read as before")
    func words() throws {
        let settings = try Self.questions.map { "\($0) -> \(try ScreeningQuestion.parse($0).conditions.joined(separator: "; "))" }
        let refusals = Self.refused.map { text in
            do { _ = try ScreeningQuestion.parse(text); return "\(text) -> accepted" } catch { return "\(text) -> \(error.localizedDescription)" }
        }
        try compare((settings + refusals + [ScreeningConditions.usage()]).joined(separator: "\n") + "\n", with: "words.txt")
    }

    @Test("A run saved before is read and written again byte for byte, and the same answers still give its id")
    func savedRun() throws {
        let question = "higheronly(2w, 3w)"
        let results = try Self.cases.filter { ["3w half", "one angle", "1w half", "no, unread", "one angle reversed"].contains($0.name) }
            .map { ScreeningEngine.judge($0, question: try ScreeningQuestion.parse(question)) }
        func with(_ verdict: ScreeningVerdict) -> [ScreeningSampleResult] { ScreeningEngine.ordered(results.filter { $0.verdict == verdict }) }
        var report = ScreeningRun.Report(
            question: question, conditions: try ScreeningQuestion.parse(question).conditions, askedSamples: [], comparedWithin: "1 K", state: "partial",
            counts: [:], datasets: ["ds-50-00": 1], matches: with(.yes), cannotJudge: with(.cannotJudge), nonMatches: with(.no),
            notes: ["A difference between angles that were measured once each can also be a difference between devices."]
        )
        report.counts = ["samples": results.count, "matches": report.matches.count, "cannotJudge": report.cannotJudge.count, "nonMatches": report.nonMatches.count]
        report.id = "screen-" + SHA256.hash(data: try ScreeningRun.encode(report)).map { String(format: "%02x", $0) }.joined().prefix(12)
        let now = String(decoding: try ScreeningRun.encode(report), as: UTF8.self)
        try compare(now, with: "saved-run.json")
        let stored = try Self.reference("saved-run.json")
        #expect(try ScreeningRun.encode(JSONDecoder().decode(ScreeningRun.Report.self, from: stored)) == stored)
    }
}
