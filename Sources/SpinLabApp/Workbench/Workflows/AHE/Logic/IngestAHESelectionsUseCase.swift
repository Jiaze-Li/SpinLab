import Foundation
import SpinLabDomain

/// A standard Dataset an AHE run actually read: what a later formal Plot and Result assignment bind to.
struct AHEResolvedInput: Equatable, Sendable {
    let datasetID: String
    let revision: Int
    let sourceID: String
    let sampleUID: String
    /// Channels confirmed for the owning Sample; `nil` = unconfirmed. A bridge outside this list is never read.
    let effectiveChannelIDs: [String]?
    /// Live confirmed conditions from the Dataset at read time (not stale search hits).
    let conditions: [String: String]
}

struct IngestAHESelectionsUseCase {

    /// Reads one standard Dataset for AHE (the Library-side seam). Throws when the Dataset cannot be used.
    typealias StandardInputResolver = @Sendable (_ ref: WorkbenchInputRef) throws -> ResolvedMeasurement

    func execute(
        selections: [AHEPlotSelectionItem],
        numericDisplayBySample: [String: [String: String]] = [:],
        parseFile: (URL) throws -> LoadedMeasurement = { url in try PPMSDATLoader().load(fileURL: url) }
    ) throws -> AHEIngestionResult {
        try executeResolvingInputs(
            selections: selections, numericDisplayBySample: numericDisplayBySample,
            parseFile: parseFile, resolveStandardInput: nil
        ).result
    }

    /// Same science as `execute`. Selections with a V2 `inputRef` consume `ResolvedMeasurement`
    /// semantic columns (canonical T / ohm) via `resolveStandardInput`; V1 selections keep the path loader.
    /// Series identity is the input key (Dataset ID for V2), never a path.
    func executeResolvingInputs(
        selections: [AHEPlotSelectionItem],
        numericDisplayBySample: [String: [String: String]] = [:],
        parseFile: (URL) throws -> LoadedMeasurement = { url in try PPMSDATLoader().load(fileURL: url) },
        resolveStandardInput: StandardInputResolver?
    ) throws -> (result: AHEIngestionResult, resolvedInputs: [String: AHEResolvedInput]) {
        var resolvedInputs: [String: AHEResolvedInput] = [:]
        guard !selections.isEmpty else {
            return (AHEIngestionResult(
                defaultAxisMapping: WorkbenchAxisMapping(
                    xField: AHEAxisDetector.displayXField,
                    yField: AHEAxisDetector.displayYField
                ),
                series: [],
                sourceFiles: [],
                warnings: []
            ), [:])
        }

        // Collect unique file paths in selection order
        var seenPaths = Set<String>()
        var orderedPaths: [String] = []
        var refByKey: [String: WorkbenchInputRef] = [:]
        var nameByKey: [String: String] = [:]
        for s in selections where seenPaths.insert(s.inputKey).inserted {
            orderedPaths.append(s.inputKey)
            nameByKey[s.inputKey] = s.displayFileName
            if let ref = s.inputRef { refByKey[s.inputKey] = ref }
        }

        // Parse/resolve each unique input exactly once
        var parsedFiles: [String: LoadedMeasurement] = [:]
        var resolvedMeasurements: [String: ResolvedMeasurement] = [:]
        var warnings: [String] = []

        for path in orderedPaths {
            let fileName = nameByKey[path] ?? URL(fileURLWithPath: path).lastPathComponent
            do {
                if let ref = refByKey[path] {
                    guard let resolveStandardInput else {
                        throw LibraryAssetError.v2Required
                    }
                    let resolved = try resolveStandardInput(ref)
                    if resolved.isSampleTrashed {
                        throw LibraryAssetError.ownershipViolation("the owning sample of '\(resolved.identity.datasetID)' is in the Trash")
                    }
                    guard resolved.workflowID?.lowercased() == "ahe" else {
                        throw LibraryAssetError.invalidPayload("this file is not confirmed as an AHE measurement")
                    }
                    resolvedMeasurements[path] = resolved
                    resolvedInputs[path] = AHEResolvedInput(
                        datasetID: resolved.identity.datasetID,
                        revision: resolved.identity.revision,
                        sourceID: resolved.identity.sourceID,
                        sampleUID: resolved.identity.sampleUID,
                        effectiveChannelIDs: resolved.effectiveChannels?.map(\.id),
                        conditions: resolved.conditions
                    )
                } else {
                    let loaded = try parseFile(URL(fileURLWithPath: path))
                    parsedFiles[path] = loaded
                    // Loader-observed facts (e.g. a padded/truncated malformed row) — computed by
                    // PPMSDATLoader but previously discarded (Phase 4a diagnostics wiring).
                    warnings.append(contentsOf: loaded.diagnostics.map {
                        $0.asWorkflowWarning(fileName: fileName)
                    })
                }
            } catch {
                warnings.append("Parse failed [\(fileName)]: \(error.localizedDescription)")
            }
        }

        let detector = AHEAxisDetector()

        // Build one WorkbenchPlotSeries per selection
        var series: [WorkbenchPlotSeries] = []
        var outdatedWarnedKeys = Set<String>()

        for selection in selections {
            let bridgeIndex = selection.channel.bridgeIndex
            let xs: [Double]
            let ys: [Double]
            let effectiveConditions: [String: String]

            if selection.inputRef != nil {
                guard let resolved = resolvedMeasurements[selection.inputKey] else {
                    warnings.append(
                        "Skipped [\(selection.sampleKey) \(selection.channel.rawValue)]: file could not be parsed."
                    )
                    continue
                }
                guard let confirmed = resolvedInputs[selection.inputKey]?.effectiveChannelIDs else {
                    warnings.append(
                        "Skipped [\(selection.sampleKey) \(selection.channel.rawValue)]: the channels of this Sample are not confirmed for \(selection.displayFileName)."
                    )
                    continue
                }
                guard confirmed.contains(selection.channel.rawValue) else {
                    warnings.append(
                        "Skipped [\(selection.sampleKey) \(selection.channel.rawValue)]: this channel does not belong to this Sample in \(selection.displayFileName)."
                    )
                    continue
                }
                if resolved.conditions != selection.conditions,
                   outdatedWarnedKeys.insert(selection.inputKey).inserted {
                    warnings.append(
                        "\(resolved.identity.originalFileName): conditions or channels changed after the search; the stored data was used. Search again to refresh the list"
                    )
                }
                effectiveConditions = resolved.conditions
                do {
                    let fieldCol = try resolved.requireUniqueColumn(
                        SemanticColumnQuery(quantity: .externalMagneticField, role: .sweepAxis)
                    )
                    guard fieldCol.canonicalUnit == .magneticField(.tesla) else {
                        warnings.append(
                            "Skipped [\(selection.sampleKey) \(selection.channel.rawValue)]: magnetic field unit '\(fieldCol.canonicalUnit)' is not canonical Tesla."
                        )
                        continue
                    }
                    let rxyCol = try resolved.requireUniqueColumn(
                        SemanticColumnQuery(quantity: .rxy, role: .transverse, harmonic: .dc, channelID: selection.channel.rawValue)
                    )
                    guard rxyCol.canonicalUnit == .resistance(.ohm) else {
                        warnings.append(
                            "Skipped [\(selection.sampleKey) \(selection.channel.rawValue)]: transverse resistance unit '\(rxyCol.canonicalUnit)' is not canonical ohm."
                        )
                        continue
                    }
                    let paired = Self.pairedFiniteValues(x: fieldCol.values, y: rxyCol.values)
                    xs = paired.x
                    ys = paired.y
                } catch let error as SemanticColumnLookupError {
                    warnings.append(
                        "Skipped [\(selection.sampleKey) \(selection.channel.rawValue)]: \(Self.describe(error)) (\(selection.displayFileName))."
                    )
                    continue
                } catch {
                    warnings.append(
                        "Skipped [\(selection.sampleKey) \(selection.channel.rawValue)]: \(error.localizedDescription)"
                    )
                    continue
                }
            } else {
                guard let file = parsedFiles[selection.inputKey] else {
                    warnings.append(
                        "Skipped [\(selection.sampleKey) \(selection.channel.rawValue)]: file could not be parsed."
                    )
                    continue
                }
                guard let resolvedYCol = detector.yColumnName(from: file, bridgeIndex: bridgeIndex) else {
                    warnings.append(
                        "Skipped [\(selection.sampleKey) \(selection.channel.rawValue)]: Bridge \(bridgeIndex) has no data in \(selection.displayFileName)."
                    )
                    continue
                }
                let (rawXs, rawYs) = detector.pairedValues(
                    from: file,
                    xColumn: AHEAxisDetector.rawMagneticFieldColumn,
                    yColumn: resolvedYCol
                )
                // Oe -> T via the canonical converter (2026-08-08 registry migration, Phase 3a) —
                // was a bare `* 1e-4` literal duplicating WorkbenchMagneticFieldUnitConverter's math.
                xs = rawXs.map { WorkbenchMagneticFieldUnitConverter.convert($0, from: .oersted, to: .tesla) }
                ys = rawYs
                effectiveConditions = selection.conditions
            }

            guard !xs.isEmpty else {
                warnings.append(
                    "Skipped [\(selection.sampleKey) \(selection.channel.rawValue)]: no valid paired data rows."
                )
                continue
            }

            let temperature = effectiveConditions["temperature"]
            let label = temperature.map {
                "\(selection.sampleKey) | \(selection.channel.rawValue) | \($0)"
            } ?? "\(selection.sampleKey) | \(selection.channel.rawValue)"

            // Build resolver-compatible metadata via the shared builder (same path as
            // RT/IV/XY Rotation/3ω) so AHE stays in sync with sibling workflows, including batchID.
            var meta = WorkbenchSeriesMetadataBuilder.build(
                from: _searchHit(for: selection, conditions: effectiveConditions),
                numericDisplay: numericDisplayBySample[selection.sampleKey] ?? [:]
            )
            let seriesIdentityKey = WorkbenchSeriesIdentityMetadata.seriesIdentityKey(
                workflowID: selection.workflowID,
                tabKey: WorkbenchPlotSeriesIdentityTabKey.ahe,
                seriesRole: "channel-\(bridgeIndex)",
                stableSemanticID: selection.inputKey
            )
            meta[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey] = seriesIdentityKey
            if !selection.hitID.isEmpty {
                meta[WorkbenchSeriesOrderKeyResolver.sourceHitIDMetadataKey] = selection.hitID
            }

            series.append(WorkbenchPlotSeries(
                label: label,
                x: xs,
                y: ys,
                sourceRef: selection.inputKey,
                sampleID: selection.sampleKey,
                metadata: meta
            ))
        }

        let defaultAxisMapping = detector.defaultAxisMapping()
        let sourceFiles = orderedPaths.filter { parsedFiles[$0] != nil || resolvedMeasurements[$0] != nil }

        return (AHEIngestionResult(
            defaultAxisMapping: defaultAxisMapping,
            series: series,
            sourceFiles: sourceFiles,
            warnings: warnings
        ), resolvedInputs)
    }

    private static func pairedFiniteValues(x: [Double], y: [Double]) -> (x: [Double], y: [Double]) {
        let count = min(x.count, y.count)
        var xs: [Double] = []
        var ys: [Double] = []
        xs.reserveCapacity(count)
        ys.reserveCapacity(count)
        for i in 0..<count where x[i].isFinite && y[i].isFinite {
            xs.append(x[i])
            ys.append(y[i])
        }
        return (xs, ys)
    }

    private static func describe(_ error: SemanticColumnLookupError) -> String {
        switch error {
        case .unmappedDataset:
            return "this file has no mapped scientific meaning yet; use Correct Data in the Library to map it"
        case let .missingColumn(query):
            return "the data has no '\(query.quantity.rawValue)' column for this analysis"
        case let .ambiguousColumn(query, count):
            return "\(count) columns could be '\(query.quantity.rawValue)'; none is picked"
        case let .channelNotConfirmed(channel):
            return "channel \(channel) is not confirmed for this Sample"
        case let .missingAmplitudeBasis(quantity):
            return "the amplitude convention of '\(quantity.rawValue)' is not confirmed"
        case let .unconfirmedHarmonic(quantity):
            return "the harmonic of '\(quantity.rawValue)' is not confirmed"
        }
    }

    /// Adapts an AHE selection into the shape `WorkbenchSeriesMetadataBuilder` expects.
    /// Only `conditions`, `sampleKey`, `sampleSubstrate`, and `batchID` feed the built
    /// metadata; the remaining fields are populated from selection data but unused by the builder.
    private func _searchHit(for selection: AHEPlotSelectionItem, conditions: [String: String]) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: selection.sourceFilePath,
            measurementFilePath: selection.sourceFilePath,
            sourceFilePath: selection.sourceFilePath,
            workflowID: selection.workflowID,
            workflowDisplayName: "AHE",
            workflowCanonicalID: selection.workflowID,
            batchID: selection.batchID,
            sampleKey: selection.sampleKey,
            sampleSubstrate: selection.sampleSubstrate,
            conditions: conditions,
            channels: [selection.channel.rawValue],
            appliedAt: .distantPast
        )
    }
}
