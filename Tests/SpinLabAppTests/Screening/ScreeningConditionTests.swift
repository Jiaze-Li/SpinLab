import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabScreening

/// The screening engine on plain values (#1113): what each condition answers, and that a missing value is never a "no".
@Suite("Screening conditions")
struct ScreeningConditionTests {
    typealias E = ScreeningEngine

    /// One HFE value in ohm; nil is a sweep without one. Each call is a Dataset of its own.
    func value(_ n: Int, _ angle: Double?, _ ohm: Double?, dataset: String = UUID().uuidString) -> ScreeningValue {
        ScreeningValue(quantity: "R_AHE", harmonic: n, method: "HFE", device: angle.map { "\($0)deg" } ?? "device1", angleDeg: angle, value: ohm,
                       absent: ohm == nil ? "the loop is still open" : nil, unit: "ohm", datasetID: dataset, datasetRevision: 1)
    }

    func group(_ values: [ScreeningValue], temperature: Double = 10) -> ScreeningGroup {
        ScreeningGroup(temperatureK: temperature, currentRmsA: 2e-3, frequencyHz: 317, values: values)
    }

    func ask(_ question: String, _ values: [ScreeningValue]) throws -> ScreeningVerdict {
        try ScreeningQuestion.parse(question).judge(group(values), of: [group(values)]).verdict
    }

    func sample(_ groups: [ScreeningGroup], unread: [String] = []) -> E.Sample {
        E.Sample(uid: "smp", name: "S", batchID: "B", substrate: "STO(111)", groups: groups, unread: unread)
    }

    @Test("The difference between angles is in percent of the largest magnitude, and each condition has its own visible limit")
    func limits() throws {
        // 2 and 1 differ by 50 %.
        let half = [value(3, 0, 2), value(3, 30, 1)]
        #expect(try ask("varies(3w)", half) == .yes && ask("varies(3w, 60%)", half) == .no)
        #expect(try ask("flat(3w)", half) == .no && ask("flat(3w, 50%)", half) == .yes)
        // Between the two usual limits it is neither about the same nor dependent on the angle.
        let some = [value(3, 0, 1), value(3, 30, 0.8)]
        #expect(try ask("varies(3w)", some) == .no && ask("flat(3w)", some) == .no)
        // Opposite signs: 1 and −1 differ by 200 %.
        #expect(try ask("varies(3w, 200%)", [value(3, 0, 1), value(3, 30, -1)]) == .yes)
        #expect(try ScreeningQuestion.parse("flat(1w) and varies(3w, 40%, WA)").conditions == ["flat(1w, 10%, HFE)", "varies(3w, 40%, WA)"])
    }

    @Test("Repeats widen an angle and are not averaged: a limit inside them cannot be judged")
    func repeats() throws {
        // 0° spans 1.0 to 1.4, 30° is 2.0: the difference is 30 % to 50 % of 2.0.
        let values = [value(3, 0, 1.0), value(3, 0, 1.4), value(3, 30, 2.0)]
        #expect(try ask("varies(3w, 29%)", values) == .yes)
        #expect(try ask("varies(3w, 40%)", values) == .cannotJudge)
        #expect(try ask("varies(3w, 51%)", values) == .no)
        #expect(try ask("flat(3w, 51%)", values) == .yes && ask("flat(3w, 40%)", values) == .cannotJudge && ask("flat(3w, 29%)", values) == .no)
    }

    @Test("What was not measured or has no value cannot be judged, and is never a no")
    func missing() throws {
        #expect(try ask("varies(2w)", [value(3, 0, 1), value(3, 30, 1)]) == .cannotJudge)
        #expect(try ask("varies(3w)", [value(3, 0, 1)]) == .cannotJudge)
        #expect(try ask("varies(3w)", [value(3, nil, 1), value(3, nil, 2)]) == .cannotJudge)
        #expect(try ask("varies(3w)", [value(3, 0, 1), value(3, 30, nil)]) == .cannotJudge)
        // 60° has no value: it could be the one that differs, so "all the same" is not known, but a difference already seen is.
        #expect(try ask("flat(1w)", [value(1, 0, 1), value(1, 30, 1), value(1, 60, nil)]) == .cannotJudge)
        #expect(try ask("varies(1w)", [value(1, 0, 1), value(1, 30, 1), value(1, 60, nil)]) == .cannotJudge)
        #expect(try ask("varies(1w)", [value(1, 0, 1), value(1, 30, 3), value(1, 60, nil)]) == .yes)
        // 1ω was not recorded at 60°, where 3ω was.
        #expect(try ask("flat(1w)", [value(1, 0, 1), value(1, 30, 1), value(3, 60, 1)]) == .cannotJudge)
        #expect(try ask("above(1w, 2)", [value(1, 0, 1), value(1, 30, nil)]) == .cannotJudge && ask("above(1w, 2)", [value(3, 0, 1)]) == .cannotJudge)
    }

    @Test("A limit on the value takes the magnitude of any sweep")
    func valueLimit() throws {
        let values = [value(1, 0, -0.2), value(1, 30, 0.05)]
        #expect(try ask("above(1w, 0.1)", values) == .yes && ask("above(1w, 0.3)", values) == .no)
        #expect(try ask("below(1w, 0.1)", values) == .yes && ask("below(1w, 0.01)", values) == .no)
    }

    @Test("and, or, not and parentheses are three-valued")
    func combinations() throws {
        let question = "flat(1w) and (varies(2w) or varies(3w))"
        let one = [value(1, 0, 3), value(1, 30, 3)]
        #expect(try ask(question, one + [value(3, 0, 2), value(3, 30, 1)]) == .yes)                  // no 2ω, 3ω depends
        #expect(try ask(question, one + [value(3, 0, 2), value(3, 30, 2)]) == .cannotJudge)          // no 2ω, 3ω does not
        #expect(try ask(question, one + [value(2, 0, 1), value(2, 30, 1), value(3, 0, 2), value(3, 30, 2)]) == .no)
        #expect(try ask(question, [value(1, 0, 3), value(1, 30, 1), value(3, 0, 2), value(3, 30, 1)]) == .no)
        #expect(try ask("not varies(3w)", [value(3, 0, 2), value(3, 30, 1)]) == .no && ask("not varies(2w)", one) == .cannotJudge)
        // `and` binds tighter than `or`.
        #expect(try ask("flat(1w) or flat(1w) and varies(1w)", one) == .yes)
    }

    @Test("A question that cannot be built is refused and names the conditions there are")
    func refusals() throws {
        for text in ["", "sin4(3w)", "flat(1w", "flat(1w) varies(3w)", "flat()", "flat(4w)", "flat(1w, 10)", "varies(3w, 0%)", "above(1w)", "flat(1w) and", "flat(1w,)"] {
            #expect(throws: (any Error).self, "\(text)") { try ScreeningQuestion.parse(text) }
        }
        do {
            _ = try ScreeningQuestion.parse("sin4(3w)")
        } catch {
            #expect(error.localizedDescription.contains("there is no condition \"sin4\"") && error.localizedDescription.contains("varies(3w, 30%)"))
        }
    }

    @Test("A Sample matches by one group, is a no only when everything needed was there, and one-angle groups do not count against it")
    func samples() throws {
        let question = try ScreeningQuestion.parse("varies(3w)")
        let yes = group([value(3, 0, 2), value(3, 30, 1)]), no = group([value(3, 0, 2), value(3, 30, 2)], temperature: 50)
        let single = group([value(3, 0, 2)], temperature: 100), open = group([value(3, 0, 2), value(3, 30, nil)], temperature: 150)
        #expect(E.judge(sample([no, yes, single]), question: question).verdict == .yes)
        #expect(E.judge(sample([no, single]), question: question).verdict == .no)
        #expect(E.judge(sample([single]), question: question).verdict == .cannotJudge)
        #expect(E.judge(sample([no, open]), question: question).verdict == .cannotJudge)
        #expect(E.judge(sample([no], unread: ["could not be read: x"]), question: question).verdict == .cannotJudge)
        #expect(E.judge(sample([]), question: question).verdict == .cannotJudge)

        let repeated = group([value(3, 0, 2), value(3, 0, 2), value(3, 30, 1)])
        let more = group([value(3, 0, 2), value(3, 30, 1), value(3, 60, 1)])
        let results = [[yes], [more], [repeated]].map { E.judge(sample($0), question: question) }
        #expect(E.ordered(results).map { [$0.angles, $0.anglesRepeated] } == [[3, 0], [2, 1], [2, 0]])
    }

    /// A condition on another kind of measurement: the amplitude of a rotation measurement instead of R_AHE.
    private struct AmplitudeCondition: ScreeningCondition {
        static let forms = [(name: "amplitude", usage: "amplitude(0.5)")]
        let atLeast: Double
        init(name _: String, arguments: [String]) { atLeast = Double(arguments.first ?? "") ?? 0 }
        var text: String { "amplitude(\(atLeast))" }
        func judge(_ group: ScreeningGroup, of _: [ScreeningGroup]) -> ScreeningFinding {
            let largest = group.values.filter { $0.quantity == "amplitude" }.compactMap(\.value).max()
            return ScreeningFinding(condition: text, verdict: largest.map { $0 >= atLeast ? .yes : .no } ?? .cannotJudge, because: "")
        }
    }

    @Test("Another kind of measurement and its condition plug in beside the others without a change of the engine")
    func plugIn() throws {
        let question = try ScreeningQuestion.parse("flat(1w) and amplitude(0.5)", kinds: ScreeningConditions.all + [AmplitudeCondition.self])
        func answer(_ amplitude: Double?) -> ScreeningVerdict {
            var rotation = value(0, nil, amplitude)
            rotation.quantity = "amplitude"
            return E.judge(sample([group([value(1, 0, 3), value(1, 30, 3), rotation])]), question: question).verdict
        }
        #expect(answer(0.7) == .yes && answer(0.3) == .no && answer(nil) == .cannotJudge)
    }
}
