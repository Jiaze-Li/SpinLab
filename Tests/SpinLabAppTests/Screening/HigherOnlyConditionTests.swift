import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabScreening

/// `higheronly` on plain values (#1119): 2ω or 3ω depends on the angle while 1ω does not, by both methods and on usable loops only.
@Suite("Screening: higher harmonics only")
struct HigherOnlyConditionTests {
    static let question = "higheronly(2w, 3w)"

    /// One sweep; WA equals HFE, the noise gives a signal-to-noise ratio of 100 and the fit error is 1 % unless said.
    func loop(_ n: Int, _ angle: Double, _ ohm: Double?, wa: Double? = nil, noise: Double? = nil, error: Double? = nil, even: Double = 0) -> ScreeningLoop {
        let wa = wa ?? ohm ?? 1
        return ScreeningLoop(harmonic: n, device: "\(angle)deg", angleDeg: angle, waOhm: wa,
                             quality: .init(hfe: ohm, hfeError: error ?? abs(ohm ?? 1) / 100, noise: noise ?? abs(wa) / 100, even: even),
                             datasetID: UUID().uuidString, datasetRevision: 1)
    }

    func group(_ loops: [ScreeningLoop], temperature: Double = 10) -> ScreeningGroup {
        let values = loops.map {
            ScreeningValue(quantity: "R_AHE", harmonic: $0.harmonic, method: "HFE", device: $0.device, angleDeg: $0.angleDeg, value: $0.quality.hfe,
                           absent: nil, unit: "ohm", datasetID: $0.datasetID, datasetRevision: 1)
        }
        return ScreeningGroup(temperatureK: temperature, currentRmsA: 2e-3, frequencyHz: 317, values: values, loops: loops)
    }

    func ask(_ groups: [ScreeningGroup]) throws -> ScreeningSampleResult {
        ScreeningEngine.judge(.init(uid: "s", name: "S", batchID: "B", substrate: "", groups: groups, unread: []),
                              question: try ScreeningQuestion.parse(Self.question))
    }

    func ask(_ loops: [ScreeningLoop]) throws -> ScreeningVerdict { try ask([group(loops)]).verdict }

    var one: [ScreeningLoop] { [loop(1, 0, 3), loop(1, 30, 3.1)] }

    @Test("It needs the difference by HFE and by WA, larger than its error, and 1ω the same by both")
    func bothMethods() throws {
        #expect(try ask(one + [loop(3, 0, 2), loop(3, 30, 1)]) == .yes)
        #expect(try ask(one + [loop(2, 0, 2), loop(2, 30, -1)]) == .yes)
        #expect(try ask(one + [loop(3, 0, 2), loop(3, 30, 1.6)]) == .no)
        #expect(try ask(one + [loop(3, 0, 2), loop(3, 30, 1, wa: 1.8)]) == .no)
        #expect(try ask(one + [loop(3, 0, 2, error: 1), loop(3, 30, 1, error: 1)]) == .no)
        #expect(try ask([loop(1, 0, 3), loop(1, 30, 2), loop(3, 0, 2), loop(3, 30, 1)]) == .no)
        #expect(try ask([loop(1, 0, 3), loop(1, 30, 3, wa: 2), loop(3, 0, 2), loop(3, 30, 1)]) == .no)
    }

    @Test("The strongest loop has to reach the signal-to-noise ratio; a weak angle next to it may be the small one, not the large one")
    func signalToNoise() throws {
        #expect(try ask(one + [loop(3, 0, 2, noise: 0.3), loop(3, 30, 1, noise: 0.3)]) == .no)
        #expect(try ask(one + [loop(3, 0, 2), loop(3, 30, 0.1, noise: 0.05)]) == .yes)
        // 30° is the largest by HFE, but only noise: without it one angle is left.
        #expect(try ask(one + [loop(3, 0, 2), loop(3, 30, 4, wa: 1, noise: 0.5)]) == .no)
    }

    @Test("An open loop and one whose even part is larger than the largest loop are left out")
    func unusable() throws {
        let three = one + [loop(1, 60, 3), loop(3, 0, 2), loop(3, 30, 2)]
        #expect(try ask(three + [loop(3, 60, 1)]) == .yes)
        #expect(try ask(three + [loop(3, 60, nil)]) == .no)
        #expect(try ask(three + [loop(3, 60, 1, even: 2.5)]) == .no)
    }

    @Test("Angles on a 1ω scale about three times another are left out at every temperature, the fewer ones first")
    func step() throws {
        let stepped = group([loop(1, 0, 1), loop(1, 30, 1), loop(1, 60, 3.1), loop(3, 0, 2), loop(3, 30, 1), loop(3, 60, 2)])
        #expect(try ask([stepped]).verdict == .yes)
        // At 50 K 1ω does not show the step, and only the 60° device differs in 3ω.
        let later = group([loop(1, 0, 1), loop(1, 30, 1), loop(1, 60, 1), loop(3, 0, 2), loop(3, 30, 2), loop(3, 60, 1)], temperature: 50)
        let same = group([loop(1, 0, 1), loop(1, 30, 1), loop(1, 60, 3.1), loop(3, 0, 2), loop(3, 30, 2), loop(3, 60, 1)])
        #expect(try ask([later]).verdict == .yes && ask([same, later]).verdict == .no)
    }

    @Test("An angle whose 1ω has the opposite sign of most angles is left out at that temperature; without a majority none is")
    func sign() throws {
        let higher = [loop(3, 0, 2), loop(3, 30, 1), loop(3, 60, -2)]
        let found = try ask([group([loop(1, 0, 3), loop(1, 30, 3), loop(1, 60, -3)] + higher)])
        #expect(found.verdict == .yes && found.because.joined().contains("60°"))
        #expect(try ask([loop(1, 0, 3), loop(1, 30, -3), loop(3, 0, 2), loop(3, 30, 1)]) == .no)
        // Only the reversed device differs in 3ω.
        #expect(try ask([loop(1, 0, 3), loop(1, 30, 3), loop(1, 60, -3), loop(3, 0, 2), loop(3, 30, 2), loop(3, 60, -2)]) == .no)
    }

    @Test("Only what was not measured cannot be judged: the second angle, or the 1ω of a difference that is there")
    func notMeasured() throws {
        #expect(try ask([loop(1, 0, 3), loop(3, 0, 2)]) == .cannotJudge)
        #expect(try ask([loop(3, 0, 2), loop(3, 30, 1)]) == .cannotJudge)
        // One angle and only noise is a no, unless the Sample has a usable loop at another temperature.
        let noise = group([loop(1, 0, 3), loop(3, 0, 2, noise: 1)]), clear = group([loop(1, 0, 3), loop(3, 0, 2)], temperature: 50)
        #expect(try ask([noise]).verdict == .no && ask([noise, clear]).verdict == .cannotJudge)
        #expect(try ask([loop(3, 0, 2), loop(3, 30, 2)]) == .no)
        #expect(try ask(one) == .cannotJudge)
    }

    @Test("A match says when it rests on one temperature or on a difference below three times its error")
    func caveats() throws {
        func match(_ error: Double, at temperature: Double) -> ScreeningGroup {
            group(one + [loop(3, 0, 2, error: error), loop(3, 30, 1, error: error)], temperature: temperature)
        }
        #expect(try ask([match(0.01, at: 10), match(0.01, at: 50)]).caveats == nil)
        #expect(try ask([match(0.01, at: 10)]).caveats?.count == 1)
        #expect(try ask([match(0.5, at: 10)]).caveats?.count == 2)
    }

    @Test("The condition is written with its limits, and a wrong argument is refused")
    func text() throws {
        #expect(try ScreeningQuestion.parse(Self.question).conditions == ["higheronly(2w, 3w, 30%, 10%, 8)"])
        #expect(try ScreeningQuestion.parse("higheronly(3w, 40%, 5%, 10)").conditions == ["higheronly(3w, 40%, 5%, 10)"])
        for text in ["higheronly(1w)", "higheronly(30%)", "higheronly(3w, 30%)", "higheronly(3w, 30%, 10%, x)"] {
            #expect(throws: (any Error).self, "\(text)") { try ScreeningQuestion.parse(text) }
        }
    }
}
