import Foundation

/// Objective single-source calculations for raw-value plots: ΔR, Hc, scatter, MR% (R(0) interpolation), and I-V OLS linear fit.
/// Reuses `ThreeOmegaFitUseCase`, `ThreeOmegaLoopExtraction`, and `LinearBackgroundCorrection`; no review judgements (#936).
enum RawPlotLoop {
    /// - Parameter currentA: the excitation a voltage is divided by; nil keeps the signal in its own unit.
    static func measure(field: [Double], values: [Double], isVoltage: Bool, currentA: Double?) -> RawPlotRecord.Loop {
        let current = isVoltage ? currentA.flatMap { $0.isFinite && $0 != 0 ? $0 : nil } : 1
        let scale = 1 / (current ?? 1)
        let middle = ((values.max() ?? 0) + (values.min() ?? 0)) / 2
        var loop = RawPlotRecord.Loop(unit: isVoltage && current == nil ? "V" : "Ω", centre: middle)
        let scatter = scatter(values).map { $0 * abs(scale) }
        loop.scatter = scatter
        let corrected = ThreeOmegaFitUseCase().correctedLoop(field: field, values: values)
        if case let .value(hc) = ThreeOmegaLoopExtraction.coerciveField(field: field, loop: corrected), hc.isFinite {
            loop.hcT = hc
        }
        switch ThreeOmegaLoopExtraction.windowAverage(field: field, loop: corrected) {
        case let .value(height) where height.isFinite:
            loop.height = height * scale
            // The two branches are 2·ΔR apart.
            if let scatter, scatter > 0 { loop.ratio = abs(2 * height * scale) / scatter }
        case .value: loop.absent = "the window average is not a number"
        case let .absent(reason): loop.absent = reason
        }
        return loop
    }

    /// Computes MR (%) = 100 * (R(H) - R(0)) / R(0) using the mean of up (`dH > 0`) and down (`dH < 0`) branches linearly interpolated at H = 0.
    static func mrPercent(field: [Double], values: [Double]) -> (r0: Double, percent: [Double])? {
        guard field.count >= 2, field.count == values.count else { return nil }
        func interpolateZero(_ points: [(Double, Double)]) -> Double? {
            guard points.count >= 2 else { return nil }
            for i in 1..<points.count {
                let (xa, ya) = points[i - 1], (xb, yb) = points[i]
                guard xa.isFinite, ya.isFinite, xb.isFinite, yb.isFinite else { continue }
                if xa == 0 { return ya }
                if xb == 0 { return yb }
                if (xa < 0 && xb > 0) || (xb < 0 && xa > 0) {
                    return ya + ((yb - ya) * (0 - xa)) / (xb - xa)
                }
            }
            return nil
        }
        var up: [(Double, Double)] = []
        var down: [(Double, Double)] = []
        for i in 1..<field.count {
            let dx = field[i] - field[i - 1]
            if dx > 0 {
                if up.isEmpty { up.append((field[i - 1], values[i - 1])) }
                up.append((field[i], values[i]))
            } else if dx < 0 {
                if down.isEmpty { down.append((field[i - 1], values[i - 1])) }
                down.append((field[i], values[i]))
            }
        }
        var r0Samples: [Double] = []
        if let u = interpolateZero(up), u.isFinite { r0Samples.append(u) }
        if let d = interpolateZero(down), d.isFinite { r0Samples.append(d) }
        if r0Samples.isEmpty, let any = interpolateZero(Array(zip(field, values))), any.isFinite {
            r0Samples.append(any)
        }
        guard !r0Samples.isEmpty else { return nil }
        let r0 = r0Samples.reduce(0, +) / Double(r0Samples.count)
        guard r0.isFinite, r0 != 0 else { return nil }
        let percent = values.map { 100.0 * ($0 - r0) / r0 }
        guard percent.allSatisfy(\.isFinite) else { return nil }
        return (r0, percent)
    }

    /// Computes ordinary least-squares fit (`y = slope * x + intercept`) for finite I-V points.
    static func ivLinearFit(current: [Double], values: [Double]) -> RawPlotRecord.LinearFit? {
        guard current.count == values.count else { return nil }
        var xs: [Double] = [], ys: [Double] = []
        for (x, y) in zip(current, values) where x.isFinite && y.isFinite {
            xs.append(x)
            ys.append(y)
        }
        guard xs.count >= 2, let (slope, intercept) = LinearBackgroundCorrection.linearSlopeAndIntercept(x: xs, y: ys),
              slope.isFinite, intercept.isFinite else { return nil }
        return RawPlotRecord.LinearFit(slope: slope, intercept: intercept)
    }

    /// Standard deviation of one reading, from how far each lies off the line between its neighbours. The median ignores
    /// the few points where the loop switches.
    static func scatter(_ values: [Double]) -> Double? {
        guard values.count >= 5 else { return nil }
        // In typed steps: as one expression it is too much for the compiler on a GitHub Mac.
        let bends: [Double] = (1..<(values.count - 1)).map { (row: Int) -> Double in
            let doubled: Double = 2 * values[row]
            return abs(values[row - 1] - doubled + values[row + 1])
        }
        return RawPlotSplitter.median(bends).map { 1.4826 * $0 / 6.0.squareRoot() }
    }
}
