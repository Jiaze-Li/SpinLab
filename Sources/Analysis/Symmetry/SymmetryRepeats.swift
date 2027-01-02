import AnalysisCommon
import Foundation

/// The symmetry of all points, with repeats that disagree and points that do not fit. No point is ever deleted: a suspect is
/// named with the reason, and an answer that needs a choice between points is a `candidate`, never a conclusion.
struct SymmetryAnalysis {
    struct Suspect: Equatable, Sendable {
        enum Reason: String, Codable, Sendable {
            /// A repeat of the angle fits what the other angles expect, this value does not.
            case otherAnglesExpectAnotherValue
            /// The best answer needs the other value of this angle.
            case notChosen
            /// The only value of its angle, far from what all other angles expect.
            case farFromTheOtherAngles
        }
        var point: SymmetryInput.Point
        var reason: Reason
        var expected: Double?
        var tolerance: Double?
    }

    /// The points the answer rests on.
    private(set) var evidence: SymmetryEvidence
    private(set) var verdict: SymmetryVerdict
    private(set) var suspects: [Suspect] = []
    /// Angles whose repeats disagree.
    private(set) var disputed: [Double] = []
    /// How many ways of choosing points were tried; the support is already reduced by it.
    private(set) var choices = 1

    /// Without errors, repeats agree when they differ by at most this part of the range of all values.
    private static let agreement = 0.15
    private static let maximumChoices = 64
    /// Of many angles only the ones farthest from the best fit are looked at as outliers.
    private static let outliersTried = 12

    /// The distance between the values; differences are judged against it when there are no errors.
    private(set) var range: Double
    private let halfTurn: SymmetryInput.HalfTurn?

    /// `points` in the order of `SymmetryInput.checked`, and on half a turn when there is a rule for it.
    init(_ points: [SymmetryInput.Point], halfTurn: SymmetryInput.HalfTurn? = nil) {
        self.halfTurn = halfTurn
        evidence = SymmetryEvidence(points, halfTurn: halfTurn)
        verdict = SymmetryVerdict()
        let values = points.map(\.value)
        let range = max((values.max() ?? 0) - (values.min() ?? 0), 0.1 * abs(values.reduce(0, +) / Double(values.count)))
        self.range = range
        let byAngle = Dictionary(grouping: points, by: \.key)
        let keys = byAngle.keys.sorted()
        // Values of one angle in groups that agree among themselves.
        let groups = keys.map { key -> (key: Int, values: [[SymmetryInput.Point]]) in
            var groups: [[SymmetryInput.Point]] = []
            for point in byAngle[key] ?? [] {
                if let last = groups.last?.last, point.value - last.value <= Self.allowed(last, point, range: range) {
                    groups[groups.count - 1].append(point)
                } else {
                    groups.append([point])
                }
            }
            return (key, groups)
        }
        let open = groups.filter { $0.values.count > 1 }
        if open.isEmpty {
            verdict = SymmetryJudge.judge(evidence)
            lookForOutlier(points, keys: keys)
        } else {
            disputed = open.map { Double($0.key) / 1000 }
            // When most angles disagree, choosing among their values would only pick the nicest curve.
            guard open.count * 2 <= keys.count else {
                giveUp()
                return
            }
            settle(open, rest: points.filter { point in !open.contains { $0.key == point.key } }, all: points)
        }
    }

    /// How far two values of one angle may be apart and still agree.
    static func allowed(_ a: SymmetryInput.Point, _ b: SymmetryInput.Point, range: Double) -> Double {
        guard let first = a.error, let second = b.error else { return agreement * range }
        return 3 * (first * first + second * second).squareRoot()
    }

    /// How far a value may be from what a fit to the other points expects.
    private static func tolerance(_ point: SymmetryInput.Point, variance: Double, fit: SymmetryFit, evidence: SymmetryEvidence, probability: Double, known: Double) -> Double {
        let times = evidence.errorsHold ? known : AnalysisNumbers.quantile(probability, freedom: max(fit.freedom, 1))
        let own = point.error.map { $0 * $0 } ?? 1
        return times * (evidence.noise(of: fit) * (variance + own)).squareRoot()
    }

    private mutating func settle(_ open: [(key: Int, values: [[SymmetryInput.Point]])], rest: [SymmetryInput.Point], all: [SymmetryInput.Point]) {
        // 1. The other angles decide by themselves and then tell which repeat is off.
        let others = rest.count >= 3 ? SymmetryEvidence(rest, halfTurn: halfTurn) : nil
        if let others, case let base = SymmetryJudge.judge(others), base.state == .conclusion {
            let fit = others.fit(base.parts)
            var off: [SymmetryInput.Point] = []
            for angle in open {
                let (expected, variance) = fit.expected(at: Double(angle.key) / 1000)
                let found = angle.values.joined().map { point -> Suspect in
                    let tolerance = Self.tolerance(point, variance: variance, fit: fit, evidence: others, probability: 0.995, known: 2.576)
                    return Suspect(point: point, reason: .otherAnglesExpectAnotherValue, expected: expected, tolerance: tolerance)
                }
                let wrong = found.filter { abs($0.point.value - expected) > ($0.tolerance ?? 0) }
                // When no value fits, nothing says which one is off: all stay.
                guard wrong.count < found.count else { continue }
                suspects += wrong
                off += wrong.map(\.point)
            }
            evidence = SymmetryEvidence(Self.without(off, all), halfTurn: halfTurn)
            verdict = SymmetryJudge.judge(evidence)
            if verdict.says(base) {
                // The repeats were chosen to fit, so they may not raise the support.
                verdict.support = min(verdict.support, base.support)
            } else if verdict.state == .conclusion {
                verdict.state = .leaning
                verdict.reason = .repeatsDisagree
            }
            return
        }
        // 2. They cannot: analyse every choice.
        let whole = SymmetryJudge.judge(evidence)
        verdict = whole
        let count = open.reduce(1) { min($0 * $1.values.count, Self.maximumChoices + 1) }
        guard count <= Self.maximumChoices else { return giveUp() }
        var picks: [[SymmetryInput.Point]] = [[]]
        for angle in open { picks = picks.flatMap { pick in angle.values.map { pick + $0 } } }
        let tried = picks.map { pick -> (points: [SymmetryInput.Point], evidence: SymmetryEvidence, verdict: SymmetryVerdict) in
            let left = Self.without(open.flatMap { $0.values.joined() }.filter { !pick.contains($0) }, all)
            let evidence = SymmetryEvidence(left, halfTurn: halfTurn)
            return (left, evidence, SymmetryJudge.judge(evidence))
        }
        if tried.allSatisfy({ $0.verdict.says(whole) }) {
            verdict.support = tried.reduce(whole.support) { min($0, $1.verdict.support) }
            return
        }
        choices = count
        let best = tried.filter { $0.verdict.state != .cannotJudge }.reduce(nil as (points: [SymmetryInput.Point], evidence: SymmetryEvidence, verdict: SymmetryVerdict)?) { best, next in
            guard let best else { return next }
            return next.verdict.support > best.verdict.support + 1e-9 ? next : best
        }
        guard let best else { return giveUp() }
        suspects = Self.without(best.points, all).map { Suspect(point: $0, reason: .notChosen) }
        evidence = best.evidence
        verdict = best.verdict
        verdict.state = .candidate
        verdict.support = best.verdict.support(afterChoices: count)
    }

    private mutating func giveUp() {
        verdict = SymmetryVerdict(reason: .repeatsDisagree)
    }

    /// One angle whose value all others contradict. Leaving it out is a choice among all angles, so it gives at most a candidate.
    private mutating func lookForOutlier(_ points: [SymmetryInput.Point], keys: [Int]) {
        guard keys.count >= 7 else { return }
        var tried = keys
        if keys.count > Self.outliersTried {
            let fit = evidence.fit(evidence.likeliest(1).first?.folds ?? [])
            func miss(_ key: Int) -> Double { points.filter { $0.key == key }.map { abs($0.value - fit.expected(at: $0.angleDeg).value) / ($0.error ?? 1) }.max() ?? 0 }
            let misses = Dictionary(uniqueKeysWithValues: keys.map { ($0, miss($0)) })
            tried = keys.sorted { (-(misses[$0] ?? 0), $0) < (-(misses[$1] ?? 0), $1) }.prefix(Self.outliersTried).sorted()
        }
        var best: (evidence: SymmetryEvidence, verdict: SymmetryVerdict, suspects: [Suspect])?
        for key in tried {
            let others = SymmetryEvidence(points.filter { $0.key != key }, halfTurn: halfTurn)
            let base = SymmetryJudge.first(others)
            guard base.state == .conclusion, base.kind != .flat, base.support > (best?.verdict.support ?? 0) + 1e-9 else { continue }
            let fit = others.fit(base.parts)
            let (expected, variance) = fit.expected(at: Double(key) / 1000)
            let found = points.filter { $0.key == key }.map { point in
                Suspect(point: point, reason: .farFromTheOtherAngles, expected: expected,
                        tolerance: Self.tolerance(point, variance: variance, fit: fit, evidence: others, probability: 0.9995, known: 3.29))
            }
            if found.allSatisfy({ abs($0.point.value - expected) > ($0.tolerance ?? 0) }) { best = (others, base, found) }
        }
        guard let best else { return }
        suspects = best.suspects
        guard verdict.state != .conclusion else { return }
        choices = keys.count
        evidence = best.evidence
        verdict = best.verdict
        verdict.state = .candidate
        verdict.support = best.verdict.support(afterChoices: keys.count)
    }

    /// `all` without these points; of equal points only as many as are named.
    private static func without(_ some: [SymmetryInput.Point], _ all: [SymmetryInput.Point]) -> [SymmetryInput.Point] {
        var left = some
        return all.filter { point in
            guard let index = left.firstIndex(of: point) else { return true }
            left.remove(at: index)
            return false
        }
    }
}
