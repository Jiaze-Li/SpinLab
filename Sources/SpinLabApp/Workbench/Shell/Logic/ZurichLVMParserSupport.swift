import Foundation

// MARK: - ZurichLVMParserSupport
//
// Stateless helpers shared by the Zurich-LVM workflow parsers (IV, 3ω, XY Rotation) over the
// format-agnostic `ZurichLVMLoader`. Keeps `ZurichLVMLoader` limited to raw file grammar (no
// physics derivation, no workflow-specific error types) while preventing duplicated definitions
// such as I_rms from silently drifting between workflows.
enum ZurichLVMParserSupport {
    /// Derives `I_rms = mean(col1[i] / col9[i])` over the first `averagingRows` *valid* rows
    /// (where `col9[i] != 0` and both `col1[i]` and `col9[i]` are finite).
    ///
    /// Both 3ω (`V¹ω_X / R_H`) and XY Rotation (`1st X / 1st R_H`) share this physical definition
    /// and valid-ratio window so malformed rows preserved as `NaN` by `ZurichLVMLoader` do not
    /// starve the average of real samples. Returns `nil` when no valid ratio is found.
    static func deriveIRms(col1: [Double], col9: [Double], averagingRows: Int) -> Double? {
        var iRmsSum = 0.0
        var iRmsCount = 0
        let rowCount = min(col1.count, col9.count)
        for i in 0..<rowCount {
            guard iRmsCount < averagingRows else { break }
            guard col9[i] != 0, col1[i].isFinite, col9[i].isFinite else { continue }
            iRmsSum += col1[i] / col9[i]
            iRmsCount += 1
        }
        guard iRmsCount > 0 else { return nil }
        return iRmsSum / Double(iRmsCount)
    }

    /// Maps a `ZurichLVMLoader.LoadError` into a workflow parser's own error type without
    /// coupling the workflows to each other.
    static func mapLoadError<ParserError>(
        _ error: ZurichLVMLoader.LoadError,
        markerNotFound: (String) -> ParserError,
        noDataRows: (URL) -> ParserError
    ) -> ParserError {
        switch error {
        case .markerNotFound(let path):
            return markerNotFound(path)
        case .noDataRows(let url):
            return noDataRows(url)
        }
    }

    /// Extracts a bare temperature token in Kelvin from a filename stem, e.g. `"80K"`, `"170K"`,
    /// or `"4.999K"` bounded by start/end or `_`/whitespace.
    ///
    /// Used by IV and XY Rotation. ThreeOmega intentionally keeps its own `T_`-prefixed pattern
    /// (`T_<value>[ ]K`) separate.
    static func parseTemperatureToken(stem: String) -> Double? {
        let pattern = #"(?:^|[_\s])(\d+(?:\.\d+)?)\s*K(?:[_\s]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
              let range = Range(match.range(at: 1), in: stem),
              let value = Double(stem[range])
        else { return nil }
        return value
    }
}
