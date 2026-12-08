import Foundation

/// Display interpolation mode for heatmap rendering. Display-only — never applied to
/// stored scientific data (e.g. CanonicalRSMDataset, raw detector values).
enum HeatmapInterpolationMode: String, Hashable, Sendable {
    case nearest
    /// Smooths in log10(z + 1) space (rather than raw intensity) before upsampling, so a
    /// few extremely high Bragg-peak pixels no longer dominate the smoothing kernel and
    /// produce abrupt yellow-red boundaries. Colors are then mapped linearly over the
    /// already-log-transformed values; the colorbar displays the original intensity as
    /// power-of-ten tick labels. The preferred publication-style smoothing path.
    case logSpaceGaussian1p5x
}

extension HeatmapInterpolationMode: Codable {
    /// Legacy packs may contain the retired "logSpaceGaussian2x", "gaussianUpsample2x",
    /// "bilinear", or "gaussianLight" raw values (all superseded by
    /// logSpaceGaussian1p5x, which smooths in log-intensity space instead of raw
    /// intensity — more suitable for sharp RSM diffraction peaks — at a more
    /// conservative strength). All four map forward to logSpaceGaussian1p5x; any other
    /// unrecognized or missing value falls back to nearest rather than throwing, so old
    /// packs never fail to decode.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try? container.decode(String.self)
        switch raw {
        case HeatmapInterpolationMode.nearest.rawValue:
            self = .nearest
        case HeatmapInterpolationMode.logSpaceGaussian1p5x.rawValue, "logSpaceGaussian2x", "gaussianUpsample2x", "bilinear", "gaussianLight":
            self = .logSpaceGaussian1p5x
        default:
            self = .nearest
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
