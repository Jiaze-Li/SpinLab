import Foundation
import SpinLabDomain

// MARK: - ZurichLVMLoader
//
// Shared raw-file loader for the Zurich Instruments LVM container format used by IV, 3ω, and
// XY Rotation (Phase 3c migrated IV; Phase 3d migrated 3ω; Phase 3e migrated XY Rotation's LVM
// path — its PPMS .dat path is unrelated and untouched. See the 2026-08-08 MeasurementData/
// Signal architecture audit §8/§11).
//
// File grammar (all three workflows share this container):
//   Line 0:  double-header line (ignored)
//   Line 1:  blank (ignored)
//   Line 2:  "Tableau:" marker
//   Line 3+: tab-separated numeric data rows, 10 or 11 positional columns depending on the
//            source workflow (see minimumColumnCount/maximumColumnCount below), NO header row —
//            there is nothing in the file itself that names a column, so this loader never
//            assigns rawLabel or physicalQuantityID. What each column *means* (current vs
//            voltage vs harmonic) is workflow-specific interpretation, not something this
//            loader can know.
//
// This type knows file grammar only. It performs no physics derivation (no iRms, no Rxy, no
// harmonic/component/x-y assignment, no unit conversion) and does not import or reference any
// IV/ThreeOmega/XYRotation workflow type.

struct ZurichLVMLoader {

    enum LoadError: Error, LocalizedError {
        case markerNotFound(String)
        case noDataRows(URL)

        var errorDescription: String? {
            switch self {
            case .markerNotFound(let path):
                return "LVM marker 'Tableau:' not found in \(path)"
            case .noDataRows(let url):
                return "No data rows found in \(url.lastPathComponent)"
            }
        }
    }

    /// Minimum column width for this shared container across IV/3ω/XY Rotation. 3ω and XY
    /// Rotation only ever read columns 0–9 (10 columns); IV additionally needs an 11th
    /// (Frequency_after) and enforces that requirement itself, at its own interpretation
    /// boundary. The raw loader must not impose IV's stricter requirement on every workflow.
    static let minimumColumnCount = 10

    /// Known upper bound for the currently supported 10/11-column container layouts.
    /// Wider layouts (e.g., 21-column files) are preserved in `LoadedMeasurement.signals` with
    /// a `layout.undeclaredColumns` diagnostic rather than being silently truncated.
    static let maximumColumnCount = 11

    var marker: String = "Tableau:"

    /// Reads `fileURL` and returns a `LoadedMeasurement` with one raw, uninterpreted
    /// `MeasurementColumn` per detected column (10, 11, or wider undeclared layouts —
    /// see `minimumColumnCount` and `maximumColumnCount`). A row is kept as long as it has at
    /// least `columnCount` tab fields; a field that doesn't parse as `Double` becomes `Double.nan`
    /// in that column rather than dropping the whole row.
    func load(fileURL: URL) throws -> LoadedMeasurement {
        let content = try String(contentsOf: fileURL, encoding: .utf8)
        let lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var dataStart: Int?
        var markerIndex: Int?
        for (i, line) in lines.enumerated() {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix(marker) {
                markerIndex = i
                dataStart = i + 1
                break
            }
        }
        let hasTableauMarker = markerIndex != nil
        // Fallback: first line whose first tab-field parses as a Double.
        if dataStart == nil {
            for (i, line) in lines.enumerated() {
                let first = line.components(separatedBy: "\t").first?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                if Double(first) != nil {
                    dataStart = i
                    break
                }
            }
        }
        guard let start = dataStart else {
            throw LoadError.markerNotFound(fileURL.path)
        }

        let headerEnd = markerIndex ?? start
        let rawHeaderLines = lines[..<headerEnd]
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let rawHeaderText = rawHeaderLines.isEmpty ? nil : rawHeaderLines.joined(separator: "\n")
        let headerMeta = Self._parseHeaderMetadata(rawHeaderLines)

        let dataLines = lines[start...].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !dataLines.isEmpty else {
            throw LoadError.noDataRows(fileURL)
        }

        // Column width is data-driven without capping at `maximumColumnCount`, so wider
        // layouts (e.g. 21 columns) are preserved rather than silently truncated.
        // Trailing empty tab fields are excluded from width inference so a stray trailing tab
        // does not manufacture a fake column.
        var fieldCountFrequency: [Int: Int] = [:]
        var maxObservedWidth = 0
        for line in dataLines {
            let parts = line.components(separatedBy: "\t")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let count = Self._effectiveFieldCount(parts)
            if count > maxObservedWidth {
                maxObservedWidth = count
            }
            guard count >= Self.minimumColumnCount else { continue }
            fieldCountFrequency[count, default: 0] += 1
        }
        guard let columnCount = fieldCountFrequency
            .max(by: { lhs, rhs in
                lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key < rhs.key
            })?
            .key
        else {
            throw LoadError.noDataRows(fileURL)
        }

        var columnValues = Array(repeating: [Double](), count: columnCount)
        var diagnostics: [MeasurementDiagnostic] = []

        if columnCount > Self.maximumColumnCount && columnCount != 21 {
            let declaredDesc = headerMeta.declaredColumnNames.isEmpty
                ? "none"
                : "\(headerMeta.declaredColumnNames.count)"
            diagnostics.append(MeasurementDiagnostic(
                code: "layout.unsupportedLayout",
                message: "Detected \(columnCount) data columns (header declares \(declaredDesc), supported for analysis: \(Self.maximumColumnCount)); this layout is not yet supported for scientific analysis or standardization.",
                columnKey: "col\(Self.maximumColumnCount)",
                rowIndex: nil
            ))
        } else if maxObservedWidth > columnCount {
            diagnostics.append(MeasurementDiagnostic(
                code: "layout.unsupportedLayout",
                message: "Detected mixed-width rows up to \(maxObservedWidth) non-empty data columns in a \(columnCount)-column file (supported for analysis: \(Self.maximumColumnCount)); extra non-empty columns cannot be silently truncated or analyzed.",
                columnKey: "col\(columnCount)",
                rowIndex: nil
            ))
        }

        for (lineIndex, line) in dataLines.enumerated() {
            var parts = line.components(separatedBy: "\t")
                            .map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count < columnCount {
                // Keep short rows in place with missing cells stored as NaN (#936).
                diagnostics.append(MeasurementDiagnostic(
                    code: "malformedRow.tooFewFields",
                    message: "Data row \(lineIndex) had \(parts.count) fields, expected \(columnCount); missing fields stored as NaN.",
                    columnKey: nil,
                    rowIndex: lineIndex
                ))
                parts += Array(repeating: "", count: columnCount - parts.count)
            }
            // A stray trailing tab (empty extra fields only) is not worth a diagnostic per row.
            if parts.count > columnCount, parts[columnCount...].contains(where: { !$0.isEmpty }) {
                diagnostics.append(MeasurementDiagnostic(
                    code: "malformedRow.truncated",
                    message: "Data row \(lineIndex) had \(parts.count) fields, expected \(columnCount); extra fields were ignored.",
                    columnKey: nil,
                    rowIndex: lineIndex
                ))
            }

            for i in 0..<columnCount {
                if let value = Double(parts[i]) {
                    columnValues[i].append(value)
                } else {
                    diagnostics.append(MeasurementDiagnostic(
                        code: "field.nonNumeric",
                        message: "Data row \(lineIndex), column \(i): '\(parts[i])' is not a number; stored as NaN.",
                        columnKey: "col\(i)",
                        rowIndex: lineIndex
                    ))
                    columnValues[i].append(Double.nan)
                }
            }
        }

        guard let rowCount = columnValues.first?.count, rowCount > 0 else {
            throw LoadError.noDataRows(fileURL)
        }

        let signals = (0..<columnCount).map { index in
            MeasurementColumn(
                stableSourceKey: "col\(index)",
                rawLabel: nil,
                sourceColumnIndex: index,
                values: columnValues[index],
                sourceUnit: .undeclared,
                physicalQuantityID: nil,
                instrumentChannelLabel: nil
            )
        }

        let rawMetadata = MeasurementRawMetadata(
            rawHeaderText: rawHeaderText,
            firstColumnHeaderName: headerMeta.firstColumnName,
            declaredColumnNames: headerMeta.declaredColumnNames,
            detectedDataColumnCount: columnCount,
            hasTableauMarker: hasTableauMarker
        )

        return LoadedMeasurement(
            sourceFilePath: fileURL.path,
            format: .zurichLVM,
            signals: signals,
            rowCount: rowCount,
            diagnostics: diagnostics,
            rawMetadata: rawMetadata
        )
    }

    // MARK: - Private helpers

    private static func _effectiveFieldCount(_ parts: [String]) -> Int {
        var end = parts.count
        while end > 0 && parts[end - 1].isEmpty {
            end -= 1
        }
        return end
    }

    private static func _parseHeaderMetadata(
        _ headerLines: [String]
    ) -> (firstColumnName: String?, declaredColumnNames: [String]) {
        guard let primary = headerLines.first else {
            return (nil, [])
        }
        let tabParts = primary
            .components(separatedBy: "\t")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        if tabParts.count >= Self.minimumColumnCount {
            return (tabParts.first, tabParts)
        }

        guard let rawLine = headerLines.first, !rawLine.isEmpty else {
            return (nil, [])
        }

        // Split into segments by "is zurich" (case-insensitive) or tab if repeated across segments.
        let segments: [String]
        if rawLine.range(of: "is zurich", options: .caseInsensitive) != nil {
            segments = rawLine
                .replacingOccurrences(of: "is zurich", with: "\t", options: .caseInsensitive)
                .components(separatedBy: "\t")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        } else {
            segments = tabParts
        }

        var firstCol: String?
        var declared: [String] = []
        let knownTokens = [
            "1st X", "1st Y", "1st R", "1st Theta",
            "2nd X", "2nd Y", "2nd R", "2nd Theta",
            "1st R_H", "Frequency_after"
        ]

        for segment in segments {
            guard let firstXRange = segment.range(of: "1st X") else { continue }
            let leading = segment[..<firstXRange.lowerBound]
                .trimmingCharacters(in: .whitespaces)
            if !leading.isEmpty {
                if firstCol == nil { firstCol = leading }
                declared.append(leading)
            }
            var searchStart = firstXRange.lowerBound
            for token in knownTokens {
                if let r = segment.range(of: token, range: searchStart..<segment.endIndex) {
                    declared.append(token)
                    searchStart = r.upperBound
                }
            }
        }
        return (firstCol, declared)
    }
}
