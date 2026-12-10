import Foundation
import SpinLabDomain

// MARK: - IngestIVSelectionsUseCase
//
// Converts selected search hits into an IVIngestionResult.
// Parses LVM files via IVLVMParser, then auto-detects ch1/ch2 dominant component
// by comparing median(|X|) vs median(|Y|) across all sweeps.

struct IngestIVSelectionsUseCase {

    func execute(hits: [WorkflowMeasurementSearchHit],
                 numericDisplayBySample: [String: [String: String]] = [:]) -> IVIngestionResult {
        guard !hits.isEmpty else {
            return IVIngestionResult(warnings: ["No files selected."])
        }

        var seen = Set<String>()
        let uniqueHits = hits
            .sorted(by: { $0.measurementFilePath < $1.measurementFilePath })
            .filter { seen.insert($0.measurementFilePath).inserted }

        var sweeps: [IVSweep] = []
        var warnings: [String] = []
        var devices = Set<String>()

        for hit in uniqueHits {
            let url = URL(fileURLWithPath: hit.measurementFilePath)

            let temperatureK: Double? = hit.temperatureK
            let fieldT: Double? = hit.fieldT

            if let d = hit.deviceName {
                devices.insert(d)
            }

            do {
                let parsed = try IVLVMParser().parseWithDiagnostics(
                    fileURL: url,
                    temperatureOverride: temperatureK,
                    fieldOverride: fieldT
                )
                var sweep = parsed.sweep
                warnings.append(contentsOf: parsed.diagnostics.map {
                    $0.asWorkflowWarning(fileName: url.lastPathComponent)
                })
                sweep.sampleMetadata = _buildSampleMetadata(
                    from: hit,
                    numericDisplay: numericDisplayBySample[hit.sampleKey] ?? [:]
                )
                sweep.sourceHitID = hit.id
                sweeps.append(sweep)
            } catch {
                let stem = url.deletingPathExtension().lastPathComponent
                warnings.append("Parse failed for \(stem): \(error.localizedDescription)")
            }
        }

        sweeps.sort(by: { $0.temperatureK < $1.temperatureK })

        let device: String
        if devices.count > 1 {
            warnings.append("Mixed devices: \(devices.sorted().joined(separator: ", ")). Using first.")
            device = devices.sorted().first ?? ""
        } else {
            device = devices.first ?? ""
        }

        let ch1State = _computeChannelState(
            x: sweeps.flatMap { $0.ch1X },
            y: sweeps.flatMap { $0.ch1Y }
        )
        let ch2State = _computeChannelState(
            x: sweeps.flatMap { $0.ch2X },
            y: sweeps.flatMap { $0.ch2Y }
        )

        return IVIngestionResult(
            sweeps: sweeps,
            device: device,
            warnings: warnings,
            ch1State: ch1State,
            ch2State: ch2State
        )
    }

    // MARK: - Channel mapping

    /// Computes dominant component from pooled X/Y samples across all sweeps.
    func _computeChannelState(x: [Double], y: [Double]) -> IVChannelState {
        let scoreX = _median(x.map { abs($0) })
        let scoreY = _median(y.map { abs($0) })
        let maxScore = max(scoreX, scoreY)
        let minScore = min(scoreX, scoreY)
        let confidence = minScore > 0 ? maxScore / minScore : 1.0
        let autoComponent: IVSignalComponent = scoreX >= scoreY ? .x : .y
        return IVChannelState(autoComponent: autoComponent, confidence: confidence)
    }

    // MARK: - Private helpers

    private func _buildSampleMetadata(from hit: WorkflowMeasurementSearchHit,
                                      numericDisplay: [String: String]) -> [String: String] {
        var meta = WorkbenchSeriesMetadataBuilder.build(
            from: hit,
            numericDisplay: numericDisplay
        )

        if let rawTemp = hit.conditions["temperature"], !rawTemp.isEmpty {
            meta["temperature"] = rawTemp
        } else if let tempK = hit.temperatureK {
            meta["temperature"] = TypedConditionValue.quantity(tempK, unit: "K").displayText
        }
        if let device = hit.deviceName {
            meta["device"] = device
        } else if let legacyAngle = (hit.conditions["angle"] ?? hit.conditions["phi"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !legacyAngle.isEmpty {
            meta["device"] = legacyAngle
        } else if let pathDevice = _extractPathToken(from: hit.measurementFilePath, pattern: #"([0-9]+(?:\.[0-9]+)?)\s*deg"#) {
            meta["device"] = "\(pathDevice)deg"
        }
        if let rawField = hit.conditions["field"], !rawField.isEmpty {
            meta["field"] = rawField
        } else if let fieldT = hit.fieldT {
            meta["field"] = TypedConditionValue.quantity(fieldT, unit: "T").displayText
        } else if let pathField = _extractPathToken(from: hit.measurementFilePath, pattern: #"([0-9]+(?:\.[0-9]+)?)\s*T"#) {
            meta["field"] = "\(pathField)T"
        }
        return meta
    }

    private func _extractPathToken(from path: String, pattern: String) -> String? {
        guard !path.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(path.startIndex..., in: path)
        guard let match = regex.firstMatch(in: path, options: [], range: range),
              let tokenRange = Range(match.range(at: 1), in: path) else {
            return nil
        }
        return String(path[tokenRange])
    }

    private func _median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let n = sorted.count
        return n % 2 == 0
            ? (sorted[n / 2 - 1] + sorted[n / 2]) / 2
            : sorted[n / 2]
    }
}
