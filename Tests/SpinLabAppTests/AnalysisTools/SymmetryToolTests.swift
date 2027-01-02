import Foundation
import Testing
@testable import SpinLabApp

/// What the symmetry tool has to say in the cases it was asked for.
@Suite("Symmetry tool")
struct SymmetryToolTests {
    func points(_ text: String, error: Double? = nil) throws -> SymmetryInput { try .parse(text, commonError: error) }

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
        let without = try SymmetryTool.run(points(data))
        #expect(without.state == .leaning && without.kind == .fold && without.fold == 3)
        let with = try SymmetryTool.run(points(data, error: 10))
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
        let clean = try SymmetryTool.run(.init(points: curve([(1, 3, 10)])))
        #expect(clean.kind == .fold && clean.mayHide?.map(\.fold) == [1, 2, 4] && clean.mayHide?.allSatisfy { $0.atMost < 0.05 } == true)
        #expect(clean.restsOnErrors == nil)
        let rough = (0..<12).map { step -> SymmetryInput.Point in
            let angle = Double(step * 30)
            func part(_ fold: Double, _ peak: Double) -> Double { cos(fold * (angle - peak) * .pi / 180) }
            return .init(angleDeg: angle, value: 5 + part(3, 10) + 0.3 * part(1, 25) + 0.15 * sin(angle * 9.1))
        }
        let report = try SymmetryTool.run(.init(points: rough))
        #expect(report.state == .conclusion && report.kind == .mainly && report.fold == 3 && report.components.map(\.fold) == [3])
        let one = try #require(report.mayHide?.first { $0.fold == 1 })
        #expect(one.probability > 0.5 && one.probability < 0.8 && one.atMost > 0.3 && one.atMost < 0.5)
        #expect(report.summary.contains { $0.hasPrefix("可能还有的成分：1 重") })
    }

    @Test("Repeats make the value of an angle surer; they are not further angles")
    func repeatsAreNotAngles() throws {
        let data = curve([(1, 3, 10)], every: 60)
        let once = try SymmetryTool.run(.init(points: data))
        let thrice = try SymmetryTool.run(.init(points: data + data + data))
        #expect(thrice.support == once.support && thrice.state == once.state && thrice.values == 18 && thrice.angles == 6)
        // Errors that hold shrink with the repeats.
        let noisy = curve([(1, 3, 10)], error: 0.6)
        #expect(try SymmetryTool.run(.init(points: noisy + noisy + noisy)).support > SymmetryTool.run(.init(points: noisy)).support)
    }

    @Test("Equal values at 0, 120 and 240 alone show nothing")
    func threeEqualAngles() throws {
        let report = try SymmetryTool.run(points("0:100, 120:90, 240:110", error: 10))
        #expect(report.state == .cannotJudge && report.reason == .tooFewAngles)
        #expect(report.folds.first { $0.fold == 3 }?.standing == .notVisible)
        #expect(report.nextAngles.new.contains(60) || report.nextAngles.new.contains(30))
    }

    @Test("Flat data are reported as no angle dependence, unless the angles could not show a fold order")
    func flat() throws {
        let values = [100.0, 101, 99, 100, 102, 98, 100.5, 99, 101, 100, 99, 101]
        let twelve = try SymmetryTool.run(.init(points: values.enumerated().map { .init(angleDeg: Double($0) * 30, value: $1) }))
        #expect(twelve.state == .conclusion && twelve.kind == .flat && twelve.components.isEmpty)
        let six = try SymmetryTool.run(.init(points: values.prefix(6).enumerated().map { .init(angleDeg: Double($0) * 60, value: $1) }))
        #expect(six.state == .cannotJudge && six.reason == .flatButNotVisible)
    }

    @Test("The other angles tell which repeat is off; it is named and kept")
    func wrongRepeat() throws {
        let data = curve([(1, 3, 10)])
        let again = SymmetryInput.Point(angleDeg: 30, value: data[1].value + 2, source: "second")
        let report = try SymmetryTool.run(.init(points: data + [again]))
        #expect(report.state == .conclusion && report.fold == 3 && report.choices == 1)
        #expect(report.suspects.map(\.source) == ["second"] && report.suspects.first?.reason == .otherAnglesExpectAnotherValue)
        #expect(report.input.points.count == 13 && report.disputedAngles == [30])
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
        let report = try SymmetryTool.run(.init(points: all))
        #expect(report.choices == 8 && report.state != .conclusion)
        #expect(report.state == .candidate || report.reason == .repeatsDisagree)
        #expect(report.nextAngles.repeated == [0, 60, 120])
    }

    @Test("A single value no other angle supports is a suspect; without it the answer is a candidate")
    func badPoint() throws {
        var data = curve([(1, 3, 10)])
        data[5].value += 1.5
        let report = try SymmetryTool.run(.init(points: data))
        #expect(report.state == .candidate && report.fold == 3 && report.choices == 12)
        #expect(report.suspects.map(\.angleDeg) == [150] && report.nextAngles.repeated == [150])
    }

    @Test("Mirror axes: always there for one fold order, shared or missing for two")
    func mirror() throws {
        let one = try SymmetryTool.run(.init(points: curve([(1, 3, 10)])))
        #expect(one.mirror?.state == .alwaysThere && one.mirror?.axesDeg.count == 3)
        #expect(abs((one.mirror?.axesDeg.first ?? 0) - 10) < 1)
        let same = try SymmetryTool.run(.init(points: curve([(1, 2, 10), (0.8, 4, 10)], every: 15, error: 0.03)))
        #expect(same.kind == .fold && same.fold == 2 && same.components.map(\.fold) == [2, 4])
        #expect(same.mirror?.state == .shared && abs((same.mirror?.axesDeg.first ?? 0) - 10) < 1)
        let apart = try SymmetryTool.run(.init(points: curve([(1, 2, 10), (0.8, 4, 25)], every: 15, error: 0.03)))
        #expect(apart.mirror?.state == SymmetryAxes.Mirror.State.none)
    }

    @Test("Two fold orders without a common rotation are no single symmetry")
    func mixed() throws {
        let equal = try SymmetryTool.run(.init(points: curve([(1, 2, 10), (0.8, 3, 25)])))
        #expect(equal.state == .conclusion && equal.kind == .mixed && equal.fold == nil)
        let main = try SymmetryTool.run(.init(points: curve([(1, 3, 10), (0.3, 1, 25)])))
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
        let report = try SymmetryTool.run(.init(points: scan))
        #expect(report.state == .conclusion && report.components.count == item.reference.count)
        for (found, expected) in zip(report.components, item.reference) {
            #expect(found.fold == expected.fold)
            #expect(abs(found.amplitude - expected.size) < 2e-4)
            #expect(abs((found.peakDeg ?? -1) - expected.peak) <= 0.06)
        }
    }

    @Test("Order and full turns of the points change nothing; the id stands for the points")
    func deterministic() throws {
        let data = curve([(1, 3, 10)])
        let first = try SymmetryTool.run(.init(points: data))
        #expect(try SymmetryTool.run(.init(points: data.reversed())) == first)
        #expect(first.id.hasPrefix("sym-") && first.id.count == 12)
        var other = data
        other[0].value += 1e-9
        #expect(try SymmetryTool.run(.init(points: other)).id != first.id)
        // The same signal and offset at any scale is the same symmetry.
        let scaled = try SymmetryTool.run(.init(points: data.map { .init(angleDeg: $0.angleDeg - 360, value: $0.value * 1e-6) }))
        #expect(scaled.fold == 3 && scaled.support == first.support)
    }

    @Test("Errors smaller than the scatter are not believed")
    func errorsTooSmall() throws {
        let report = try SymmetryTool.run(.init(points: curve([(1, 3, 10)], every: 15, error: 0.001)))
        #expect((report.errorsTooSmallBy ?? 0) > 5 && report.errorsGiven)
        #expect(report.state == .conclusion && report.fold == 3)
    }

    @Test("Input that cannot be calculated is refused")
    func refusals() {
        for text in ["", "0", "0:1±x", "a:1", "0:1±0", "0:1±0.1, 30:2", "0:nan"] {
            #expect(throws: SymmetryInput.Refusal.self, "\(text)") { try SymmetryTool.run(points(text)) }
        }
        #expect(throws: Never.self) { try SymmetryTool.run(points("-30:-1.5+-0.1; 30:2±0.1")) }
    }

    @Test("One point, equal values and a dense scan give an answer without failing")
    func extremes() throws {
        #expect(try SymmetryTool.run(points("0:1")).state == .cannotJudge)
        #expect(try SymmetryTool.run(points("0:0, 30:0, 60:0, 90:0, 120:0, 150:0, 180:0")).state == .cannotJudge)
        #expect(try SymmetryTool.run(.init(points: (0..<12).map { .init(angleDeg: Double($0) * 30, value: 7) })).kind == .flat)
        let scan = try SymmetryTool.run(.init(points: curve([(1, 2, 20)], every: 5)))
        #expect(scan.state == .conclusion && scan.fold == 2)
    }
}
