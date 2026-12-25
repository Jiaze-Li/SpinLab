import SpinLabDomain

/// Labels and readable units of signals drawn as they were recorded (raw-value plots), before any analysis names them.
extension WorkbenchPlotDisplayVocabulary {
    /// The unit that keeps the numbers readable, by the largest value drawn.
    static func rawSignalUnit(isVoltage: Bool, largest: Double) -> String {
        let base = isVoltage ? "V" : "Ω"
        if largest >= 1 || largest == 0 { return base }
        if largest >= 1e-3 { return "m" + base }
        return largest >= 1e-6 || !isVoltage ? "μ" + base : "n" + base
    }

    /// A lock-in voltage: which harmonic and which of the two phases, as far as they are recorded.
    static func rawVoltageLabel(harmonic: Int?, component: SignalComponent?, unit: String) -> String {
        let below = component.map { "_{\($0.rawValue.uppercased())}" } ?? ""
        let above = harmonic.map { "^{\($0)ω}" } ?? ""
        return "math:V\(below)\(above) (\(unit))"
    }
}
