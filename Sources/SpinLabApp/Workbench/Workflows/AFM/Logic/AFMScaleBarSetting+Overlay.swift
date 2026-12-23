import Foundation

/// Turns the AFM scale bar choice into a heatmap overlay.
extension AFMScaleBarSetting {
    /// Resolves to a physical overlay for a scan of the given full width, or nil when the bar is
    /// off, unresolvable, or does not fit inside the scan.
    func overlay(scanWidthMicrometers: Double) -> HeatmapScaleBarOverlay? {
        let length: Double?
        switch mode {
        case .off: length = nil
        case .auto: length = Self.autoLengthMicrometers(scanWidthMicrometers: scanWidthMicrometers)
        case .manual: length = manualLengthMicrometers
        }
        guard let length, length.isFinite, length > 0, length < scanWidthMicrometers else { return nil }
        return HeatmapScaleBarOverlay(
            lengthInPoints: 0,
            label: Self.label(forMicrometers: length),
            physicalLength: length,
            color: color
        )
    }
}
