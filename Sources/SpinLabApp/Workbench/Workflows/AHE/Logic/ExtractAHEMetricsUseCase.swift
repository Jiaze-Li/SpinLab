import Foundation
import SpinLabDomain

/// Extracts AHE Hc (via shared ascending/descending `HysteresisCoerciveField`) and high-field-plateau R_AHE independently.
struct ExtractAHEMetricsUseCase {

    /// Extracts independent metrics for every parseable series while collecting labels that failed.
    static func extractPartialMetricsPerSeries(
        from series: [WorkbenchPlotSeries]
    ) -> (metrics: [String: AHEExtractedMetric], failedLabels: [String], insufficient: [String]) {
        var result: [String: AHEExtractedMetric] = [:]
        var failedLabels: [String] = []
        var insufficient: [String] = []
        for s in series {
            guard let key = s.sampleID else {
                failedLabels.append(s.label.isEmpty ? "<empty>" : s.label)
                continue
            }
            guard result[key] == nil else { continue }
            guard let extracted = extractSingleSeriesMetrics(s) else {
                insufficient.append(key)
                continue
            }
            result[key] = extracted
        }
        return (result, failedLabels, insufficient)
    }

    /// Returns `nil` only when the series has fewer than two paired points.
    /// Otherwise returns independent `hc` and `rAHE` outcomes with explicit failure reasons.
    static func extractSingleSeriesMetrics(
        _ series: WorkbenchPlotSeries
    ) -> AHEExtractedMetric? {
        guard series.x.count > 1, series.x.count == series.y.count else { return nil }
        let xs = series.x
        let rawYs = series.y

        let hcOutcome = HysteresisCoerciveField.extract(field: xs, loop: rawYs)
        let hc = hcOutcome.value
        let hcReason = hcOutcome.reason

        let hMax = xs.filter(\.isFinite).map { abs($0) }.max() ?? 0.0
        let rAHE: Double?
        let rAHEReason: String?
        if hMax > 0 {
            let satThreshold = 0.8 * hMax
            let topPlateau = zip(xs, rawYs).compactMap { $0.0.isFinite && $0.1.isFinite && $0.0 > satThreshold ? $0.1 : nil }
            let bottomPlateau = zip(xs, rawYs).compactMap { $0.0.isFinite && $0.1.isFinite && $0.0 < -satThreshold ? $0.1 : nil }
            if !topPlateau.isEmpty && !bottomPlateau.isEmpty {
                let value = (Self.median(topPlateau) - Self.median(bottomPlateau)) / 2.0
                if value.isFinite {
                    rAHE = value
                    rAHEReason = nil
                } else {
                    rAHE = nil
                    rAHEReason = "high-field plateau R_AHE is not finite"
                }
            } else {
                rAHE = nil
                rAHEReason = "high-field plateau requires finite points with |H| > 80% of Hmax on both positive and negative sides"
            }
        } else {
            rAHE = nil
            rAHEReason = "high-field plateau requires non-zero finite magnetic field"
        }

        return AHEExtractedMetric(
            hc: hc,
            hcFailureReason: hcReason,
            rAHE: rAHE,
            rAHEFailureReason: rAHEReason
        )
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let n = sorted.count
        return n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2.0
    }
}
