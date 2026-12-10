import Foundation
import SpinLabDomain

// MARK: - IngestXYRotationSelectionsUseCase
//
// Dispatches selected search hits to XYRotationLVMParser or XYRotationDATParser
// based on file extension, collects angle sweeps, and returns a sorted result.

struct IngestXYRotationSelectionsUseCase {

    func execute(hits: [WorkflowMeasurementSearchHit], numericDisplayBySample: [String: [String: String]] = [:]) -> XYRotationIngestionResult {
        guard !hits.isEmpty else {
            return XYRotationIngestionResult(warnings: ["No files selected."])
        }

        // Deduplicate by file path, stable sort by path
        var seen = Set<String>()
        let uniqueHits = hits
            .sorted(by: { $0.measurementFilePath < $1.measurementFilePath })
            .filter { seen.insert($0.measurementFilePath).inserted }

        var sweeps: [XYRotationAngleSweep] = []
        var warnings: [String] = []
        var devices = Set<String>()

        for hit in uniqueHits {
            let url = URL(fileURLWithPath: hit.measurementFilePath)
            let ext = url.pathExtension.lowercased()

            // Typed condition values delivered directly from WorkflowMeasurementSearchHit (#407).
            let tempOverride: Double? = hit.temperatureK
            let shiftOverride: Double = hit.phiOffsetDeg ?? 0
            if let d = hit.deviceName {
                devices.insert(d)
            }

            do {
                var sweep: XYRotationAngleSweep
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
                sweep.defaultPhiOffset = shiftOverride
                sweep.measurementFilePath = hit.measurementFilePath
                sweep.sourceHitID = hit.id
                sweep.sampleMetadata = WorkbenchSeriesMetadataBuilder.build(
                    from: hit,
                    numericDisplay: numericDisplayBySample[hit.sampleKey] ?? [:]
                )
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
