import Foundation
import SpinLabCore
import SpinLabDomain

// MARK: - IngestXYRotationSelectionsUseCase
//
// Dispatches selected search hits to XYRotationLVMParser or XYRotationDATParser
// based on file extension, collects angle sweeps, and returns a sorted result.

struct IngestXYRotationSelectionsUseCase {

    func execute(hits: [WorkflowMeasurementSearchHit], rootPath: String = "", numericDisplayBySample: [String: [String: String]] = [:]) -> XYRotationIngestionResult {
        guard !hits.isEmpty else {
            return XYRotationIngestionResult(warnings: ["No files selected."])
        }

        // Deduplicate standard selections by Dataset identity.
        var seen = Set<String>()
        let uniqueHits = hits
            .sorted(by: { $0.sweepKey < $1.sweepKey })
            .filter { seen.insert($0.sweepKey).inserted }

        var sweeps: [XYRotationAngleSweep] = []
        var warnings: [String] = []
        var devices = Set<String>()

        for hit in uniqueHits {
            let url = URL(fileURLWithPath: hit.inputRef == nil ? hit.measurementFilePath : "/" + hit.fileName)
            let ext = url.pathExtension.lowercased()

            // Typed condition values delivered directly from WorkflowMeasurementSearchHit (#407).
            let tempOverride: Double? = hit.temperatureK
            let shiftOverride: Double = hit.phiOffsetDeg ?? 0
            do {
                var sweep: XYRotationAngleSweep
                if hit.inputRef != nil {
                    sweep = try Self.read(hit.resolveSweep(rootPath: rootPath))
                } else {
                    switch ext {
                    case "lvm":
                        let parsed = try XYRotationLVMParser().parseWithDiagnostics(
                            fileURL: url,
                            temperatureOverride: tempOverride
                        )
                        sweep = parsed.sweep
                        warnings.append(contentsOf: parsed.diagnostics.map {
                            $0.asWorkflowWarning(fileName: url.lastPathComponent)
                        })
                    case "dat":
                        let parsed = try XYRotationDATParser().parseWithDiagnostics(
                            fileURL: url,
                            temperatureOverride: tempOverride
                        )
                        sweep = parsed.sweep
                        // Loader-observed facts (e.g. a padded/truncated malformed row) — computed by
                        // PPMSDATLoader.loadRawTable but previously discarded (Phase 4a diagnostics wiring).
                        warnings.append(contentsOf: parsed.diagnostics.map {
                            $0.asWorkflowWarning(fileName: url.lastPathComponent)
                        })
                    default:
                        warnings.append("Skipped unsupported file: \(url.lastPathComponent)")
                        continue
                    }
                    sweep.measurementFilePath = hit.measurementFilePath
                }
                sweep.defaultPhiOffset = shiftOverride
                sweep.sourceHitID = hit.id
                sweep.sampleMetadata = WorkbenchSeriesMetadataBuilder.build(
                    from: hit,
                    numericDisplay: numericDisplayBySample[hit.sampleKey] ?? [:]
                )
                if let device = hit.deviceName { devices.insert(device) }
                sweeps.append(sweep)
            } catch {
                warnings.append("Parse failed for \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        // Sort by temperature ascending
        sweeps.sort(by: { $0.temperatureK < $1.temperatureK })

        // Device: take first, warn if mixed
        let device: String
        if devices.count > 1 {
            warnings.append("Mixed devices detected: \(devices.sorted().joined(separator: ", ")). Using first.")
            device = devices.sorted().first ?? ""
        } else {
            device = devices.first ?? ""
        }

        return XYRotationIngestionResult(
            sweeps: sweeps,
            device: device,
            warnings: warnings
        )
    }
}

extension IngestXYRotationSelectionsUseCase {
    static func read(_ input: ResolvedMeasurement) throws -> XYRotationAngleSweep {
        let temperature = try input.sweepTemperature()
        var sweep: XYRotationAngleSweep
        switch input.table {
        case .legacyUnmapped(let table) where table.format == .zurichLVM:
            sweep = try XYRotationLVMParser._buildAngleSweep(
                from: input.zurichSweep(axis: "Position"), stem: input.sweepStem, temperatureK: temperature,
                iRmsAveragingRows: XYRotationLVMParser().iRmsAveragingRows,
                fileURL: URL(fileURLWithPath: "/" + input.identity.originalFileName)
            )
        case .legacyUnmapped(let table):
            guard table.format == .ppmsDAT else { throw SemanticColumnLookupError.unmappedDataset(datasetID: input.identity.datasetID) }
            func column(_ label: String) throws -> [Double]? {
                let matches = table.signals.filter { $0.rawLabel == label }
                guard matches.count <= 1 else { throw SemanticColumnLookupError.unmappedDataset(datasetID: input.identity.datasetID) }
                return matches.first?.values
            }
            guard let angle = try column("Sample Position (deg)"), let xx = try column("Bridge 2 Resistance (Ohms)") else {
                throw SemanticColumnLookupError.unmappedDataset(datasetID: input.identity.datasetID)
            }
            if case .incomplete(let reason) = MeasurementCompleteness.checkAngleRotation(angle) {
                throw AppError.validation(reason)
            }
            try input.requireFileChannel()
            sweep = XYRotationAngleSweep(temperatureK: temperature, stem: input.sweepStem, sourceKind: .dat,
                                         angleDeg: angle, resistanceXX: xx, resistanceXY: try column("Bridge 3 Resistance (Ohms)"), defaultPhiOffset: 0)
        case .standardized:
            let angle = try input.requireUniqueColumn(.init(quantity: .rotatorAngle, role: .sweepAxis))
            try input.requireFileChannel()
            let xx = try input.requireUniqueColumn(.init(quantity: .rxx, harmonic: .dc))
            let query = SemanticColumnQuery(quantity: .rxy, harmonic: .dc)
            let xy = try input.matchingColumns(query)
            guard xy.count <= 1 else { throw SemanticColumnLookupError.ambiguousColumn(query, matchCount: xy.count) }
            sweep = XYRotationAngleSweep(temperatureK: temperature, stem: input.sweepStem, sourceKind: .dat,
                                         angleDeg: angle.values, resistanceXX: xx.values, resistanceXY: xy.first?.values, defaultPhiOffset: 0)
        }
        if sweep.resistanceXY?.contains(where: \.isFinite) == false { sweep.resistanceXY = nil }
        let rows = sweep.angleDeg.indices.filter {
            sweep.angleDeg[$0].isFinite && sweep.resistanceXX[$0].isFinite && (sweep.resistanceXY?[$0].isFinite ?? true)
        }
        sweep.angleDeg = rows.map { sweep.angleDeg[$0] }
        sweep.resistanceXX = rows.map { sweep.resistanceXX[$0] }
        sweep.resistanceXY = sweep.resistanceXY.map { values in rows.map { values[$0] } }
        if case .incomplete(let reason) = MeasurementCompleteness.checkAngleRotation(sweep.angleDeg) {
            throw AppError.validation(reason)
        }
        sweep.sourceHitID = input.identity.datasetID
        return sweep
    }
}
