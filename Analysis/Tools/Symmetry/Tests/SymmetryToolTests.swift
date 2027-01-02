import Foundation
import Testing
import AnalysisFramework
@testable import AnalysisSymmetry

extension SymmetryReport {
    var summary: [String] { SymmetryWording.lines(self) }
}

/// What the symmetry tool has to say in the cases it was asked for.
@Suite("Symmetry tool")
struct SymmetryToolTests {
    /// `0:100, 120:90±10`: angle, value and its error.
    func points(_ text: String, error: Double? = nil) -> SymmetryInput {
        .init(points: text.split(separator: ",").map { part in
            let numbers = part.split(whereSeparator: { ":±".contains($0) }).compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            return .init(angleDeg: numbers[0], value: numbers[1], error: numbers.count > 2 ? numbers[2] : error)
        })
    }

    /// Amplitude, fold order and first peak of each part, around 5, with a fixed small ripple in place of noise.
    func curve(_ parts: [(Double, Int, Double)], every step: Int = 30, error: Double? = nil) -> [SymmetryInput.Point] {
        stride(from: 0, to: 360, by: step).map { degrees in
            let angle = Double(degrees)
            var value = 5 + 0.03 * sin(angle * 9.1)
            for (size, fold, peak) in parts { value += size * cos(Double(fold) * (angle - peak) * .pi / 180) }
            return .init(angleDeg: angle, value: value, error: error)
        }
    }

    @Test("100/90/110 against 60/70/45 reads as 3-fold, and is a conclusion once the error is known")
    func unequalThreefold() throws {
        let data = "0:100, 120:90, 240:110, 60:60, 180:70, 300:45"
        let without = try SymmetryReport(points(data))
        #expect(without.state == .leaning && without.kind == .fold && without.fold == 3)
        let with = try SymmetryReport(points(data, error: 10))
        #expect(with.state == .conclusion && with.fold == 3 && with.errorsTooSmallBy == nil)
        #expect(abs((with.components.first?.amplitude ?? 0) - 20.833) < 0.001)
        // Every 60° only the size along one direction shows, so there is no peak and no axis.
        #expect(with.components.first?.peakDeg == nil && with.mirror?.state == .cannotJudge)
        #expect(with.folds.first { $0.fold == 6 }?.standing == .notVisible)
        // It says that it rests on the errors, and that six angles leave room for another part.
        #expect(with.restsOnErrors == true && (with.mayHide?.map(\.atMost).max() ?? 0) > 0.5)
    }

    @Test("A conclusion says what may still be there beside it, and a likely part is no clean symmetry")
    func hiddenPart() throws {
        let clean = try SymmetryReport(.init(points: curve([(1, 3, 10)])))
        #expect(clean.kind == .fold && clean.mayHide?.map(\.fold) == [1, 2, 4] && clean.mayHide?.allSatisfy { $0.atMost < 0.05 } == true)
        #expect(clean.restsOnErrors == nil)
        let rough = (0..<12).map { step -> SymmetryInput.Point in
            let angle = Double(step * 30)
            func part(_ fold: Double, _ peak: Double) -> Double { cos(fold * (angle - peak) * .pi / 180) }
            return .init(angleDeg: angle, value: 5 + part(3, 10) + 0.3 * part(1, 25) + 0.15 * sin(angle * 9.1))
        }
        let report = try SymmetryReport(.init(points: rough))
        #expect(report.state == .conclusion && report.kind == .mainly && report.fold == 3 && report.components.map(\.fold) == [3])
        let one = try #require(report.mayHide?.first { $0.fold == 1 })
        #expect(one.probability > 0.5 && one.probability < 0.8 && one.atMost > 0.3 && one.atMost < 0.5)
        #expect(report.summary.contains { $0.hasPrefix("可能还有的成分：1 重") })
    }

    @Test("Repeats make the value of an angle surer; they are not further angles")
    func repeatsAreNotAngles() throws {
        let data = curve([(1, 3, 10)], every: 60)
        let once = try SymmetryReport(.init(points: data))
        let thrice = try SymmetryReport(.init(points: data + data + data))
        #expect(thrice.support == once.support && thrice.state == once.state && thrice.values == 18 && thrice.angles == 6)
        // Errors that hold shrink with the repeats.
        let noisy = curve([(1, 3, 10)], error: 0.6)
        #expect(try SymmetryReport(.init(points: noisy + noisy + noisy)).support > SymmetryReport(.init(points: noisy)).support)
    }

    @Test("Equal values at 0, 120 and 240 alone show nothing")
    func threeEqualAngles() throws {
        let report = try SymmetryReport(points("0:100, 120:90, 240:110", error: 10))
        #expect(report.state == .cannotJudge && report.reason == .tooFewAngles)
        #expect(report.folds.first { $0.fold == 3 }?.standing == .notVisible)
        #expect(report.nextAngles.new.contains(60) || report.nextAngles.new.contains(30))
    }

    @Test("Flat data are reported as no angle dependence, unless the angles could not show a fold order")
    func flat() throws {
        let values = [100.0, 101, 99, 100, 102, 98, 100.5, 99, 101, 100, 99, 101]
        let twelve = try SymmetryReport(.init(points: values.enumerated().map { .init(angleDeg: Double($0) * 30, value: $1) }))
        #expect(twelve.state == .conclusion && twelve.kind == .flat && twelve.components.isEmpty)
        let six = try SymmetryReport(.init(points: values.prefix(6).enumerated().map { .init(angleDeg: Double($0) * 60, value: $1) }))
        #expect(six.state == .cannotJudge && six.reason == .flatButNotVisible)
    }

    @Test("The other angles tell which repeat is off; it is named and kept")
    func wrongRepeat() throws {
        let data = curve([(1, 3, 10)])
        let again = SymmetryInput.Point(angleDeg: 30, value: data[1].value + 2, device: "second")
        let report = try SymmetryReport(.init(points: data + [again]))
        #expect(report.state == .conclusion && report.fold == 3 && report.choices == 1)
        #expect(report.suspects.map(\.device) == ["second"] && report.suspects.first?.reason == .otherAnglesExpectAnotherValue)
        #expect(report.input.points.count == 13)
    }

    @Test("When the other angles cannot tell, the best choice is at most a candidate and the choices are counted")
    func undecidedRepeat() throws {
        // Every 60° and two values at two angles: no answer without choosing.
        let data = curve([(1, 3, 10)], every: 60).map { point in var point = point; point.error = 0.05; return point }
        var all = data
        for index in [0, 1, 2] {
            var wrong = data[index]
            wrong.value += 1.5
            all.append(wrong)
        }
        let report = try SymmetryReport(.init(points: all))
        #expect(report.choices == 8 && report.state != .conclusion)
        #expect(report.state == .candidate || report.reason == .repeatsDisagree)
        #expect(report.nextAngles.repeated == [0, 60, 120])
    }

    @Test("A single value no other angle supports is a suspect; without it the answer is a candidate")
    func badPoint() throws {
        var data = curve([(1, 3, 10)])
        data[5].value += 1.5
        let report = try SymmetryReport(.init(points: data))
        #expect(report.state == .candidate && report.fold == 3 && report.choices == 12)
        #expect(report.suspects.map(\.angleDeg) == [150] && report.nextAngles.repeated == [150])
    }

    @Test("Mirror axes: always there for one fold order, shared or missing for two")
    func mirror() throws {
        let one = try SymmetryReport(.init(points: curve([(1, 3, 10)])))
        #expect(one.mirror?.state == .alwaysThere && one.mirror?.axesDeg.count == 3)
        #expect(abs((one.mirror?.axesDeg.first ?? 0) - 10) < 1)
        let same = try SymmetryReport(.init(points: curve([(1, 2, 10), (0.8, 4, 10)], every: 15, error: 0.03)))
        #expect(same.kind == .fold && same.fold == 2 && same.components.map(\.fold) == [2, 4])
        #expect(same.mirror?.state == .shared && abs((same.mirror?.axesDeg.first ?? 0) - 10) < 1)
        let apart = try SymmetryReport(.init(points: curve([(1, 2, 10), (0.8, 4, 25)], every: 15, error: 0.03)))
        #expect(apart.mirror?.state == SymmetryAxes.Mirror.State.none)
    }

    @Test("Two fold orders without a common rotation are no single symmetry")
    func mixed() throws {
        let equal = try SymmetryReport(.init(points: curve([(1, 2, 10), (0.8, 3, 25)])))
        #expect(equal.state == .conclusion && equal.kind == .mixed && equal.fold == nil)
        let main = try SymmetryReport(.init(points: curve([(1, 3, 10), (0.3, 1, 25)])))
        #expect(main.kind == .mainly && main.fold == 3 && main.components.map(\.fold) == [1, 3])
        // The part it names is not open any more.
        #expect(main.mayHide?.map(\.fold) == [2, 4] && main.summary.contains { $0.hasPrefix("没有看到更多的成分") })
        let both = SymmetryEvidence(curve([(1, 3, 10), (0.6, 6, 20)]))
        #expect(both.exactly(3) > 0.99 && SymmetryEvidence(curve([(1, 3, 10), (0.6, 2, 20)])).exactly(3) < 0.01)
    }

    /// One part of a curve: size, fold order and first peak in degrees.
    struct Part: Sendable { var size: Double; var fold: Int; var peak: Double }

    /// Reference: `dat_to_fdat` of ShgPy 0.8.6 (github.com/bfichera/shgpy, MIT) on exactly these scans, run outside SpinLab.
    /// It gives the n-th Fourier component cₙ; the size is 2|cₙ| and the first peak −arg(cₙ)/n.
    struct ShgPyCase: Sendable { var signal: [Part]; var reference: [Part] }
    static let shgPy: [ShgPyCase] = [
        .init(signal: [Part(size: 1, fold: 3, peak: 10)], reference: [Part(size: 1.0009, fold: 3, peak: 9.99)]),
        .init(signal: [Part(size: 1, fold: 2, peak: 37)], reference: [Part(size: 1.0003, fold: 2, peak: 36.98)]),
        .init(signal: [Part(size: 1, fold: 4, peak: 5), Part(size: 0.5, fold: 2, peak: 20)],
              reference: [Part(size: 0.5007, fold: 2, peak: 19.97), Part(size: 1.0010, fold: 4, peak: 5)]),
        .init(signal: [Part(size: 0.7, fold: 6, peak: 22)], reference: [Part(size: 0.6995, fold: 6, peak: 21.99)]),
        .init(signal: [Part(size: 0.8, fold: 1, peak: 100), Part(size: 0.6, fold: 3, peak: 55)],
              reference: [Part(size: 0.7999, fold: 1, peak: 99.94), Part(size: 0.5992, fold: 3, peak: 54.99)]),
    ]

    @Test("On dense scans the sizes and peaks agree with ShgPy", arguments: shgPy)
    func againstShgPy(item: ShgPyCase) throws {
        var scan: [SymmetryInput.Point] = []
        for angle in stride(from: 0.0, to: 360, by: 5) {
            var value = 5 + 0.05 * sin(angle * 9.1)
            for part in item.signal { value += part.size * cos(Double(part.fold) * (angle - part.peak) * .pi / 180) }
            scan.append(.init(angleDeg: angle, value: value))
        }
        let report = try SymmetryReport(.init(points: scan))
        #expect(report.state == .conclusion && report.components.count == item.reference.count)
        for (found, expected) in zip(report.components, item.reference) {
            #expect(found.fold == expected.fold)
            #expect(abs(found.amplitude - expected.size) < 2e-4)
            #expect(abs((found.peakDeg ?? -1) - expected.peak) <= 0.06)
        }
    }

    @Test("Order and full turns of the points change nothing")
    func deterministic() throws {
        let data = curve([(1, 3, 10)])
        let first = try SymmetryReport(.init(points: data))
        #expect(try SymmetryReport(.init(points: data.reversed())) == first)
        // The same signal and offset at any scale is the same symmetry.
        let scaled = try SymmetryReport(.init(points: data.map { .init(angleDeg: $0.angleDeg - 360, value: $0.value * 1e-6) }))
        #expect(scaled.fold == 3 && scaled.support == first.support)
    }

    @Test("Errors smaller than the scatter are not believed")
    func errorsTooSmall() throws {
        let report = try SymmetryReport(.init(points: curve([(1, 3, 10)], every: 15, error: 0.001)))
        #expect((report.errorsTooSmallBy ?? 0) > 5 && report.errorsGiven)
        #expect(report.state == .conclusion && report.fold == 3)
    }

    @Test("One point, equal values and a dense scan give an answer without failing")
    func extremes() throws {
        #expect(try SymmetryReport(points("0:1")).state == .cannotJudge)
        #expect(try SymmetryReport(points("0:0, 30:0, 60:0, 90:0, 120:0, 150:0, 180:0")).state == .cannotJudge)
        #expect(try SymmetryReport(.init(points: (0..<12).map { .init(angleDeg: Double($0) * 30, value: 7) })).kind == .flat)
        let scan = try SymmetryReport(.init(points: curve([(1, 2, 20)], every: 5)))
        #expect(scan.state == .conclusion && scan.fold == 2)
    }

    // MARK: Half a turn

    /// The values of a made-up response of order `order` in the current, for every component of its tensor, read across the current.
    func hallResponse(order: Int, at degrees: Double) -> Double {
        let angle = degrees * .pi / 180, current = [cos(angle), sin(angle)], leads = [-sin(angle), cos(angle)]
        // Component 0…2^(order+1)−1: one bit for the lead, one for each factor of the current.
        return (0..<(1 << (order + 1))).reduce(0) { sum, component in
            let factors = (1...order).reduce(1.0) { $0 * current[(component >> $1) & 1] }
            return sum + sin(Double(component * component) + 1) * leads[component & 1] * factors
        }
    }

    @Test("The rule the tool sets for a harmonic holds for any response tensor, whatever the crystal is", arguments: 1...3)
    func ruleOfHarmonic(order: Int) throws {
        let outcome = try analysis.run(.init(csv: "angle_deg,value_ohm,harmonic\n0,1,\(order)\n30,2,\(order)"))
        let sign = try #require(outcome.reports.first).summary.contains { $0.contains("数值相同") } ? 1.0 : -1
        for degrees in stride(from: 0.0, to: 180, by: 7) {
            #expect(abs(hallResponse(order: order, at: degrees + 180) - sign * hallResponse(order: order, at: degrees)) < 1e-12)
        }
        #expect(abs(hallResponse(order: order, at: 20)) > 0.1)
    }

    @Test("With the same value after half a turn, the other side is no new direction: 1 and 3-fold go, and no angle beyond 180° is suggested")
    func sameAfterHalfATurn() throws {
        let data = [(30.0, 6.0), (60, 4.0), (90, 9.5), (120, 10.0), (330, 15.0)].map { SymmetryInput.Point(angleDeg: $0.0, value: $0.1) }
        let free = try SymmetryReport(.init(points: data)), ruled = try SymmetryReport(.init(points: data, halfTurn: .same))
        #expect(free.folds.allSatisfy { $0.standing != .notPossible })
        #expect(ruled.folds.filter { $0.standing == .notPossible }.map(\.fold) == [1, 3])
        // 330° is 150°, so only 0° is missing on the usual grid.
        #expect(ruled.nextAngles.new == [0] && ruled.nextAngles.errorsFirst == nil && ruled.angles == 5)
        #expect(free.summary.contains { $0.hasPrefix("角度规则：没有声明") } && ruled.summary.contains { $0.contains("数值相同") && $0.contains("前提是引线跟着电流一起转") })
        // Three directions from both sides stay three, and the next ones are new.
        let both = curve([(1, 2, 20)]).filter { [0, 30, 60, 180, 210, 240].contains($0.angleDeg) }
        let report = try SymmetryReport(.init(points: both, halfTurn: .same))
        #expect(report.state != .conclusion && report.angles == 3 && report.values == 6 && report.nextAngles.new == [90, 120, 150])
        #expect(report.opposites?.count == 3 && report.opposites?.allSatisfy(\.agree) == true)
    }

    @Test("Every 30° from 0° to 150° is all there is: 2-fold is read there, as what the rule brings, and then errors come before finer angles")
    func wholeHalfTurn() throws {
        let half = curve([(1, 2, 20)]).filter { $0.angleDeg < 180 }
        let report = try SymmetryReport(.init(points: half, halfTurn: .same))
        #expect(report.state == .conclusion && report.fold == 2 && abs((report.components.first?.peakDeg ?? 0) - 20) < 2, "\(report.summary)")
        #expect(report.summary.contains { $0.contains("不说明晶体有 2 重轴") })
        let noise = [3.0, 9, 4, 2, 8, 9].enumerated().map { SymmetryInput.Point(angleDeg: Double($0) * 30, value: $1) }
        let open = try SymmetryReport(.init(points: noise, halfTurn: .same))
        #expect(open.state == .cannotJudge && open.nextAngles.errorsFirst == true, "\(open.summary)")
        #expect(open.nextAngles.new.allSatisfy { $0 < 180 } && open.summary.contains { $0.contains("能分清的是每个方向的重复误差") })
    }

    @Test("With the sign changing, only odd fold orders and no constant part: the other side is the same value with the other sign")
    func oppositeAfterHalfATurn() throws {
        func second(_ angle: Double) -> Double { 2 * cos((angle - 40) * .pi / 180) + 0.03 * sin(angle * 9.1) }
        let half = (0..<6).map { SymmetryInput.Point(angleDeg: Double($0) * 30, value: second(Double($0) * 30)) }
        let report = try SymmetryReport(.init(points: half, halfTurn: .opposite))
        #expect(report.state == .conclusion && report.fold == 1, "\(report.summary)")
        #expect(abs((report.components.first?.peakDeg ?? 0) - 40) < 2)
        #expect(report.folds.filter { $0.standing == .notPossible }.map(\.fold) == [2, 4, 6])
        // The same device turned: half of the values from the other side with their own sign give the same curve.
        let turned = half.enumerated().map { $0.offset % 2 == 0 ? $0.element : SymmetryInput.Point(angleDeg: $0.element.angleDeg + 180, value: -$0.element.value) }
        let other = try SymmetryReport(.init(points: turned, halfTurn: .opposite))
        #expect(other.fold == 1 && other.components == report.components)
        // With the wrong rule nothing is concluded from them.
        #expect(try SymmetryReport(.init(points: turned, halfTurn: .same)).state != .conclusion)
        let zero = [0.1, -0.2, 0.15, -0.1, 0.05, -0.12].enumerated().map { SymmetryInput.Point(angleDeg: Double($0) * 30, value: $1, error: 0.2) }
        #expect(try SymmetryReport(.init(points: zero, halfTurn: .opposite)).reason == .withinNoise)
    }

    @Test("Values half a turn apart that the rule calls equal and that differ are a check that failed, never an angle dependence")
    func failedCheck() throws {
        var data = curve([(1, 2, 20)], error: 0.05)
        data[7].value += 1
        let report = try SymmetryReport(.init(points: data, halfTurn: .same))
        let wrong = try #require(report.opposites?.filter { !$0.agree })
        #expect(wrong.map(\.angleDeg) == [30] && wrong.first?.oppositeDeg == 210 && wrong.first?.oppositeValue == SymmetryStatistics.rounded(data[7].value))
        #expect(report.summary.contains { $0.hasPrefix("检查没通过：30° 是") && $0.contains("按规则应该相同") })
        // The other directions tell which side is off, and it is named as it was measured.
        #expect(report.suspects.map(\.angleDeg) == [210] && report.input.points == data)
    }

    @Test("One device for each direction cannot tell the angle from the device; a repeat of it is no second device")
    func devices() throws {
        func named(_ point: SymmetryInput.Point) -> SymmetryInput.Point { var point = point; point.device = "\(Int(point.angleDeg))deg"; return point }
        let round = curve([(1, 2, 20)]).map(named), half = round.filter { $0.angleDeg < 180 }
        let one = try SymmetryReport(.init(points: half + half, halfTurn: .same))
        #expect(one.devices?.single == [0, 30, 60, 90, 120, 150] && one.devices?.largestDifference == nil)
        #expect(one.summary.contains { $0.contains("每个方向只有一个器件") })
        let two = try SymmetryReport(.init(points: round, halfTurn: .same))
        #expect(two.devices?.single == [] && (two.devices?.largestDifference ?? 1) < 0.1 && (two.devices?.betweenDirections ?? 0) > 1)
        // Without a rule 0° and 180° are two directions, each with one device.
        #expect(try SymmetryReport(.init(points: round)).devices?.single.count == 12)
        #expect(try SymmetryReport(.init(points: curve([(1, 2, 20)]))).devices == nil)
        // Devices that differ as much as the directions do.
        let apart = half + half.map { SymmetryInput.Point(angleDeg: $0.angleDeg + 180, value: $0.value + 1.5, device: "other \($0.angleDeg)") }
        let differing = try SymmetryReport(.init(points: apart, halfTurn: .same))
        #expect(differing.state != .conclusion && differing.reason == .repeatsDisagree && differing.summary.contains { $0.contains("还说明不了有角度依赖") }, "\(differing.summary)")
    }

    @Test("From a table: harmonics and temperatures are never mixed, and what half a turn does may not contradict the harmonic")
    func table() throws {
        let outcome = try analysis.run(.init(csv: """
        angle_deg, value_mohm, harmonic, temperature_K, device, note
        0, 1, 3, 30, a, x
        30, 2, 3, 30, b, x
        0, 5, 2, 30, a, x
        30, 6, 2, 30, b, x
        180, 1, 3, 60, a, x
        0, 1, 3, 60, b, x
        """))
        #expect(outcome.reports.map(\.conditions) == [["harmonic 2", "temperature 30 K"], ["harmonic 3", "temperature 30 K"]])
        #expect(outcome.refused.map(\.conditions) == [["harmonic 3", "temperature 60 K"]] && outcome.refused[0].reason.contains("one direction") && outcome.unusedColumns == ["note"])
        #expect(try analysis.run(.init(csv: "angle_deg,value_ohm,harmonic,half_turn\n0,1,2,same\n30,2,2,same")).refused.first?.reason.contains("half_turn says same") == true)
        #expect(try analysis.run(.init(csv: "angle_deg,value_ohm,value_error_ohm\n0,1,0.1\n30,2,")).refused.first?.reason.contains("for every value or for none") == true)
    }
}
