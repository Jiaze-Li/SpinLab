// 3ω scaling points, fit ranges and segments.
import Foundation
import SpinLabDomain

struct ThreeOmegaScalingPoint: Codable, Hashable, Sendable {
    var temperatureK: Double
    // X-axis: σ²_xx(T)  (S/m)²
    // Formula: σ_xx = 1 / ρ_xx
    // Formula: ρ_xx = Rxx(T) × (d_m × L_xy_m / L_xx_m)
    var sigma2xx: Double
    // Y-axis: E^(3ω)_AHE / ( E_xx(T)³ × σ_xx(T) )
    // Formula: E^(3ω)_AHE = V^(3ω)_AHE / L_xy_m
    // Formula: E_xx = I_rms × Rxx(T) / L_xx_m
    // NOTE: denominator uses E_xx to the POWER of 3, not "third harmonic"
    var scalingY: Double
    /// Field-sweep file this point was computed from. Nil in results saved before it was recorded.
    var sourceFilePath: String? = nil
}

/// One independent temperature range submitted for linear fitting.
/// tLo/tHi are session-only; nil means "use data boundary".
struct ThreeOmegaFitRange: Codable, Hashable, Sendable, Identifiable {
    var id: UUID = UUID()
    var tLo: Double?   // nil = data T_min
    var tHi: Double?   // nil = data T_max
}

/// Result of one independent linear fit Y = α·σ²_xx + β on a temperature sub-range.
struct ThreeOmegaScalingSegment: Codable, Hashable, Sendable, Identifiable {
    let id: UUID
    let tLo: Double
    let tHi: Double
    // Formula: Y = α × σ²_xx + β
    // β → Berry curvature quadrupole Q_xxz (intrinsic, main physical result)
    // α → extrinsic skew-scattering contribution
    let alpha: Double
    let beta: Double
    let rSquared: Double
    let pointCount: Int
    /// σ²_xx values (S/m)² for points that participated in this fit.
    /// Used by the renderer to determine the x-range of the fit line.
    let participatingXValues: [Double]
}

struct ThreeOmegaScalingResult: Codable, Hashable, Sendable {
    var points: [ThreeOmegaScalingPoint]
    var segments: [ThreeOmegaScalingSegment]
    var warnings: [String] = []
    /// RT measurement that supplied Rxx(T) for this result. Nil when not recorded.
    var rtSourceFilePath: String? = nil
    var rtChannelID: String? = nil
    /// Standard-Library run only: the device fitted, the dimensions used (with where each came from) and the
    /// device the RT curve was recorded for. Kept so a written α/β can say what it was computed with.
    var device: String? = nil
    var dimensions: EffectiveDeviceDimensions? = nil
    var rtDevice: String? = nil
    /// How α/β was computed; stored with a saved value. nil in results saved before this was recorded.
    var method: SampleResultMethod? = nil

    mutating func recordStandard(_ plan: ThreeOmegaStandardScalingPlan?, rt: ThreeOmegaRTResult) {
        guard let plan else { return }
        device = plan.device
        dimensions = plan.dimensions
        rtDevice = rt.device
    }

    /// True when there is exactly one segment and it covers every computed point.
    /// Drives the compact (legacy) display format in the results panel.
    func isSingleFullRange() -> Bool {
        segments.count == 1 && segments[0].pointCount == points.count
    }
}
