import Foundation
import SpinLabDomain

// MARK: - RTMeasurementFormat

enum RTMeasurementFormat: String, Codable, Hashable, Sendable {
    case lvm
    case ppmsDat = "ppms-dat"
}

// MARK: - RTAnalysisResult

/// Full RT curve extracted from a single RT measurement file.
struct RTAnalysisResult: Codable, Hashable, Sendable {
    let workflowID: String
    let sourceFilePath: String
    let sidecarPath: String?
    let sampleKey: String
    let sampleID: String?
    let format: RTMeasurementFormat
    let channelID: String?
    let bridgeIndex: Int?
    let device: String
    let conditions: [String: String]
    /// Resolver-compatible metadata for Workbench legend auto-inference.
    /// Optional for backward-compatible decoding of older RT packs.
    let sampleMetadata: [String: String]?
    let temperatureK: [Double]
    let rxx: [Double]
    var warnings: [String]
    /// Set only for a standard (V2) Dataset: the identity a formal Plot binds to.
    var standardInput: RTStandardInput? = nil

    init(
        workflowID: String,
        sourceFilePath: String,
        sidecarPath: String? = nil,
        sampleKey: String = "",
        sampleID: String? = nil,
        format: RTMeasurementFormat = .lvm,
        channelID: String? = nil,
        bridgeIndex: Int? = nil,
        device: String,
        conditions: [String: String] = [:],
        sampleMetadata: [String: String]? = nil,
        temperatureK: [Double],
        rxx: [Double],
        warnings: [String] = []
    ) {
        self.workflowID = workflowID
        self.sourceFilePath = sourceFilePath
        self.sidecarPath = sidecarPath
        self.sampleKey = sampleKey
        self.sampleID = sampleID
        self.format = format
        self.channelID = channelID
        self.bridgeIndex = bridgeIndex
        self.device = device
        self.conditions = conditions
        self.sampleMetadata = sampleMetadata
        self.temperatureK = temperatureK
        self.rxx = rxx
        self.warnings = warnings
    }
}

/// Where a standard-Library RT curve came from, and how its resistance was measured.
struct RTStandardInput: Codable, Hashable, Sendable {
    let datasetID: String
    let revision: Int
    let sampleUID: String
    let channelID: String
    /// `dc` (PPMS current reversal) or `1ω` (lock-in).
    let harmonic: String
}

// MARK: - AnalyzeRTWorkflowUseCase

/// Headless use case: parse a single RT measurement hit into an RTAnalysisResult.
///
/// A standard (V2) Dataset is read only by meaning (`executeStandard`): temperature and the selected
/// channel's longitudinal Rxx. A V1 file dispatches by extension:
///   .dat  → RTPPMSDatParser (PPMS MultiVu)
///   .lvm  → ThreeOmegaLVMParser (3ω / LVM RT sweep)
struct AnalyzeRTWorkflowUseCase {

    var lvmParser = ThreeOmegaLVMParser()
    var datParser = RTPPMSDatParser()

    func execute(hit: WorkflowMeasurementSearchHit, workflowID: String, numericDisplay: [String: String] = [:]) -> RTAnalysisResult {
        guard hit.inputRef == nil else {
            return failedStandard(hit: hit, workflowID: workflowID, channelID: nil,
                                  reason: "a standard Library file cannot be read by path")
        }
        let url = URL(fileURLWithPath: hit.measurementFilePath)
        if url.pathExtension.lowercased() == "dat" {
            return _executePPMSDat(hit: hit, url: url, workflowID: workflowID, numericDisplay: numericDisplay)
        } else {
            return _executeLVM(hit: hit, url: url, workflowID: workflowID, numericDisplay: numericDisplay)
        }
    }

    // MARK: - Standard (V2) path: one semantic read for every source format

    typealias StandardResolver = (WorkbenchInputRef) throws -> ResolvedMeasurement

    static func libraryResolver(rootPath: String) -> StandardResolver {
        { ref in
            guard case let .datasetV2(datasetID, _, sampleUID, _, _) = ref, !rootPath.isEmpty else {
                throw LibraryAssetError.v2Required
            }
            return try LibraryAssetService(libraryStore: LibraryStore()).resolveMeasurementInput(
                datasetID: datasetID, expectedSampleUID: sampleUID, rootURL: URL(fileURLWithPath: rootPath, isDirectory: true)
            )
        }
    }

    /// One result per selected channel; a channel that cannot be read gives a result with no points and
    /// the reason. No other channel or column is ever substituted. Values, measurement conditions and
    /// legend metadata all come from the same read, never from the (possibly older) search hit.
    func executeStandard(
        hit: WorkflowMeasurementSearchHit, workflowID: String, numericDisplay: [String: String] = [:], resolve: StandardResolver
    ) -> [RTAnalysisResult] {
        func failed(_ channel: String?, _ reason: String) -> RTAnalysisResult {
            failedStandard(hit: hit, workflowID: workflowID, channelID: channel, reason: reason)
        }
        guard let ref = hit.inputRef else { return [failed(nil, "this is not a standard Library file")] }
        guard !hit.channels.isEmpty else {
            return [failed(nil, "no channel is confirmed for this Sample in this file; add it from the Library first")]
        }
        let resolved: ResolvedMeasurement
        do {
            resolved = try resolve(ref)
            if resolved.isSampleTrashed { return [failed(nil, "the owning sample is in the Trash")] }
            guard resolved.workflowID?.lowercased() == "rt" else { return [failed(nil, "this file is not confirmed as an RT measurement")] }
        } catch {
            return [failed(nil, error.localizedDescription)]
        }
        var current = hit
        current.conditions = resolved.conditions
        current.channels = resolved.effectiveChannels?.map(\.id) ?? []
        let isOutdated = current.conditions != hit.conditions || Set(current.channels) != Set(hit.channels)
        return hit.channels.map { channel in
            do {
                var result = try curve(resolved, channel: channel, hit: current, workflowID: workflowID, numericDisplay: numericDisplay)
                if isOutdated {
                    result.warnings.append("\(resolved.identity.originalFileName): conditions or channels changed after the search; "
                        + "the stored data was used. Search again to refresh the list")
                }
                return result
            } catch let error as SemanticColumnLookupError {
                return failed(channel, Self.describe(error))
            } catch {
                return failed(channel, error.localizedDescription)
            }
        }
    }

    private func curve(
        _ resolved: ResolvedMeasurement, channel: String, hit: WorkflowMeasurementSearchHit, workflowID: String,
        numericDisplay: [String: String]
    ) throws -> RTAnalysisResult {
        let temperature = try resolved.requireUniqueColumn(SemanticColumnQuery(quantity: .temperature, role: .sweepAxis))
        // The linear longitudinal response: PPMS current-reversal DC, or the 1ω lock-in signal.
        let query = SemanticColumnQuery(quantity: .rxx, role: .longitudinal, channelID: channel)
        let linear = try resolved.matchingColumns(query).filter { [.dc, .order(1)].contains($0.semantics.harmonic) }
        guard let resistance = linear.first else { throw SemanticColumnLookupError.missingColumn(query) }
        guard linear.count == 1 else { throw SemanticColumnLookupError.ambiguousColumn(query, matchCount: linear.count) }
        let pairs = zip(temperature.values, resistance.values)
            .filter { $0.0.isFinite && $0.1.isFinite }
            .sorted { $0.0 < $1.0 }
        let skipped = temperature.values.count - pairs.count
        let name = resolved.identity.originalFileName
        let harmonic = resistance.semantics.harmonic == .dc ? "dc" : "1ω"
        var result = RTAnalysisResult(
            workflowID: workflowID, sourceFilePath: resolved.identity.datasetID, sidecarPath: hit.id,
            sampleKey: hit.sampleKey, format: (name as NSString).pathExtension.lowercased() == "dat" ? .ppmsDat : .lvm,
            channelID: channel, bridgeIndex: MeasurementColumnSemantics.bridgeNumber(channelID: channel),
            device: hit.conditions["device"] ?? hit.conditions["Device"] ?? "", conditions: hit.conditions,
            sampleMetadata: WorkbenchSeriesMetadataBuilder.build(from: hit, numericDisplay: numericDisplay),
            temperatureK: pairs.map(\.0), rxx: pairs.map(\.1),
            warnings: pairs.isEmpty ? ["\(name) (\(channel)): no row has both temperature and resistance"]
                : skipped > 0 ? ["\(name) (\(channel)): \(skipped) row(s) without a value were left out"] : []
        )
        result.standardInput = RTStandardInput(
            datasetID: resolved.identity.datasetID, revision: resolved.identity.revision,
            sampleUID: resolved.identity.sampleUID, channelID: channel, harmonic: harmonic
        )
        return result
    }

    /// Carries no conditions: nothing was read, so the search hit's are not claimed for it.
    private func failedStandard(
        hit: WorkflowMeasurementSearchHit, workflowID: String, channelID: String?, reason: String
    ) -> RTAnalysisResult {
        var name = hit.sampleKey
        if case let .datasetV2(_, _, _, originalFileName, _)? = hit.inputRef { name = originalFileName }
        return RTAnalysisResult(
            workflowID: workflowID, sourceFilePath: hit.inputRef?.stableID ?? hit.measurementFilePath, sampleKey: hit.sampleKey,
            channelID: channelID, device: "",
            temperatureK: [], rxx: [],
            warnings: ["\(name)\(channelID.map { " (\($0))" } ?? ""): \(reason)"]
        )
    }

    private static func describe(_ error: SemanticColumnLookupError) -> String {
        switch error {
        case .unmappedDataset:
            return "this file has no mapped scientific meaning yet; use Correct Data in the Library to map it"
        case let .missingColumn(query): return "the data has no '\(query.quantity.rawValue)' column for this analysis"
        case let .ambiguousColumn(query, count): return "\(count) columns could be '\(query.quantity.rawValue)'; none is picked"
        case let .channelNotConfirmed(channel): return "channel \(channel) is not confirmed for this Sample"
        case let .missingAmplitudeBasis(quantity): return "the amplitude convention of '\(quantity.rawValue)' is not confirmed"
        case let .unconfirmedHarmonic(quantity): return "the harmonic of '\(quantity.rawValue)' is not confirmed"
        }
    }

    // MARK: - PPMS .dat path

    private func _executePPMSDat(hit: WorkflowMeasurementSearchHit, url: URL, workflowID: String, numericDisplay: [String: String]) -> RTAnalysisResult {
        let device = hit.conditions["device"] ?? hit.conditions["Device"] ?? ""
        let name = url.lastPathComponent
        let metadata = WorkbenchSeriesMetadataBuilder.build(from: hit, numericDisplay: numericDisplay)

        guard let channelID = hit.channels.first, !channelID.isEmpty else {
            return RTAnalysisResult(
                workflowID: workflowID,
                sourceFilePath: hit.measurementFilePath,
                sidecarPath: hit.sidecarPath,
                sampleKey: hit.sampleKey,
                format: .ppmsDat,
                device: device,
                conditions: hit.conditions,
                sampleMetadata: metadata,
                temperatureK: [],
                rxx: [],
                warnings: ["PPMS .dat entry '\(name)' has no channel metadata (ch1/ch2/ch3); bridge index cannot be determined"]
            )
        }

        guard let bridgeIdx = RTPPMSDatParser.bridgeIndex(forChannel: channelID) else {
            return RTAnalysisResult(
                workflowID: workflowID,
                sourceFilePath: hit.measurementFilePath,
                sidecarPath: hit.sidecarPath,
                sampleKey: hit.sampleKey,
                format: .ppmsDat,
                channelID: channelID,
                device: device,
                conditions: hit.conditions,
                sampleMetadata: metadata,
                temperatureK: [],
                rxx: [],
                warnings: ["Unrecognized channel '\(channelID)' in '\(name)'; expected ch1, ch2, or ch3"]
            )
        }

        do {
            let result = try datParser.parse(fileURL: url, bridgeIndex: bridgeIdx)
            let pairs = zip(result.temperatureK, result.rxx).sorted { $0.0 < $1.0 }
            return RTAnalysisResult(
                workflowID: workflowID,
                sourceFilePath: hit.measurementFilePath,
                sidecarPath: hit.sidecarPath,
                sampleKey: hit.sampleKey,
                format: .ppmsDat,
                channelID: channelID,
                bridgeIndex: bridgeIdx,
                device: device,
                conditions: hit.conditions,
                sampleMetadata: metadata,
                temperatureK: pairs.map { $0.0 },
                rxx: pairs.map { $0.1 },
                warnings: result.warnings
            )
        } catch {
            return RTAnalysisResult(
                workflowID: workflowID,
                sourceFilePath: hit.measurementFilePath,
                sidecarPath: hit.sidecarPath,
                sampleKey: hit.sampleKey,
                format: .ppmsDat,
                channelID: channelID,
                bridgeIndex: bridgeIdx,
                device: device,
                conditions: hit.conditions,
                sampleMetadata: metadata,
                temperatureK: [],
                rxx: [],
                warnings: ["Failed to parse PPMS .dat '\(name)': \(error.localizedDescription)"]
            )
        }
    }

    // MARK: - LVM path (3ω RT sweep)

    private func _executeLVM(hit: WorkflowMeasurementSearchHit, url: URL, workflowID: String, numericDisplay: [String: String]) -> RTAnalysisResult {
        let device = hit.conditions["device"] ?? hit.conditions["Device"] ?? ""
        let metadata = WorkbenchSeriesMetadataBuilder.build(from: hit, numericDisplay: numericDisplay)
        var warnings: [String] = []

        do {
            let tempOverride = _parseConditionTemperatureK(hit.conditions["temperature"])
            let parsed = try lvmParser.parseWithDiagnostics(
                fileURL: url,
                temperatureOverride: tempOverride,
                kindOverride: .rtSweep
            )
            let file = parsed.file
            warnings.append(contentsOf: parsed.diagnostics.map {
                $0.asWorkflowWarning(fileName: url.lastPathComponent)
            })
            guard !file.col0.isEmpty else {
                warnings.append("RT file has no data rows: \(url.lastPathComponent)")
                return RTAnalysisResult(
                    workflowID: workflowID,
                    sourceFilePath: hit.measurementFilePath,
                    sidecarPath: hit.sidecarPath,
                    sampleKey: hit.sampleKey,
                    format: .lvm,
                    device: device,
                    conditions: hit.conditions,
                    sampleMetadata: metadata,
                    temperatureK: [],
                    rxx: [],
                    warnings: warnings
                )
            }
            let pairs = zip(file.col0, file.col9).sorted { $0.0 < $1.0 }
            return RTAnalysisResult(
                workflowID: workflowID,
                sourceFilePath: hit.measurementFilePath,
                sidecarPath: hit.sidecarPath,
                sampleKey: hit.sampleKey,
                format: .lvm,
                device: device,
                conditions: hit.conditions,
                sampleMetadata: metadata,
                temperatureK: pairs.map { $0.0 },
                rxx: pairs.map { $0.1 },
                warnings: warnings
            )
        } catch {
            warnings.append("Failed to parse RT file [\(url.lastPathComponent)]: \(error.localizedDescription)")
            return RTAnalysisResult(
                workflowID: workflowID,
                sourceFilePath: hit.measurementFilePath,
                sidecarPath: hit.sidecarPath,
                sampleKey: hit.sampleKey,
                format: .lvm,
                device: device,
                conditions: hit.conditions,
                sampleMetadata: metadata,
                temperatureK: [],
                rxx: [],
                warnings: warnings
            )
        }
    }

    private func _parseConditionTemperatureK(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.hasSuffix("K") || trimmed.hasSuffix("k")
            ? String(trimmed.dropLast())
            : trimmed
        return Double(digits.trimmingCharacters(in: .whitespaces))
    }
}
