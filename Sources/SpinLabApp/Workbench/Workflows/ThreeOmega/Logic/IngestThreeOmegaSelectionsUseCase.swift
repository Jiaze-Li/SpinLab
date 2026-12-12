import Foundation
import SpinLabDomain

// MARK: - IngestThreeOmegaSelectionsUseCase
//
// Orchestrates parsing and fitting of a set of selected 3ω AHE measurement files.
// Separates field-sweep files from RT files, processes each, sorts by temperature,
// and produces a ThreeOmegaIngestionResult ready for display and scaling analysis.
//
// All display-facing parameters (device, temperature) are read from sidecar conditions
// confirmed at import time. The LVM parser provides fallback values only when sidecar
// conditions are absent (e.g. in unit tests with synthetic files).

struct IngestThreeOmegaSelectionsUseCase {

    var parser = ThreeOmegaLVMParser()
    var fitter = ThreeOmegaFitUseCase()

    /// Reads one standard Dataset (the Library-side seam). Throws when it cannot be used.
    typealias StandardResolver = @Sendable (WorkbenchInputRef) throws -> ResolvedMeasurement

    /// Returns ingestion result for one device's worth of selected hits.
    ///
    /// - Parameter rtAnalysisResult: Pre-analyzed RT curve from AnalyzeRTWorkflowUseCase.
    ///   The only RT source: RT files mixed into the 3w selection are ignored.
    /// - Parameter parseFile: Injectable for testing. Defaults to real LVM parser.
    func execute(
        hits: [WorkflowMeasurementSearchHit],
        rtAnalysisResult: RTAnalysisResult? = nil,
        numericDisplayBySample: [String: [String: String]] = [:],
        harmonic: Int = 3,
        resolveStandard: StandardResolver? = nil,
        parseFile: ((URL) throws -> ThreeOmegaLVMFile)? = nil
    ) -> ThreeOmegaIngestionResult {
        guard !hits.isEmpty else {
            return ThreeOmegaIngestionResult(
                fieldSweeps: [],
                rtResult: nil,
                device: "",
                deviceMode: "single",
                devices: [],
                warnings: ["No files selected."]
            )
        }

        var warnings: [String] = []
        var fieldSweeps: [ThreeOmegaFieldSweepResult] = []
        var device = ""
        var deviceValues: [String] = []
        var iRmsValues: [Double: Double] = [:]

        var seen = Set<String>()
        var standardFailures: [StandardReadFailure] = []

        for hit in hits {
            guard seen.insert(hit.inputRef?.stableID ?? hit.measurementFilePath).inserted else { continue }
            if let ref = hit.inputRef {
                // A standard Dataset is read by meaning only; its numbers never come from a path.
                switch readStandard(hit: hit, ref: ref, harmonic: harmonic, numericDisplay: numericDisplayBySample[hit.sampleKey] ?? [:],
                                    resolve: resolveStandard) {
                case let .success((sweep, notes)):
                    fieldSweeps.append(sweep)
                    iRmsValues[sweep.temperatureK] = sweep.iRms
                    if let name = sweep.standardInput?.device { deviceValues.append(name) }
                    if device.isEmpty { device = sweep.device }
                    warnings.append(contentsOf: notes)
                case let .failure(reason):
                    standardFailures.append(reason)
                    warnings.append(reason.description)
                }
                continue
            }
            let url = URL(fileURLWithPath: hit.measurementFilePath)

            // Device from typed condition — confirmed by user at import.
            let hitDevice = hit.deviceName ?? ""

            do {
                let tempOverride = parseFile == nil ? hit.temperatureK : nil
                let kindOverride: ThreeOmegaFileKind? = parseFile == nil
                    ? _parseKind(hit.workflowCanonicalID)
                    : nil
                let file: ThreeOmegaLVMFile
                if let customParse = parseFile {
                    file = try customParse(url)
                } else {
                    let parsed = try parser.parseWithDiagnostics(
                        fileURL: url,
                        temperatureOverride: tempOverride,
                        kindOverride: kindOverride
                    )
                    file = parsed.file
                    warnings.append(contentsOf: parsed.diagnostics.map {
                        $0.asWorkflowWarning(fileName: url.lastPathComponent)
                    })
                }

                // Device priority: sidecar condition > parser fallback
                let resolvedDevice = hitDevice.isEmpty ? file.device : hitDevice

                switch file.fileKind {
                case .fieldSweep:
                    if device.isEmpty { device = resolvedDevice }
                    var result = fitter.process(file: file, deviceOverride: resolvedDevice)
                    result.sampleID = "\(hit.sampleKey)#\(result.temperatureK)"
                    result.sourceFilePath = hit.measurementFilePath
                    result.sourceHitID = hit.id
                    result.sampleMetadata = WorkbenchSeriesMetadataBuilder.build(
                        from: hit,
                        numericDisplay: numericDisplayBySample[hit.sampleKey] ?? [:]
                    )
                    fieldSweeps.append(result)
                    iRmsValues[file.temperatureK] = file.iRms
                    if !hitDevice.isEmpty { deviceValues.append(hitDevice) }

                case .rtSweep:
                    warnings.append("RT file in the selection is not used [\(url.lastPathComponent)] — choose it under Auxiliary Input.")
                }
            } catch {
                warnings.append("Parse failed [\(url.lastPathComponent)]: \(error.localizedDescription)")
            }
        }

        fieldSweeps.sort { $0.temperatureK < $1.temperatureK }
        if fieldSweeps.isEmpty, let summary = Self.nothingAnalysedSummary(standardFailures) {
            warnings.insert(summary, at: 0)
        }

        // RAHE(1ω) HFE/WA divergence check
        for sweep in fieldSweeps {
            if let hfe = sweep.rahe1omega, let wa = sweep.rahe1omegaWA, abs(hfe) > 1e-30 {
                let pct = abs(hfe - wa) / abs(hfe) * 100
                if pct > 20 {
                    warnings.append(String(format: "T=%dK: RAHE(1ω) HFE/WA diverge by %.1f%%", Int(sweep.temperatureK), pct))
                }
            }
        }

        // RT curve: only the one the user chose. A file mixed into the 3w selection is never picked.
        let rtResult: ThreeOmegaRTResult? = {
            guard let rtAnalysisResult, !rtAnalysisResult.temperatureK.isEmpty else { return nil }
            warnings.append(contentsOf: rtAnalysisResult.warnings)
            return ThreeOmegaRTResult(
                device: rtAnalysisResult.device.isEmpty ? device : rtAnalysisResult.device,
                temperatureK: rtAnalysisResult.temperatureK,
                rxx: rtAnalysisResult.rxx,
                sourceFilePath: rtAnalysisResult.sourceFilePath,
                channelID: rtAnalysisResult.channelID
            )
        }()

        // Detect mixed device values from sidecar conditions (field-sweep files only).
        let uniqueDevices = Set(deviceValues)
        let sortedDevices = uniqueDevices.sorted()
        let isMixedDeviceAngleSelection = sortedDevices.count > 1
        let resolvedDevice = isMixedDeviceAngleSelection ? "angle_sweep" : device
        let deviceMode = isMixedDeviceAngleSelection ? "angleSweep" : "single"
        if isMixedDeviceAngleSelection {
            warnings.append("Mixed device angles detected (\(sortedDevices.joined(separator: ", "))) — angle sweep metadata is used for titles and manifests.")
        }

        if rtResult == nil {
            warnings.append("No RT file chosen — Rxx(T) and Scaling Law unavailable.")
        }

        return ThreeOmegaIngestionResult(
            fieldSweeps: fieldSweeps,
            rtResult: rtResult,
            device: resolvedDevice,
            deviceMode: deviceMode,
            devices: sortedDevices,
            iRmsValues: iRmsValues,
            warnings: warnings
        )
    }

    // MARK: - Standard (V2) Dataset

    private func readStandard(
        hit: WorkflowMeasurementSearchHit, ref: WorkbenchInputRef, harmonic: Int, numericDisplay: [String: String],
        resolve: StandardResolver?
    ) -> Result<(ThreeOmegaFieldSweepResult, [String]), StandardReadFailure> {
        var name = hit.sampleKey
        if case let .datasetV2(_, _, _, originalFileName, _) = ref { name = originalFileName }
        do {
            guard let resolve else { throw LibraryAssetError.v2Required }
            let resolved = try resolve(ref)
            name = resolved.identity.originalFileName
            if resolved.isSampleTrashed {
                return .failure(StandardReadFailure(file: name, reason: "its Sample is in the Trash; restore the Sample to analyse this file",
                                                    sampleTrashed: true))
            }
            let reading = try ThreeOmegaStandardReader().read(resolved, harmonic: harmonic)
            var result = fitter.process(signals: reading.signals)
            result.standardInput = reading.input
            result.sampleID = "\(hit.sampleKey)#\(result.temperatureK)"
            result.sourceFilePath = ref.stableID
            result.sourceHitID = hit.id
            // Legend metadata comes from the same read as the numbers, not from the (older) search hit.
            var current = hit
            current.conditions = resolved.conditions
            result.sampleMetadata = WorkbenchSeriesMetadataBuilder.build(from: current, numericDisplay: numericDisplay)
            var notes = reading.warnings.map { "\(name): \($0)" }
            if resolved.conditions != hit.conditions {
                notes.append("\(name): conditions changed after the search; the stored data was used. Search again to refresh the list")
            }
            return .success((result, notes))
        } catch let error as SemanticColumnLookupError {
            return .failure(StandardReadFailure(file: name, reason: Self.describe(error)))
        } catch {
            return .failure(StandardReadFailure(file: name, reason: error.localizedDescription))
        }
    }

    /// Starts the run's summary when no file produced a sweep, so an empty run says why.
    static let nothingAnalysedPrefix = "Nothing was analysed: "

    static func nothingAnalysedSummary(_ failures: [StandardReadFailure]) -> String? {
        guard !failures.isEmpty else { return nil }
        let trashed = failures.filter(\.sampleTrashed).count
        if trashed == failures.count {
            return nothingAnalysedPrefix + "all \(trashed) selected file(s) belong to a Sample in the Trash. Restore the Sample to analyse them."
        }
        var text = nothingAnalysedPrefix + "all \(failures.count) selected file(s) were skipped"
        if trashed > 0 { text += " (\(trashed) belong to a Sample in the Trash)" }
        return text + ". The reasons are listed in the warnings."
    }

    /// The run's one-line status: the empty-run summary when nothing was analysed, otherwise the count.
    static func runMessage(_ result: ThreeOmegaIngestionResult) -> String {
        if result.fieldSweeps.isEmpty, let summary = result.warnings.first(where: { $0.hasPrefix(nothingAnalysedPrefix) }) {
            return summary
        }
        let rtNote = result.rtResult != nil ? ", RT curve loaded" : ""
        return "Analyzed \(result.fieldSweeps.count) field-sweep file(s)\(rtNote)."
    }

    private static func describe(_ error: SemanticColumnLookupError) -> String {
        switch error {
        case .unmappedDataset: return "this file has no mapped scientific meaning yet; use Correct Data in the Library to map it"
        case let .missingColumn(query): return "the data has no '\(query.quantity.rawValue)' column for this analysis"
        case let .ambiguousColumn(query, count): return "\(count) columns could be '\(query.quantity.rawValue)'; none is picked"
        case let .channelNotConfirmed(channel): return "channel \(channel) is not confirmed for this Sample"
        case let .missingAmplitudeBasis(quantity): return "the amplitude convention of '\(quantity.rawValue)' is not confirmed"
        case let .unconfirmedHarmonic(quantity): return "the harmonic of '\(quantity.rawValue)' is not confirmed"
        }
    }

    // MARK: - Private

    private func _parseKind(_ canonicalID: String) -> ThreeOmegaFileKind? {
        switch canonicalID {
        case "rt", "RT":  return .rtSweep
        case "3w":        return .fieldSweep
        default:          return nil
        }
    }
}

/// A standard Dataset that produced no sweep; the text is the warning shown to the user.
struct StandardReadFailure: Error, CustomStringConvertible {
    let file: String
    let reason: String
    var sampleTrashed = false
    var description: String { "Skipped [\(file)]: \(reason)" }
}
