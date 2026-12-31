import Foundation
import SpinLabCore
import SpinLabDomain

// MARK: - IngestIVSelectionsUseCase
//
// Converts selected search hits into an IVIngestionResult.
// Parses LVM files via IVLVMParser, then auto-detects ch1/ch2 dominant component
// by comparing median(|X|) vs median(|Y|) across all sweeps.

struct IngestIVSelectionsUseCase {

    func execute(hits: [WorkflowMeasurementSearchHit], rootPath: String = "",
                 numericDisplayBySample: [String: [String: String]] = [:]) -> IVIngestionResult {
        guard !hits.isEmpty else {
            return IVIngestionResult(warnings: ["No files selected."])
        }

        var seen = Set<String>()
        let uniqueHits = hits
            .sorted(by: { $0.sweepKey < $1.sweepKey })
            .filter { seen.insert($0.sweepKey).inserted }

        var sweeps: [IVSweep] = []
        var warnings: [String] = []
        var devices = Set<String>()

        for hit in uniqueHits {
            let url = URL(fileURLWithPath: hit.inputRef == nil ? hit.measurementFilePath : "/" + hit.fileName)

            let temperatureK: Double? = hit.temperatureK
            let fieldT: Double? = hit.fieldT

            do {
                var sweep: IVSweep
                if hit.inputRef != nil {
                    sweep = try Self.read(hit.resolveSweep(rootPath: rootPath))
                } else {
                    let parsed = try IVLVMParser().parseWithDiagnostics(
                        fileURL: url,
                        temperatureOverride: temperatureK,
                        fieldOverride: fieldT
                    )
                    sweep = parsed.sweep
                    warnings.append(contentsOf: parsed.diagnostics.map {
                        $0.asWorkflowWarning(fileName: url.lastPathComponent)
                    })
                }
                sweep.sampleMetadata = _buildSampleMetadata(
                    from: hit,
                    numericDisplay: numericDisplayBySample[hit.sampleKey] ?? [:]
                )
                sweep.sourceHitID = hit.id
                if let device = hit.deviceName { devices.insert(device) }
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
        }
        if let rawField = hit.conditions["field"], !rawField.isEmpty {
            meta["field"] = rawField
        } else if let fieldT = hit.fieldT {
            meta["field"] = TypedConditionValue.quantity(fieldT, unit: "T").displayText
        }
        return meta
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

extension IngestIVSelectionsUseCase {
    static func read(_ input: ResolvedMeasurement) throws -> IVSweep {
        let temperature = try input.sweepTemperature()
        let field = TypedConditionAccessor.fieldT(conditions: input.conditions) ?? 0
        let id = input.identity.datasetID
        let url = URL(fileURLWithPath: "/" + input.identity.originalFileName)
        if !input.isSemanticallyMapped {
            let table = try input.zurichSweep(axis: "Current")
            var sweep = try IVLVMParser._buildIVSweep(
                from: table, stem: input.sweepStem, temperatureK: temperature, fieldT: field, fileURL: url
            )
            sweep.measurementFilePath = nil
            sweep.sourceHitID = id
            return sweep
        }
        let axis = try input.requireUniqueColumn(.init(quantity: .current, role: .sweepAxis, harmonic: .order(1)))
        guard axis.semantics.amplitudeBasis == .peak else { throw AppError.validation("IV requires peak current.") }
        try input.requireFileChannel()
        func voltage(_ order: Int, _ component: SignalComponent) throws -> [Double] {
            let column = try input.requireUniqueColumn(.init(quantity: .voltage, harmonic: .order(order), component: component))
            guard column.semantics.amplitudeBasis == .rms else { throw AppError.validation("IV requires RMS voltage.") }
            return column.values
        }
        let current = axis.values.map { CurrentUnitConverter.convert($0, from: .milliampere, to: .ampere) }
        let x = try voltage(1, .x), y = try voltage(1, .y), u = try voltage(2, .x), v = try voltage(2, .y)
        let valid = current.indices.filter { current[$0].isFinite && x[$0].isFinite && y[$0].isFinite && u[$0].isFinite && v[$0].isFinite }
        guard !valid.isEmpty else { throw IVLVMParser.ParseError.noDataRows(url) }
        func keep(_ values: [Double]) -> [Double] { valid.map { values[$0] } }
        return IVSweep(stem: input.sweepStem, temperatureK: temperature, fieldT: field, current: keep(current),
                       ch1X: keep(x), ch1Y: keep(y), ch2X: keep(u), ch2Y: keep(v), sourceHitID: id)
    }
}
