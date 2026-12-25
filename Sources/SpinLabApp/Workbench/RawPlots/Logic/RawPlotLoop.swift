import Foundation

/// The size of one recorded loop, for sorting and labelling the overview: ΔR and how it compares with the scatter of the
/// readings. ΔR is the window average of the 3ω analysis (`ThreeOmegaLoopExtraction`) on the loop corrected as every
/// analysis corrects it; nothing else is computed here and no loop is left out for its scatter.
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
