import CryptoKit
import Foundation

/// The answer of the symmetry tool. The same points and the same `toolVersion` always give the same report with the same `id`.
struct SymmetryReport: Codable, Equatable, Sendable {
    struct Fold: Codable, Equatable, Sendable {
        enum Standing: String, Codable, Sendable {
            case found, open, ruledOut
            /// These angles cannot show it at all.
            case notVisible
        }
        var fold: Int
        var standing: Standing
        var support: Double
        /// Only the amplitude along one direction shows at these angles.
        var partlyVisible: Bool
    }

    struct Suspect: Codable, Equatable, Sendable {
        var angleDeg: Double
        var value: Double
        var source: String?
        var reason: SymmetryAnalysis.Suspect.Reason
        var expected: Double?
        var tolerance: Double?
    }

    /// A fold order that would break the rotation found, and how far these data leave it open.
    struct Hidden: Codable, Equatable, Sendable {
        var fold: Int
        /// Probability that it is there.
        var probability: Double
        /// How large it may be, as a share of the largest amplitude found.
        var atMost: Double
    }

    static let schemaName = "spinlab.symmetry/v1"
    /// Raise it with every change that can change an answer.
    static let currentVersion = 2

    var schema = SymmetryReport.schemaName
    var id: String
    var toolVersion = SymmetryReport.currentVersion
    /// The answer in words, for the researcher; to be passed on as it is.
    var summary: [String] = []
    var state: SymmetryVerdict.State
    var kind: SymmetryVerdict.Kind?
    var fold: Int?
    var support: Double
    var reason: SymmetryVerdict.Reason?
    var offset: Double?
    var components: [SymmetryAxes.Component]
    var mirror: SymmetryAxes.Mirror?
    var folds: [Fold]
    /// For a conclusion: what may still be there beside it. A small part that breaks the rotation is easily missed.
    var mayHide: [Hidden]?
    /// Probability that there is no angle dependence.
    var noDependence: Double
    var angles: Int
    var values: Int
    /// Angles left to check the answer with, after its own parameters.
    var spareAngles: Int?
    var errorsGiven: Bool
    var errorsTooSmallBy: Double?
    /// true for a conclusion that the same values without their errors do not give.
    var restsOnErrors: Bool?
    /// How many ways of choosing points were tried.
    var choices: Int
    var suspects: [Suspect]
    var disputedAngles: [Double]
    var nextAngles: SymmetryNextAngles
    var input: SymmetryInput

    /// `points` in the order of `SymmetryInput.checked`.
    init(_ points: [SymmetryInput.Point]) throws {
        let analysis = SymmetryAnalysis(points)
        let (evidence, verdict) = (analysis.evidence, analysis.verdict)
        id = try Self.identity(points)
        (state, kind, fold, reason) = (verdict.state, verdict.kind, verdict.fold, verdict.reason)
        support = Self.rounded(verdict.support)
        let axes = verdict.parts.isEmpty ? nil : SymmetryAxes(evidence, folds: verdict.parts)
        offset = axes.map { Self.rounded($0.offset) }
        components = (axes?.components ?? []).map { part in
            var part = part
            part.amplitude = Self.rounded(part.amplitude)
            part.amplitudeError = part.amplitudeError.map(Self.rounded)
            part.peakDeg = part.peakDeg.map { ($0 * 10).rounded() / 10 }
            part.peakErrorDeg = part.peakErrorDeg.map { ($0 * 10).rounded() / 10 }
            return part
        }
        mirror = axes.map { .init(state: $0.mirror.state, axesDeg: $0.mirror.axesDeg.map { ($0 * 10).rounded() / 10 }) }
        let supports = SymmetryEvidence.candidates.map(evidence.support)
        let strongest = max(supports.max() ?? 0, evidence.flat)
        folds = zip(SymmetryEvidence.candidates, supports).map { fold, support in
            let found = verdict.state == .conclusion && verdict.parts.contains(fold)
            let standing: Fold.Standing = evidence.visible[fold] == 0 ? .notVisible : found ? .found : support <= 0.05 * strongest ? .ruledOut : .open
            return Fold(fold: fold, standing: standing, support: Self.rounded(support), partlyVisible: evidence.visible[fold] == 1)
        }
        mayHide = Self.hidden(beside: verdict, in: evidence)
        noDependence = Self.rounded(evidence.flat)
        angles = evidence.angles.count
        values = evidence.points.count
        spareAngles = verdict.parts.isEmpty ? nil : angles - 1 - SymmetryFit(evidence.used, folds: verdict.parts).rank
        errorsGiven = points[0].error != nil
        errorsTooSmallBy = evidence.errorsTooSmallBy.map(Self.rounded)
        if evidence.errorsHold, verdict.state == .conclusion, verdict.kind != .flat {
            let bare = SymmetryJudge.judge(SymmetryEvidence(evidence.points.map { .init(angleDeg: $0.angleDeg, value: $0.value) }))
            restsOnErrors = bare.state == .conclusion && bare.fold == verdict.fold ? nil : true
        }
        choices = analysis.choices
        suspects = analysis.suspects.map {
            .init(angleDeg: Double($0.point.key) / 1000, value: $0.point.value, source: $0.point.source, reason: $0.reason,
                  expected: $0.expected.map(Self.rounded), tolerance: $0.tolerance.map(Self.rounded))
        }
        disputedAngles = analysis.disputed
        nextAngles = SymmetryNextAngles(analysis, measured: points)
        input = .init(points: points)
        summary = SymmetryWording.lines(self, hiddenAmplitude: verdict.hiddenAmplitude, mean: evidence.mean)
    }

    private static func hidden(beside verdict: SymmetryVerdict, in evidence: SymmetryEvidence) -> [Hidden]? {
        guard verdict.state == .conclusion, let fold = verdict.fold, fold > 1 else { return nil }
        let found = SymmetryFit(evidence.used, folds: verdict.parts)
        let largest = (found.powers.max() ?? 0).squareRoot()
        return evidence.seen.filter { $0 % fold != 0 && !verdict.parts.contains($0) }.compactMap { other in
            let fit = SymmetryFit(evidence.used, folds: verdict.parts + [other])
            let freedom = evidence.used.count - 1 - fit.rank
            guard fit.rank > found.rank, freedom > 0, largest > 0 else { return nil }
            let (x, y) = (1 + 2 * verdict.parts.count, 2 + 2 * verdict.parts.count)
            let times = evidence.errorsHold ? 1.96 : SymmetryStatistics.quantile(0.975, freedom: freedom)
            let error = (max(fit.covariance[x][x], fit.covariance[y][y]) * evidence.noise(of: fit)).squareRoot()
            let atMost = ((fit.powers.last ?? 0).squareRoot() + times * error) / largest
            return Hidden(fold: other, probability: rounded(evidence.present(other)), atMost: rounded(atMost))
        }
    }

    /// Made from the points and the version: who has the id and the points can calculate the whole report again.
    private static func identity(_ points: [SymmetryInput.Point]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = Data("\(schemaName) \(currentVersion) ".utf8) + (try encoder.encode(points))
        return "sym-" + SHA256.hash(data: data).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// Five digits: far more than the data carry, and the same on every machine.
    private static func rounded(_ value: Double) -> Double {
        guard value.isFinite, abs(value) > 1e-12 else { return 0 }
        return Double(String(format: "%.4e", value)) ?? value
    }
}
