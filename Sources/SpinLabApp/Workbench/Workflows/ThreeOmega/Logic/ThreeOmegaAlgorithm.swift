import SpinLabDomain

/// The version of the 3ω calculation, from the loop preprocessing to α/β: the one place that states it.
/// Raise it in the same change as anything that can alter R_AHE, Hc, α or β for the same input, and add the new numbers to
/// `ThreeOmegaAlgorithmVersionTests`, which fails when the numbers move and the version does not. Results computed before
/// versions were recorded have none and stay unknown.
enum ThreeOmegaAlgorithm {
    static let version = 1

    /// What α/β fitted from these sweeps records about itself. A restored analysis may hold sweeps of an older version, or 2ω
    /// read from X: unless this version computed every sweep, the version and the lock-in signal are unknown.
    static func method(sweeps: [ThreeOmegaFieldSweepResult], extraction: ThreeOmegaV3Method) -> SampleResultMethod {
        let isCurrent = !sweeps.isEmpty && sweeps.allSatisfy { $0.algorithmVersion == version }
        let signal = isCurrent ? ThreeOmegaFieldSweepResult.signalHarmonic(sweeps).map {
            "\($0)ω \(ThreeOmegaStandardReader.component(ofHarmonic: $0).rawValue.uppercased())"
        } : nil
        return SampleResultMethod(extraction: extraction == .highField ? "HFE" : "WA", signal: signal, algorithm: isCurrent ? version : nil)
    }
}
