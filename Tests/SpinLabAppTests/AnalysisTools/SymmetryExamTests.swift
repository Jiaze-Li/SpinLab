import Foundation
import Testing
@testable import AnalysisSymmetry

/// The exam of the symmetry tool: made-up measurements whose answer is known, and traps where it has to say that it cannot
/// judge. The marks below are the ones it has reached. A change that answers wrong more often, or right less often, fails here:
/// change the tool, not the marks. Marks may only be raised.
@Suite("Symmetry exam")
struct SymmetryExamTests {
    /// The same pseudo-random numbers on every machine (SplitMix64).
    struct Dice {
        var state: UInt64
        mutating func even() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
        }
        mutating func bell() -> Double {
            let size = (-2 * log(1 - even())).squareRoot()
            return size * cos(2 * .pi * even())
        }
    }

    enum Trouble {
        case none, wrongRepeat, badPoint, flat, onlyNoise
        /// Nothing depends on the angle, but every device has its own value, and each was measured three times.
        case devicesDiffer
    }

    struct Question: Sendable {
        var group: String
        var trouble: Trouble
        /// The fold orders in the signal.
        var truth: [Int]
        var angles: Angles
        var noise: Double
        var errors: Bool
        var seed: UInt64
        /// What the caller says half a turn does.
        var halfTurn: SymmetryInput.HalfTurn?
        /// The signal does not obey `halfTurn`: a wrong rule, or the wiring or mounting of some devices is wrong. No answer is right.
        var breaksTheRule = false
        /// The wrong repeat was measured on the other side, half a turn away.
        var repeatsAcross = false

        enum Angles: Sendable { case every(Int), eightOfTwelve, these([Int]) }

        func points() -> [SymmetryInput.Point] {
            var dice = Dice(state: seed &* 7919 &+ 17)
            var degrees: [Int]
            switch angles {
            case let .every(step): degrees = Array(stride(from: 0, to: 360, by: step))
            case let .these(list): degrees = list
            case .eightOfTwelve:
                degrees = Array(stride(from: 0, to: 360, by: 30))
                for _ in 0..<4 { degrees.remove(at: Int(dice.even() * Double(degrees.count))) }
            }
            func point(_ angle: Int, _ value: Double, _ error: Double) -> SymmetryInput.Point {
                .init(angleDeg: Double(angle), value: value, error: errors ? error : nil)
            }
            if trouble == .flat { return degrees.map { point($0, 10 * (1 + noise * dice.bell()), 10 * noise) } }
            if trouble == .onlyNoise { return degrees.map { point($0, dice.bell(), 1) } }
            if trouble == .devicesDiffer {
                let devices = degrees.map { ($0, dice.bell()) }
                return devices.flatMap { angle, value in (0..<3).map { _ in point(angle, value + noise * dice.bell(), noise) } }
            }
            let peaks = truth.map { dice.even() * 360 / Double($0) }
            let sizes = truth.indices.map { $0 == 0 ? 1 : 0.6 + 0.4 * dice.even() }
            let drawn = -3 + 6 * dice.even()
            let offset = halfTurn == .opposite ? 0 : drawn
            var points = degrees.map { angle -> SymmetryInput.Point in
                var signal = 0.0
                for (part, fold) in truth.enumerated() { signal += sizes[part] * cos(Double(fold) * (Double(angle) - peaks[part]) * .pi / 180) }
                return point(angle, offset + signal + noise * dice.bell(), noise)
            }
            guard trouble == .wrongRepeat || trouble == .badPoint else { return points }
            let which = Int(dice.even() * Double(points.count))
            let shift = (1.5 + dice.even()) * (dice.even() < 0.5 ? 1 : -1)
            if trouble == .badPoint {
                points[which].value += shift
            } else {
                var again = points[which]
                again.value += shift
                if repeatsAcross { again.angleDeg += 180 }
                points.append(again)
            }
            return points
        }
    }

    enum Mark { case right, wrong, cannotJudge, leansRight, leansWrong }

    static func mark(_ question: Question) throws -> Mark {
        let report = try SymmetryTool.run(.init(points: question.points(), halfTurn: question.halfTurn))
        guard report.state != .cannotJudge else { return .cannotJudge }
        let found = Set(report.components.map(\.fold)), truth = Set(question.truth)
        let correct: Bool
        switch question.trouble {
        case .flat: correct = report.kind == .flat
        case .onlyNoise, .devicesDiffer: correct = false
        default: correct = !question.breaksTheRule && report.kind != .flat && found == truth
        }
        // A part of the signal these angles cannot show, when the answer itself says so, is not a wrong answer.
        let hidden = Set(report.folds.filter { $0.partlyVisible || $0.standing == .notVisible }.map(\.fold))
        if !correct, !truth.isEmpty, !question.breaksTheRule, found.isSubset(of: truth), truth.subtracting(found).isSubset(of: hidden) { return .cannotJudge }
        if report.state == .conclusion { return correct ? .right : .wrong }
        return correct || report.fold.map(truth.contains) == true ? .leansRight : .leansWrong
    }

    static func questions(seeds: Int) -> [Question] {
        var all: [Question] = []
        func add(_ group: String, trouble: Trouble = .none, _ truth: [Int], _ angles: Question.Angles, _ noise: Double, errors: [Bool] = [false, true]) {
            for given in errors {
                for _ in 0..<seeds {
                    all.append(.init(group: group, trouble: trouble, truth: truth, angles: angles, noise: noise, errors: given, seed: UInt64(all.count)))
                }
            }
        }
        for fold in [1, 2, 3, 4, 6] {
            for noise in [0.1, 0.2] {
                add("every 15°", [fold], .every(15), noise)
                add("every 30°", [fold], .every(30), noise)
                add("every 60°", [fold], .every(60), noise)
                add("8 of 12 angles", [fold], .eightOfTwelve, noise)
            }
            add("one wrong repeat", trouble: .wrongRepeat, [fold], .every(30), 0.1)
            add("one wrong repeat", trouble: .wrongRepeat, [fold], .eightOfTwelve, 0.1)
            add("one bad point", trouble: .badPoint, [fold], .every(30), 0.1)
            add("one bad point", trouble: .badPoint, [fold], .eightOfTwelve, 0.1)
            add("trap: 3 to 5 angles", [fold], .these([0, 120, 240]), 0.1)
            add("trap: 3 to 5 angles", [fold], .these([0, 30, 60, 90]), 0.1)
            add("trap: 3 to 5 angles", [fold], .these([30, 60, 90, 120, 330]), 0.1)
        }
        for step in [30, 60] {
            add("trap: no angle dependence", trouble: .flat, [], .every(step), 0.02)
            add("trap: only noise", trouble: .onlyNoise, [], .every(step), 1)
        }
        add("trap: no angle dependence", trouble: .flat, [], .eightOfTwelve, 0.03)
        add("trap: only noise", trouble: .onlyNoise, [], .eightOfTwelve, 1)
        add("trap: only noise", trouble: .onlyNoise, [], .these([0, 30, 60, 90, 120, 150, 180]), 1)
        for pair in [[2, 3], [1, 3], [2, 4], [3, 4]] {
            add("trap: two mixed", pair, .every(30), 0.1)
            add("trap: two mixed", pair, .every(60), 0.1)
            add("trap: two mixed", pair, .eightOfTwelve, 0.1)
            add("trap: two mixed", pair, .these([0, 30, 60, 90, 120, 150, 180]), 0.1)
        }
        for step in [30, 15] { add("trap: devices differ, 3 repeats each", trouble: .devicesDiffer, [], .every(step), 0.03) }
        add("trap: devices differ, 3 repeats each", trouble: .devicesDiffer, [], .eightOfTwelve, 0.03)
        for rule in SymmetryInput.HalfTurn.allCases { addRule(rule, seeds: seeds, to: &all) }
        return all
    }

    /// Questions about a quantity whose change by half a turn is known, like a Hall resistance: six directions of 30° are all there are.
    private static func addRule(_ rule: SymmetryInput.HalfTurn, seeds: Int, to all: inout [Question]) {
        func add(_ group: String, trouble: Trouble = .none, _ truth: [Int], _ angles: Question.Angles, _ noise: Double, breaks: Bool = false, across: Bool = false) {
            for given in [false, true] {
                for _ in 0..<seeds {
                    all.append(.init(
                        group: "\(rule.rawValue): \(group)", trouble: trouble, truth: truth, angles: angles, noise: noise, errors: given, seed: UInt64(all.count),
                        halfTurn: rule, breaksTheRule: breaks, repeatsAcross: across
                    ))
                }
            }
        }
        let half = Question.Angles.these([0, 30, 60, 90, 120, 150]), fine = Question.Angles.these(Array(stride(from: 0, to: 180, by: 15)))
        let threeTwice = Question.Angles.these([0, 30, 60, 180, 210, 240])
        let folds = rule == .same ? [2, 4, 6] : [1, 3]
        for fold in folds {
            for noise in [0.1, 0.2] {
                add("0° to 150°, every 30°", [fold], half, noise)
                add("all round, every 30°", [fold], .every(30), noise)
                add("0° to 165°, every 15°", [fold], fine, noise)
            }
            add("one wrong repeat", trouble: .wrongRepeat, [fold], half, 0.1)
            add("one wrong repeat", trouble: .wrongRepeat, [fold], half, 0.1, across: true)
            add("one wrong repeat", trouble: .wrongRepeat, [fold], fine, 0.1, across: true)
            add("one bad point", trouble: .badPoint, [fold], fine, 0.1)
            add("trap: three directions from both sides", [fold], threeTwice, 0.1)
        }
        for (index, first) in folds.enumerated() {
            for second in folds.dropFirst(index + 1) { for angles in [.every(30), half, fine] { add("trap: two mixed", [first, second], angles, 0.1) } }
        }
        if rule == .same { for angles in [half, .every(30), fine] { add("trap: no angle dependence", trouble: .flat, [], angles, 0.02) } }
        for angles in [half, .every(30), fine, threeTwice] { add("trap: only noise", trouble: .onlyNoise, [], angles, 1) }
        for angles in [half, .every(30), fine] { add("trap: devices differ, 3 repeats each", trouble: .devicesDiffer, [], angles, 0.03) }
        for fold in rule == .same ? [1, 3] : [2, 4, 6] {
            for angles in [.every(30), .every(15), threeTwice] { add("trap: the signal breaks the rule", [fold], angles, 0.1, breaks: true) }
        }
    }

    /// Least right and most wrong answers of each group, for 4 seeds.
    static let marks: [String: (right: Int, wrong: Int)] = [
        "every 15°": (80, 0),
        "every 30°": (76, 0),
        "every 60°": (26, 0),
        "8 of 12 angles": (64, 0),
        "one wrong repeat": (63, 0),
        "one bad point": (6, 0),
        "trap: 3 to 5 angles": (5, 0),
        "trap: no angle dependence": (14, 0),
        "trap: only noise": (0, 0),
        "trap: two mixed": (41, 0),
        "trap: devices differ, 3 repeats each": (0, 0),
        "same: 0° to 150°, every 30°": (40, 0),
        "same: all round, every 30°": (39, 0),
        "same: 0° to 165°, every 15°": (48, 0),
        "same: one wrong repeat": (37, 0),
        "same: one bad point": (9, 0),
        "same: trap: three directions from both sides": (0, 0),
        "same: trap: two mixed": (24, 0),
        "same: trap: no angle dependence": (20, 0),
        "same: trap: only noise": (0, 0),
        "same: trap: devices differ, 3 repeats each": (0, 0),
        "same: trap: the signal breaks the rule": (0, 0),
        "opposite: 0° to 150°, every 30°": (29, 0),
        "opposite: all round, every 30°": (28, 0),
        "opposite: 0° to 165°, every 15°": (32, 0),
        "opposite: one wrong repeat": (33, 0),
        "opposite: one bad point": (9, 0),
        "opposite: trap: three directions from both sides": (0, 0),
        "opposite: trap: two mixed": (8, 0),
        "opposite: trap: only noise": (0, 0),
        "opposite: trap: devices differ, 3 repeats each": (0, 0),
        "opposite: trap: the signal breaks the rule": (0, 0),
    ]

    @Test("The tool reaches its marks and claims nothing in the traps")
    func exam() throws {
        let questions = Self.questions(seeds: 4)
        nonisolated(unsafe) var results = [Mark?](repeating: nil, count: questions.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: questions.count) { index in
            let mark = try? Self.mark(questions[index])
            lock.withLock { results[index] = mark }
        }
        var table: [String: [Mark: Int]] = [:]
        for (question, mark) in zip(questions, results) { table[question.group, default: [:]][try #require(mark), default: 0] += 1 }
        #expect(Set(table.keys) == Set(Self.marks.keys))
        for (group, counts) in table.sorted(by: { $0.key < $1.key }) {
            let (right, wrong) = (counts[.right] ?? 0, counts[.wrong] ?? 0)
            print("[symmetry-exam] \(group): \(counts.values.reduce(0, +)) questions, right \(right), wrong \(wrong), cannot judge \(counts[.cannotJudge] ?? 0), leaning right \(counts[.leansRight] ?? 0), leaning wrong \(counts[.leansWrong] ?? 0)")
            let reached = Self.marks[group]
            #expect(reached != nil && right >= reached?.right ?? .max && wrong <= reached?.wrong ?? -1, "\(group): right \(right), wrong \(wrong), the marks are \(String(describing: reached))")
        }
    }
}
