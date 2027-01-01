import Foundation
import SpinLabDomain
import SpinLabCore

/// Deterministic completeness checks for Layer-1 conversion (#936): rejects only scans that did not finish, never judging data quality.
enum MeasurementCompleteness {
    enum CheckResult: Equatable, Sendable {
        case complete
        case incomplete(String)
    }

    /// Inbox only. Reject positive evidence of an unfinished measurement. Mapping and
    /// parsing problems still have their own resolution paths. Never infer quality from a repeat.
    static func importIssue(at url: URL, workflowID: String?) -> String? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
        if size == 0 { return "Empty measurement (no data)" }
        let name = url.lastPathComponent
        guard let adapter = StandardizationAdapterRegistry.adapter(
            fileName: name, confirmedWorkflowID: workflowID
        ) as? any MeasurementTableLoadingAdapter else { return nil }
        do {
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            let table = try adapter.load(sourceBytes: bytes, originalFileName: name)
            try MeasurementMappingSelector.requireDataRows(table)
            let config = MeasurementMappingConfiguration.resolve(isolation: IsolatedLaunch.active)
            var context = MeasurementMappingContext(record: nil, effectiveChannels: nil)
            context.workflowID = workflowID
            if config.isEnabled(workflowID: workflowID), case let .loaded(book) = config.loadBook(),
               let profile = try? MeasurementMappingSelector.select(
                   book: book, measurement: table, originalFileName: name,
                   filenameRules: config.filenameRules(), context: context, requestedProfileID: nil
               ) {
                // Apply per-run checks before considering whole-file counts. A mixed file
                // retains its valid runs through the normal slicing path.
                do {
                    _ = try MeasurementStandardizer.standardizeAll(
                        measurement: table, profile: profile, context: context, appliedAt: LibraryAssetService.timestamp()
                    )
                    return nil
                } catch let rejection as StandardizationRejected where rejection.code != "incomplete_scan" {
                    // A mapping may require channels or conditions still awaiting confirmation.
                    // Independent evidence in the instrument file remains usable.
                }
            }
            if case let .incomplete(reason) = checkUnmapped(table) {
                return reason
            }
        } catch let rejection as StandardizationRejected where ["incomplete_scan", "no_data_rows"].contains(rejection.code) {
            return rejection.detail
        } catch {
            AppLogger.shared.warning(.library, "Inbox completeness undetermined, deferring to the regular reader", metadata: [
                "adapter": adapter.adapterID,
                "reason": (error as? StandardizationRejected)?.code ?? String(describing: type(of: error))
            ])
            return nil
        }
        return nil
    }

    static let minimumFieldSweepRows = 5
    static let minimumRotationSpanDeg = 358.0

    /// Checks a mapped table Dataset (or one slice of a `sliceBy` file) against planned point counts or sweep closure.
    static func checkMappedSlice(_ dataset: StandardizedTableDataset, source: LoadedMeasurement) -> CheckResult {
        if let planned = checkPlannedPoints(source) { return planned }
        guard let axis = dataset.columns.first(where: { $0.semantics?.role == .sweepAxis }),
              let quantity = axis.semantics?.quantity else { return .complete }
        switch quantity {
        case .externalMagneticField:
            return checkFieldLoop(axis.values)
        case .rotatorAngle:
            return checkAngleRotation(axis.values)
        default:
            return .complete
        }
    }

    /// Checks a faithful (unmapped) table measurement for planned point counts or field/angle sweep closure.
    static func checkUnmapped(_ measurement: LoadedMeasurement) -> CheckResult {
        if measurement.format == .delimitedText, let planned = checkPlannedPoints(measurement) { return planned }
        switch measurement.format {
        case .zurichLVM:
            guard let first = measurement.signals.first else { return .complete }
            let header = (measurement.rawMetadata?.firstColumnHeaderName ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            if header.hasPrefix("field") { return checkFieldLoop(first.values) }
            if header.hasPrefix("position") { return checkAngleRotation(first.values) }
            return .complete
        case .ppmsDAT:
            func values(_ prefix: String) -> [Double] {
                measurement.signals.first { ($0.rawLabel ?? "").hasPrefix(prefix) }?.values.filter(\.isFinite) ?? []
            }
            func span(_ xs: [Double]) -> Double {
                guard let lo = xs.min(), let hi = xs.max() else { return 0 }
                return hi - lo
            }
            let pos = values("Sample Position")
            let field = values("Magnetic Field")
            let temp = values("Temperature")
            let posSpan = span(pos), fieldSpan = span(field), tempSpan = span(temp)
            if posSpan > 1.0, fieldSpan < 500, tempSpan < 5 { return checkAngleRotation(pos) }
            if fieldSpan > 500, tempSpan < 5, posSpan < 1.0 { return checkFieldLoop(field) }
            return .complete
        default:
            return .complete
        }
    }

    /// Verifies that every loop recorded at least its declared `points_per_loop` rows.
    static func checkPlannedPoints(_ measurement: LoadedMeasurement) -> CheckResult? {
        guard let plannedColumn = measurement.signals.first(where: { $0.rawLabel == "points_per_loop" }) else { return nil }
        let loopColumn = measurement.signals.first(where: { $0.rawLabel == "loop" })
        var counts: [Int: Int] = [:]
        var required: [Int: Int] = [:]
        for row in 0..<measurement.rowCount {
            let planned = plannedColumn.values[row]
            guard planned.isFinite, planned > 0 else { continue }
            let loopID: Int
            if let value = loopColumn?.values[row], value.isFinite {
                loopID = Int(value.rounded())
            } else {
                loopID = 1
            }
            counts[loopID, default: 0] += 1
            required[loopID] = max(required[loopID] ?? 0, Int(planned.rounded()))
        }
        guard !required.isEmpty else { return nil }
        for loopID in required.keys.sorted() {
            let need = required[loopID] ?? 0
            let have = counts[loopID] ?? 0
            if have < need {
                return .incomplete("loop \(loopID) recorded \(have) of \(need) planned points")
            }
        }
        return .complete
    }

    /// Verifies a magnetic-field loop swept to both polarities and returned to its starting end magnitude (or symmetric opposite end).
    static func checkFieldLoop(_ values: [Double]) -> CheckResult {
        let h = values.filter(\.isFinite)
        guard h.count >= minimumFieldSweepRows else {
            return .incomplete("field sweep has only \(h.count) reading(s)")
        }
        guard let lo = h.min(), let hi = h.max(), let first = h.first, let last = h.last else {
            return .incomplete("field sweep has no finite readings")
        }
        let amp = max(abs(lo), abs(hi))
        guard amp > 0, lo < 0, hi > 0 else {
            return .incomplete("field sweep did not visit both positive and negative fields")
        }
        if abs(first) <= 0.05 * amp {
            if hi >= 0.90 * amp && abs(lo) >= 0.90 * amp { return .complete }
            return .incomplete("zero-start field sweep did not reach full range on both polarities")
        }
        let startSide: Double = first > 0 ? 1.0 : -1.0
        let opposite = startSide > 0 ? lo : hi
        if opposite * startSide < 0, last * startSide > 0, abs(last) >= 0.90 * abs(opposite) {
            return .complete
        }
        return .incomplete("field sweep did not return to starting polarity at matching magnitude")
    }

    /// Verifies a rotation scan spanned a full 360° (allowing a small final-step gap).
    static func checkAngleRotation(_ values: [Double]) -> CheckResult {
        let angles = values.filter(\.isFinite)
        guard angles.count >= 2, let lo = angles.min(), let hi = angles.max() else {
            return .incomplete("rotation scan has fewer than 2 readings")
        }
        let span = hi - lo
        if span >= minimumRotationSpanDeg { return .complete }
        return .incomplete(String(format: "rotation covered %.1f° of 360°", span))
    }

    /// Parses a confirmed current condition string (e.g. `"1mA"`, `"0.001 A"`, `"500 uA"`) into canonical mA.
    static func parseCurrentMilliampere(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pattern = #"^([+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?)\s*(mA|µA|uA|A)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let numberRange = Range(match.range(at: 1), in: trimmed),
              let value = Double(trimmed[numberRange]), value.isFinite, value > 0 else { return nil }
        let unitText: String
        if match.range(at: 2).location != NSNotFound, let unitRange = Range(match.range(at: 2), in: trimmed) {
            unitText = trimmed[unitRange].lowercased()
        } else {
            unitText = "ma"
        }
        switch unitText {
        case "a": return CurrentUnitConverter.convert(value, from: .ampere, to: .milliampere)
        case "ua", "µa": return CurrentUnitConverter.convert(value, from: .microampere, to: .milliampere)
        default: return value
        }
    }
}
