/// What two devices measured under one condition differ by. Numbers only: no threshold, no score, and repeats are never averaged.
extension ThreeOmegaSampleComparison {

    /// `to` minus `from` over every pair of their sweeps in the group: one pair when each device was measured once, else the
    /// range the repeats span.
    struct DeviceDifference: Sendable, Hashable {
        var from: String
        var to: String
        var pairs: Int
        var lowest: Double
        var highest: Double
        /// The difference divided by the larger magnitude of the pair (so −2…2); nil when every pair is zero.
        var relativeLowest: Double?
        var relativeHighest: Double?
        /// Pairs whose two values have opposite signs.
        var oppositeSignPairs: Int
    }

    /// A difference as a fraction of the larger of the two magnitudes; nil when both are zero.
    static func relativeDifference(_ to: Double, _ from: Double) -> Double? {
        let larger = max(abs(to), abs(from))
        return larger > 0 ? (to - from) / larger : nil
    }
}

extension ThreeOmegaSampleComparison.Group {
    /// Every two devices of the group, in ascending angle (devices without an angle last).
    var deviceDifferences: [ThreeOmegaSampleComparison.DeviceDifference] {
        var seen = Set<String>()
        let devices = points.sorted { ($0.angle ?? .infinity, $0.device) < ($1.angle ?? .infinity, $1.device) }
            .compactMap { seen.insert($0.device).inserted ? $0.device : nil }
        let values = Dictionary(grouping: points, by: \.device).mapValues { $0.map(\.value) }
        return devices.enumerated().flatMap { index, from in
            devices.dropFirst(index + 1).compactMap { to in
                let pairs = (values[from] ?? []).flatMap { a in (values[to] ?? []).map { (a, $0) } }
                let differences = pairs.map { $0.1 - $0.0 }
                guard let lowest = differences.min(), let highest = differences.max() else { return nil }
                let relative = pairs.compactMap { ThreeOmegaSampleComparison.relativeDifference($0.1, $0.0) }
                return .init(
                    from: from, to: to, pairs: pairs.count, lowest: lowest, highest: highest, relativeLowest: relative.min(),
                    relativeHighest: relative.max(), oppositeSignPairs: pairs.filter { $0.0 * $0.1 < 0 }.count
                )
            }
        }
    }
}
