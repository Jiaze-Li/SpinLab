import Foundation

/// What one set of points says about the rotation symmetry, before repeats and outliers are considered.
package struct SymmetryVerdict: Equatable, Sendable {
    package enum State: String, Codable, Sendable {
        /// The data settle it.
        case conclusion
        /// The likeliest answer, without enough evidence.
        case leaning
        /// An answer that holds only if some measured points are left out.
        case candidate
        case cannotJudge
    }

    enum Kind: String, Codable, Sendable {
        /// The values repeat with one rotation.
        case fold
        /// One fold order has the main share, others are there too and break it.
        case mainly
        /// Several fold orders without a main one and without a common rotation.
        case mixed
        /// No angle dependence.
        case flat
    }

    enum Reason: String, Codable, Sendable {
        case tooFewAngles, arcTooShort, restsOnOneAngle, flatButNotVisible, notSeparated, repeatsDisagree, withinNoise
    }

    var state = State.cannotJudge
    var kind: Kind?
    var fold: Int?
    /// The fold orders found in the data.
    var parts: [Int] = []
    /// Probability of the answer among the ones considered.
    var support = 0.0
    var reason: Reason?
    /// The angle the answer hangs on (`restsOnOneAngle`).
    var pivot: Double?
    /// The largest amplitude that could hide in the scatter (`flat`).
    var hiddenAmplitude: Double?

    func says(_ other: SymmetryVerdict) -> Bool { state == .conclusion && other.state == .conclusion && kind == other.kind && fold == other.fold }

    /// Odds divided by the number of choices that were tried to get here.
    func support(afterChoices count: Int) -> Double { support / (support + (1 - support) * Double(count)) }
}

enum SymmetryJudge {
    static let sure = 0.8
    static let likely = 0.5
    /// Angles a conclusion needs beyond the ones its own parameters use up.
    static let spareAngles = 3
    /// A fold order counts as seen only when the angles reach over this part of its period.
    static let periodSeen = 0.75
    private static func reached(_ fold: Int, in evidence: SymmetryEvidence) -> Bool {
        let needed = periodSeen * 360 / Double(fold)
        // With the sign changing, half a turn shows the whole curve.
        return evidence.arc >= (evidence.constant ? needed : min(needed, periodSeen * evidence.turn)) - 1e-9
    }
    /// "No angle dependence" allows a hidden amplitude up to this part of the mean.
    static let flatLimit = 0.1
    /// Above this many angles no single one can carry the result.
    private static let manyAngles = 24

    /// A conclusion must not rest on one angle: without any single one its parts have to stay the likelier answer.
    static func judge(_ evidence: SymmetryEvidence) -> SymmetryVerdict {
        var verdict = first(evidence)
        let angles = evidence.angles
        guard verdict.state == .conclusion, verdict.kind != .flat, angles.count <= manyAngles, angles.count >= 7 || verdict.parts.count > 1 else { return verdict }
        for angle in angles {
            let key = SymmetryInput.Point(angleDeg: angle, value: 0).key
            let without = SymmetryEvidence(evidence.points.filter { $0.key != key }, halfTurn: evidence.halfTurn)
            let holds = (verdict.fold.map { without.support($0) >= likely } ?? true)
                && (verdict.parts.count == 1 || verdict.parts.allSatisfy { without.present($0) >= likely })
            guard holds else {
                verdict.state = .leaning
                verdict.reason = .restsOnOneAngle
                verdict.pivot = angle
                return verdict
            }
        }
        return verdict
    }

    /// The same without the check of every single angle.
    static func first(_ evidence: SymmetryEvidence) -> SymmetryVerdict {
        var verdict = SymmetryVerdict()
        let present = evidence.seen.filter { evidence.present($0) >= sure }
        if !present.isEmpty {
            let fit = evidence.fit(present)
            if let found = answer(present, fit: fit, evidence: evidence) {
                if fit.freedom >= spareAngles, present.allSatisfy({ reached($0, in: evidence) }) { return found }
                verdict.reason = fit.freedom < spareAngles ? .tooFewAngles : .arcTooShort
            }
        } else if evidence.angles.count >= 5, evidence.constant {
            let hidden = evidence.seen.map { fold -> Double in
                let fit = evidence.fit([fold])
                let noise = evidence.errorsHold ? 1 : evidence.scatter / Double(evidence.freedom)
                return fit.powers[0].squareRoot() + 2 * (max(fit.covariance[1][1], fit.covariance[2][2]) * noise).squareRoot()
            }.max() ?? 0
            verdict.hiddenAmplitude = hidden
            if hidden <= flatLimit * abs(evidence.mean), evidence.arc >= periodSeen * evidence.turn {
                guard evidence.seen == evidence.candidates else {
                    verdict.reason = .flatButNotVisible
                    return verdict
                }
                verdict.state = .conclusion
                verdict.kind = .flat
                verdict.support = evidence.flat
                return verdict
            }
        }
        // The smallest fold order wins a tie, so that equal numbers always give the same answer.
        let best = evidence.seen.map { ($0, evidence.support($0)) }.reduce(nil as (Int, Double)?) { best, next in
            guard let best else { return next }
            return next.1 > best.1 + 1e-9 ? next : best
        }
        if let best, best.1 >= likely, evidence.freedom - (evidence.visible[best.0] ?? 0) >= 1 {
            verdict.state = .leaning
            verdict.kind = .fold
            verdict.fold = best.0
            verdict.parts = [best.0]
            verdict.support = best.1
        }
        verdict.reason = verdict.reason ?? (evidence.angles.count < 5 ? .tooFewAngles : !evidence.constant && evidence.flat >= likely ? .withinNoise : .notSeparated)
        return verdict
    }

    /// What the fold orders that are surely present amount to; nil when something else may be there as well.
    private static func answer(_ present: [Int], fit: SymmetryFit, evidence: SymmetryEvidence) -> SymmetryVerdict? {
        guard evidence.explains(fit) else { return nil }
        let common = SymmetryEvidence.common(present)
        let powers = fit.powers, total = powers.reduce(0, +)
        let largest = powers.indices.reduce(0) { powers[$1] > powers[$0] ? $1 : $0 }
        var found = SymmetryVerdict(state: .conclusion, parts: present)
        if common > 1 || present == [1] {
            // More likely than not something else is there too, only not yet which: the rotation does not hold strictly.
            (found.kind, found.fold, found.support) = (evidence.exactly(common) >= likely ? .fold : .mainly, common, evidence.support(common))
        } else if powers[largest] >= SymmetryEvidence.mainShare * total {
            (found.kind, found.fold, found.support) = (.mainly, present[largest], evidence.support(present[largest]))
        } else {
            (found.kind, found.support) = (.mixed, present.map(evidence.present).min() ?? 0)
        }
        return found.support >= sure ? found : nil
    }
}
