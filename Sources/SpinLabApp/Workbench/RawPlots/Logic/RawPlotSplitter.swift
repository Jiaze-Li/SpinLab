import Foundation

/// Cuts a table where a held condition changes and says which quantity each piece sweeps. A sweep that goes out and back,
/// or repeats, stays one piece: only the quantities that should stay still decide.
enum RawPlotSplitter {
    typealias Quantity = RawPlotTable.Quantity

    struct Segment: Equatable, Sendable {
        var x: Quantity
        var rows: Range<Int>
    }

    struct Result: Equatable, Sendable {
        var segments: [Segment] = []
        /// Rows that belong to no sweep, such as settling points between two conditions.
        var leftover = 0
        /// Rows whose frequency or current jumped for a moment; they stay in their sweep.
        var glitches: [Quantity: Int] = [:]
    }

    static let minimumRows = 5

    static func split(_ table: RawPlotTable) -> Result {
        var held = table.held
        var result = Result()
        for quantity in [Quantity.frequency, .current] {
            guard let values = held[quantity] else { continue }
            let rows = momentaryJumps(values, quantity)
            guard !rows.isEmpty else { continue }
            var masked = values
            for row in rows { masked[row] = .nan }
            held[quantity] = masked
            result.glitches[quantity] = rows.count
        }
        let count = table.rowCount
        var start = 0
        while start < count {
            var best: Segment?
            for x in table.sweepable {
                guard let values = held[x] else { continue }
                let end = reach(from: start, sweeping: x, held: held, count: count)
                guard end > (best?.rows.upperBound ?? 0), sweeps(values[start..<end], x) else { continue }
                best = Segment(x: x, rows: start..<end)
            }
            if let best {
                result.segments.append(best)
                start = best.rows.upperBound
            } else {
                result.leftover += 1
                start += 1
            }
        }
        if result.segments.isEmpty, let short = shortTable(table, held: held) {
            result.segments = [short]
            result.leftover = 0
        }
        return result
    }

    static func median(_ values: [Double]) -> Double? {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    static func tolerance(_ quantity: Quantity, at value: Double) -> Double {
        max(quantity.tolerance.absolute, quantity.tolerance.relative * abs(value))
    }

    /// The first row at which a quantity other than `x` has left the band it started in.
    private static func reach(from start: Int, sweeping x: Quantity, held: [Quantity: [Double]], count: Int) -> Int {
        var end = count
        for (quantity, values) in held where quantity != x {
            var low = Double.nan, high = Double.nan
            for row in start..<end {
                let value = values[row]
                guard value.isFinite else { continue }
                let l = low.isFinite ? min(low, value) : value, h = high.isFinite ? max(high, value) : value
                if h - l > 2 * tolerance(quantity, at: (h + l) / 2) { end = row; break }
                low = l
                high = h
            }
        }
        return end
    }

    /// At least `minimumRows` readings at four clearly different values.
    private static func sweeps(_ values: ArraySlice<Double>, _ x: Quantity) -> Bool {
        let finite = values.filter(\.isFinite)
        guard finite.count >= minimumRows, let typical = median(finite.map(abs)) else { return false }
        let step = 2 * tolerance(x, at: typical)
        return Set(finite.map { ($0 / step).rounded() }).count >= 4
    }

    /// Rows that leave the usual value for fewer than `minimumRows` rows in a row, when they are few.
    private static func momentaryJumps(_ values: [Double], _ quantity: Quantity) -> [Int] {
        guard let usual = median(values) else { return [] }
        let band = tolerance(quantity, at: usual)
        let off = values.indices.filter { values[$0].isFinite && abs(values[$0] - usual) > band }
        guard !off.isEmpty, off.count * 10 <= values.count else { return [] }
        var run = 1
        for (previous, row) in zip(off, off.dropFirst()) {
            run = row == previous + 1 ? run + 1 : 1
            if run >= minimumRows { return [] }
        }
        return off
    }

    /// A stopped measurement with only a few rows is still shown, over the quantity that moved most.
    private static func shortTable(_ table: RawPlotTable, held: [Quantity: [Double]]) -> Segment? {
        guard (2..<minimumRows).contains(table.rowCount) else { return nil }
        let moved = table.sweepable.compactMap { x -> (Quantity, Double)? in
            guard let finite = held[x]?.filter(\.isFinite), finite.count >= 2, let low = finite.min(), let high = finite.max(), high > low,
                  let typical = median(finite.map(abs)) else { return nil }
            return (x, (high - low) / tolerance(x, at: typical))
        }
        return moved.max { $0.1 < $1.1 }.map { Segment(x: $0.0, rows: 0..<table.rowCount) }
    }
}
