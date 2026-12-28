import Foundation
import SpinLabDomain

/// Whether the component that carries no signal (Y for 1ω and 3ω, X for 2ω) was looked at, and how large its swing is
/// against the signal's. It states a ratio; what a large one means is for the reader to decide.
struct ThreeOmegaPhaseCheck: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        /// There is nothing to compare with; `reason` says why. Never the same as a small ratio.
        case notChecked
        case belowThreshold
        /// The sweep carries the reader's phase warning.
        case aboveThreshold
    }

    /// Ratio from which the reader warns.
    static let warningThreshold = 0.5
    /// A swing up to this many volts is no swing.
    static let flatVolt = 1e-12

    var state: State
    /// The component compared with the signal: "X" or "Y".
    var component: String
    /// Peak-to-peak of `component` divided by peak-to-peak of the signal, over the analysed rows.
    var ratio: Double?
    var threshold = Self.warningThreshold
    var componentSpanVolt: Double?
    var signalSpanVolt: Double?
    /// Rows of the sweep in which `component` has a value; a partly recorded column has fewer than the sweep.
    var points: Int?
    var totalPoints: Int
    var reason: String?

    /// `rows` are the analysed rows of the Dataset and `signal` the signal in them.
    static func of(_ resolved: ResolvedMeasurement, harmonic n: Int, rows: [Int], signal: [Double]) -> Self {
        let component: SignalComponent = SignalComponent.carrying(harmonic: n) == .y ? .x : .y
        let name = component == .x ? "X" : "Y"
        func notChecked(_ why: String, points: Int? = nil) -> Self {
            Self(state: .notChecked, component: name, points: points, totalPoints: rows.count, reason: why)
        }
        let matches: [ResolvedSemanticColumn]
        do {
            matches = try resolved.matchingColumns(.init(quantity: .voltage, role: .transverse, harmonic: .order(n), component: component))
        } catch {
            return notChecked(error.localizedDescription)
        }
        guard let column = matches.first else { return notChecked("the data has no confirmed \(n)ω \(name) column") }
        guard matches.count == 1 else { return notChecked("\(matches.count) columns could be \(n)ω \(name); none is picked") }
        guard column.canonicalUnit == .voltage(.volt) else { return notChecked("the \(n)ω \(name) column is not in volt") }
        let other = rows.compactMap { $0 < column.values.count ? column.values[$0] : nil }.filter(\.isFinite)
        guard other.count >= 2, let low = other.min(), let high = other.max() else {
            return notChecked("fewer than two \(n)ω \(name) readings in the analysed rows", points: other.count)
        }
        guard let signalLow = signal.min(), let signalHigh = signal.max() else { return notChecked("the \(n)ω signal has no value") }
        let span = high - low, signalSpan = signalHigh - signalLow
        return Self(
            state: span > flatVolt && span >= warningThreshold * signalSpan ? .aboveThreshold : .belowThreshold, component: name,
            ratio: signalSpan > 0 ? span / signalSpan : nil, componentSpanVolt: span, signalSpanVolt: signalSpan, points: other.count, totalPoints: rows.count,
            reason: signalSpan > 0 ? nil : "the signal does not change, so there is no ratio"
        )
    }
}
