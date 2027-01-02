import Foundation
import SpinLabCore
import SpinLabDomain

/// `analyze compare --sample | --topic --by <variable>`: compares aligned samples or conditions across a controlled
/// growth or measurement variable while enforcing substrate, harmonic, excitation, and temperature comparability.
struct CompareOfSamples {
    struct Answer: Codable, Equatable, Sendable {
        var schema = "spinlab.compare-samples/v1"
        var library: String
        var variable: String
        var variableUnit: String?
        var quantity: String
        var quantityUnit: String
        var method: String?
        var samples: [Sample]
        var results: [Result]
        var leftOut: [LeftOut]
        var notes: [String]
    }

    struct Sample: Codable, Equatable, Sendable {
        var uid: String
        var name: String
    }

    struct Result: Codable, Equatable, Sendable {
        var id: String
        var substrate: String
        var harmonic: Int
        var quantity: String
        var quantityUnit: String
        var method: String?
        var temperatureK: Double?
        var currentRmsA: Double
        var frequencyHz: Double?
        var device: String?
        var state: String
        var summary: [String]
        var report: CompareReport
        var figureImage: String?
        var figureData: String?
    }

    struct LeftOut: Codable, Equatable, Sendable {
        var sampleUID: String?
        var sample: String?
        var datasetID: String?
        var device: String?
        var temperatureK: Double?
        var harmonic: Int?
        var reason: String
    }

    struct FigureData: Codable, Equatable, Sendable {
        var reportID: String
        var variable: String
        var variableUnit: String?
        var quantity: String
        var quantityUnit: String
        var harmonic: Int
        var method: String?
        var substrate: String
        var points: [FigurePoint]
        var summary: [String]
    }

    struct FigurePoint: Codable, Equatable, Sendable {
        var groupLabel: String
        var x: Double?
        var y: Double
        var sample: String
        var sampleUID: String?
        var device: String?
        var datasetID: String?
    }

    var store = AnalysisToolResults()
    let rootURL: URL
    let assets: LibraryAssetService
    var variable: String
    var quantity = "R_AHE"
    var method = "HFE"
    var harmonics: [Int] = []
    var temperatureK: Double?
    var deviceFilter: String?
    var figuresFolder: URL?

    func samples(named name: String) throws -> [Sample] {
        let catalog = try assets.listMeasurementCatalog(rootURL: rootURL)
        let filter = ThreeOmegaListedRows.Filter(samples: [name])
        var names: [String: String] = [:]
        for entry in catalog.sourceOnly where filter.names(entry.sampleDisplayName, entry.sampleUID, entry.batchID) {
            names[entry.sampleUID] = entry.sampleDisplayName
        }
        for entry in catalog.datasets where filter.names(entry.sampleDisplayName, entry.sampleUID, entry.batchID) {
            names[entry.sampleUID] = entry.sampleDisplayName
        }
        guard !names.isEmpty else {
            throw AppError.validation("No Sample or Batch with a measurement is called \(name). samples --query <part of the name> gives the names")
        }
        return names.map { Sample(uid: $0.key, name: $0.value) }.sorted { ($0.name, $0.uid) < ($1.name, $1.uid) }
    }

    func run(_ samples: [Sample], counting: ((Int, Int) -> Void)? = nil) throws -> Answer {
        let isTemp = CompareCheck.isTemperatureVariable(variable)
        let resolvedTagIDs = isTemp ? [] : Self.resolveTagIDs(variable)
        if !isTemp && resolvedTagIDs.isEmpty {
            throw AppError.validation("Unknown comparison variable '\(variable)'. Use 'temperature' or a known Growth tag/field (e.g. frontEnergy, oxygenPressure, growthTemperature, laserVoltage).")
        }
        let canonicalVariable = isTemp ? "temperature" : (resolvedTagIDs.first ?? variable)
        let variableUnit: String? = isTemp ? "K" : GrowthTagDictionary.tag(canonicalVariable)?.canonicalUnit
        let quantityUnit = quantity == "Hc" ? "T" : "Ω"
        let activeMethod: String? = quantity == "R_AHE" ? method : nil

        let catalog = try assets.listMeasurementCatalog(rootURL: rootURL)
        let catalogByDataset = Dictionary(catalog.datasets.map { ($0.datasetID, $0) }, uniquingKeysWith: { a, _ in a })
        let catalogBySample = Dictionary(grouping: catalog.datasets, by: \.sampleUID)

        var substratesByUID: [String: String] = [:]
        for sample in samples {
            let s = assets.activeSample(sample.uid, rootURL: rootURL)?.substrateDisplay.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            substratesByUID[sample.uid] = s
        }

        let analysis = try ThreeOmegaReadOnlyAnalysis.run(
            selection: .init(sampleUIDs: samples.map(\.uid)),
            rootURL: rootURL,
            service: assets,
            counting: counting
        )

        let sampleNames = Dictionary(samples.map { ($0.uid, $0.name) }, uniquingKeysWith: { a, _ in a })
        var leftOut: [LeftOut] = []
        for input in analysis.inputs where !input.reasons.isEmpty {
            leftOut.append(.init(
                sampleUID: input.sampleUID,
                sample: input.sampleUID.flatMap { sampleNames[$0] },
                datasetID: input.datasetID,
                device: input.device,
                reason: input.reasons.joined(separator: " | ")
            ))
        }

        // Resolve growth variable per sample when comparing a growth variable.
        var growthValuesByUID: [String: Double] = [:]
        var sampleGrowthProblem: [String: String] = [:]
        if !isTemp {
            for sample in samples {
                let entries = catalogBySample[sample.uid] ?? []
                switch Self.extractGrowthValue(tagIDs: resolvedTagIDs, entries: entries, variableName: canonicalVariable) {
                case let .value(v):
                    growthValuesByUID[sample.uid] = v
                case let .missing(reason):
                    sampleGrowthProblem[sample.uid] = reason
                }
            }
        }

        let sweepsByDataset = Dictionary(grouping: analysis.sweeps, by: \.datasetID)
        let limits = ThreeOmegaSampleComparison.Settings()
        let harmonicList: [Int]
        if harmonics.isEmpty {
            harmonicList = Array(Set(analysis.sweeps.map(\.harmonic)).union([1])).sorted()
        } else {
            harmonicList = Array(Set(harmonics)).sorted()
        }

        var results: [Result] = []
        for harmonic in harmonicList {
            var candidates: [PartitionCandidate] = []
            for (datasetID, sweeps) in sweepsByDataset.sorted(by: { $0.key < $1.key }) {
                guard let firstSweep = sweeps.first else { continue }
                let uid = firstSweep.sampleUID
                guard let sweep = CompareCheck.sweep(forHarmonic: harmonic, in: sweeps) else { continue }
                let sampleName = sampleNames[uid] ?? catalogByDataset[datasetID]?.sampleDisplayName ?? uid

                if let deviceFilter, !deviceFilter.isEmpty, sweep.device.caseInsensitiveCompare(deviceFilter) != .orderedSame {
                    continue
                }
                if !isTemp, let wantedTemp = temperatureK, abs(sweep.temperatureK - wantedTemp) > limits.temperatureToleranceK {
                    continue
                }

                let substrate = substratesByUID[uid] ?? ""
                guard !substrate.isEmpty else {
                    leftOut.append(.init(sampleUID: uid, sample: sampleName, datasetID: datasetID, device: sweep.device, temperatureK: sweep.temperatureK, harmonic: harmonic, reason: "sample has no recorded substrate"))
                    continue
                }

                if !isTemp, let problem = sampleGrowthProblem[uid] {
                    leftOut.append(.init(sampleUID: uid, sample: sampleName, datasetID: datasetID, device: sweep.device, temperatureK: sweep.temperatureK, harmonic: harmonic, reason: problem))
                    continue
                }

                guard let val = CompareCheck.value(quantity: quantity, harmonic: harmonic, method: activeMethod, in: sweeps) else {
                    leftOut.append(.init(sampleUID: uid, sample: sampleName, datasetID: datasetID, device: sweep.device, temperatureK: sweep.temperatureK, harmonic: harmonic, reason: "no value for \(quantity)(\(harmonic)ω)\(activeMethod.map { " \($0)" } ?? "")"))
                    continue
                }

                let varVal: Double?
                let label: String
                if isTemp {
                    varVal = sweep.temperatureK
                    label = Self.formatLabel(sweep.temperatureK, unit: variableUnit)
                } else {
                    let gVal = growthValuesByUID[uid]
                    varVal = gVal
                    label = gVal.map { Self.formatLabel($0, unit: variableUnit) } ?? sampleName
                }

                candidates.append(PartitionCandidate(
                    sampleUID: uid,
                    sampleName: sampleName,
                    substrate: substrate,
                    harmonic: harmonic,
                    value: val,
                    sweep: sweep,
                    groupLabel: label,
                    variableValue: varVal
                ))
            }

            // Partition by comparability:
            // - Always: substrate + harmonic + excitation (current & frequency)
            // - Growth variable: + temperature + device (or angle)
            // - Temperature variable: + sample + device
            let partitions = Self.partition(candidates, isTemp: isTemp, limits: limits)
            for part in partitions {
                guard let first = part.first else { continue }
                let grouped = Dictionary(grouping: part, by: \.groupLabel)
                if grouped.count < 2 {
                    for c in part {
                        leftOut.append(.init(
                            sampleUID: c.sampleUID,
                            sample: c.sampleName,
                            datasetID: c.sweep.datasetID,
                            device: c.sweep.device,
                            temperatureK: c.sweep.temperatureK,
                            harmonic: harmonic,
                            reason: "fewer than 2 comparable \(canonicalVariable) groups under substrate=\(first.substrate), I=\(Self.formatNum(abs(first.sweep.currentRmsA) * 1000)) mA\(isTemp ? ", device=\(first.sweep.device)" : ", T=\(Self.formatNum(first.sweep.temperatureK)) K")"
                        ))
                    }
                    continue
                }

                let meanTemp = part.map { $0.sweep.temperatureK }.reduce(0, +) / Double(part.count)
                let meanCurrent = part.map { abs($0.sweep.currentRmsA) }.reduce(0, +) / Double(part.count)
                var fixed: [String: String] = [
                    "substrate": first.substrate,
                    "harmonic": "\(harmonic)w",
                    "currentRmsA": String(format: "%.6g", meanCurrent)
                ]
                if let freq = first.sweep.frequencyHz {
                    fixed["frequencyHz"] = String(format: "%.6g", freq)
                }
                if isTemp {
                    fixed["sample"] = first.sampleName
                    fixed["device"] = first.sweep.device
                } else {
                    fixed["temperatureK"] = String(format: "%.4g", meanTemp)
                    if let dev = deviceFilter { fixed["device"] = dev }
                    else { fixed["device"] = first.sweep.device }
                }

                let groups = grouped.map { label, items in
                    CompareInput.Group(
                        label: label,
                        variableValue: items.first?.variableValue,
                        entries: items.map { c in
                            CompareInput.Entry(
                                sampleUID: c.sampleUID,
                                sample: c.sampleName,
                                device: c.sweep.device,
                                angleDeg: c.sweep.deviceAngleDeg,
                                value: c.value,
                                error: nil,
                                source: c.sweep.datasetID,
                                temperatureK: c.sweep.temperatureK,
                                currentRmsA: c.sweep.currentRmsA,
                                frequencyHz: c.sweep.frequencyHz
                            )
                        }
                    )
                }

                let input = CompareInput(
                    variable: canonicalVariable,
                    variableUnit: variableUnit,
                    quantity: quantity,
                    quantityUnit: quantityUnit,
                    harmonic: harmonic,
                    method: activeMethod,
                    fixedConditions: fixed,
                    groups: groups
                )
                let report = try CompareTool.run(input)
                try store.keep(report)

                var figureImagePath: String?
                var figureDataPath: String?
                if let figuresFolder {
                    let written = try Self.writeFigure(
                        report: report,
                        substrate: first.substrate,
                        harmonic: harmonic,
                        method: activeMethod,
                        folder: figuresFolder
                    )
                    figureImagePath = written.image
                    figureDataPath = written.data
                }

                results.append(Result(
                    id: report.id,
                    substrate: first.substrate,
                    harmonic: harmonic,
                    quantity: quantity,
                    quantityUnit: quantityUnit,
                    method: activeMethod,
                    temperatureK: isTemp ? nil : meanTemp,
                    currentRmsA: meanCurrent,
                    frequencyHz: first.sweep.frequencyHz,
                    device: first.sweep.device,
                    state: report.state.rawValue,
                    summary: report.summary,
                    report: report,
                    figureImage: figureImagePath,
                    figureData: figureDataPath
                ))
            }
        }

        results.sort {
            ($0.substrate, $0.harmonic, $0.temperatureK ?? -1, $0.currentRmsA, $0.device ?? "", $0.id)
                < ($1.substrate, $1.harmonic, $1.temperatureK ?? -1, $1.currentRmsA, $1.device ?? "", $1.id)
        }

        var notes: [String] = []
        if results.isEmpty {
            notes.append("No comparable groups were formed; see leftOut for reasons.")
        } else {
            notes.append("Comparability enforced: same substrate, harmonic, excitation (current & frequency)\(isTemp ? ", sample, and device" : ", temperature, and device").")
        }
        if !isTemp && results.contains(where: { $0.report.warnings.contains(where: { $0.contains("single observation") }) }) {
            notes.append("Groups with a single observation show no within-group spread.")
        }

        return Answer(
            library: rootURL.path,
            variable: canonicalVariable,
            variableUnit: variableUnit,
            quantity: quantity,
            quantityUnit: quantityUnit,
            method: activeMethod,
            samples: samples,
            results: results,
            leftOut: leftOut,
            notes: notes
        )
    }

    private enum GrowthExtraction {
        case value(Double)
        case missing(String)
    }

    private static func resolveTagIDs(_ name: String) -> [String] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fromFacts = GrowthSearchFacts.tagIDs(forField: trimmed)
        if !fromFacts.isEmpty { return fromFacts }
        // Case-insensitive match against GrowthTagDictionary IDs.
        if let match = GrowthTagDictionary.tags.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return [match.id]
        }
        return []
    }

    private static func extractGrowthValue(tagIDs: [String], entries: [MeasurementCatalogEntry], variableName: String) -> GrowthExtraction {
        guard let entry = entries.first else {
            return .missing("no catalog entry for sample")
        }
        if let layers = entry.growthLayers {
            var values: [Double] = []
            for layer in layers {
                for tagID in tagIDs {
                    if let val = layer[tagID], val.isFinite {
                        values.append(val)
                    }
                }
            }
            let unique = Set(values.map { (($0 * 1e9).rounded()) / 1e9 })
            if unique.isEmpty {
                return .missing("missing growth parameter \(variableName)")
            }
            if unique.count > 1 {
                return .missing("multiple growth layers have different \(variableName) values")
            }
            return .value(values[0])
        }
        // Legacy fallback when the Batch has not adopted Growth records.
        for tagID in tagIDs {
            if let val = entry.sampleNumericTags[tagID], val.isFinite {
                return .value(val)
            }
        }
        return .missing("missing growth parameter \(variableName)")
    }

    private static func partition(
        _ candidates: [PartitionCandidate],
        isTemp: Bool,
        limits: ThreeOmegaSampleComparison.Settings
    ) -> [[PartitionCandidate]] {
        let byKey = Dictionary(grouping: candidates) { c in
            CandidateKey(
                substrate: c.substrate,
                sampleUID: isTemp ? c.sampleUID : nil,
                device: c.sweep.device
            )
        }
        var out: [[PartitionCandidate]] = []
        for (_, items) in byKey.sorted(by: {
            ($0.key.substrate, $0.key.sampleUID ?? "", $0.key.device)
                < ($1.key.substrate, $1.key.sampleUID ?? "", $1.key.device)
        }) {
            if isTemp {
                // Cluster by excitation (current & frequency) only, keeping all temperatures together.
                let clusters = clusterByExcitation(items, limits: limits)
                out.append(contentsOf: clusters)
            } else {
                // Cluster by temperature, current, and frequency using the shared comparison tolerances.
                let clusters = ThreeOmegaSampleComparison.clusterByCondition(items, settings: limits) {
                    .init(
                        temperatureK: $0.sweep.temperatureK,
                        currentA: abs($0.sweep.currentRmsA),
                        frequencyHz: $0.sweep.frequencyHz,
                        tieBreaker: $0.sweep.datasetID
                    )
                }
                out.append(contentsOf: clusters)
            }
        }
        return out
    }

    private static func clusterByExcitation(
        _ items: [PartitionCandidate],
        limits: ThreeOmegaSampleComparison.Settings
    ) -> [[PartitionCandidate]] {
        let sorted = items.sorted {
            (abs($0.sweep.currentRmsA), $0.sweep.frequencyHz ?? -1, $0.sweep.datasetID)
                < (abs($1.sweep.currentRmsA), $1.sweep.frequencyHz ?? -1, $1.sweep.datasetID)
        }
        var groups: [[PartitionCandidate]] = []
        for item in sorted {
            let current = abs(item.sweep.currentRmsA)
            let freq = item.sweep.frequencyHz
            if let idx = groups.firstIndex(where: { group in
                guard let rep = group.first else { return false }
                let repCurrent = abs(rep.sweep.currentRmsA)
                let sameCurrent = abs(current - repCurrent) <= limits.currentRelativeTolerance * max(current, repCurrent)
                let sameFreq: Bool = switch (freq, rep.sweep.frequencyHz) {
                case let (a?, b?): abs(a - b) <= limits.frequencyRelativeTolerance * max(abs(a), abs(b))
                case (nil, nil): true
                default: false
                }
                return sameCurrent && sameFreq
            }) {
                groups[idx].append(item)
            } else {
                groups.append([item])
            }
        }
        return groups
    }

    private struct CandidateKey: Hashable {
        var substrate: String
        var sampleUID: String?
        var device: String
    }

    private static func formatNum(_ value: Double) -> String {
        if value == 0 { return "0" }
        return String(format: "%.4g", value)
    }

    private static func formatLabel(_ value: Double, unit: String?) -> String {
        let num = formatNum(value)
        if let unit, !unit.isEmpty { return "\(num) \(unit)" }
        return num
    }

    private static func writeFigure(
        report: CompareReport,
        substrate: String,
        harmonic: Int,
        method: String?,
        folder: URL
    ) throws -> (image: String, data: String) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let imageURL = folder.appending(path: "\(report.id).png", directoryHint: .notDirectory)
        let dataURL = folder.appending(path: "\(report.id).json", directoryHint: .notDirectory)

        var scatterX: [Double] = []
        var scatterY: [Double] = []
        var meanX: [Double] = []
        var meanY: [Double] = []
        var points: [FigurePoint] = []

        for (index, group) in report.input.groups.enumerated() {
            let xCoord = group.variableValue ?? Double(index)
            for entry in group.entries {
                scatterX.append(xCoord)
                scatterY.append(entry.value)
                points.append(FigurePoint(
                    groupLabel: group.label,
                    x: group.variableValue,
                    y: entry.value,
                    sample: entry.sample,
                    sampleUID: entry.sampleUID,
                    device: entry.device,
                    datasetID: entry.source
                ))
            }
            if let summary = report.groupSummaries.first(where: { $0.label == group.label }) {
                meanX.append(xCoord)
                meanY.append(summary.mean)
            }
        }

        let xLabel = report.input.variableUnit.map { "\(report.input.variable) (\($0))" } ?? report.input.variable
        let harmonicText = "(\(harmonic)ω)"
        let methodText = method.map { " \($0)" } ?? ""
        let yLabel = report.input.quantityUnit.isEmpty
            ? "\(report.input.quantity)\(harmonicText)\(methodText)"
            : "\(report.input.quantity)\(harmonicText)\(methodText) (\(report.input.quantityUnit))"

        let series: [WorkbenchPlotSeries] = [
            WorkbenchPlotSeries(
                label: "Mean",
                x: meanX,
                y: meanY,
                sourceRef: nil,
                renderMode: .line,
                renderModeLocked: true,
                lineWidth: 1.6,
                metadata: ["seriesRole": "mean", "stableSemanticID": "compare-mean"],
                colorSlot: 0
            ),
            WorkbenchPlotSeries(
                label: "Observations",
                x: scatterX,
                y: scatterY,
                sourceRef: nil,
                renderMode: .scatter,
                renderModeLocked: true,
                lineWidth: 1.0,
                metadata: ["seriesRole": "observations", "stableSemanticID": "compare-obs"],
                colorSlot: 1
            )
        ]

        let payload = WorkbenchPlotPayload(
            workflowID: WorkflowKey.threeOmega.rawValue,
            workflowDisplayName: "3w",
            title: "\(yLabel) vs \(xLabel) · \(substrate)",
            axisMapping: WorkbenchAxisMapping(xField: xLabel, yField: yLabel),
            series: series,
            legendDimension: "Series"
        )
        var options = WorkbenchChartRenderer.Options()
        options.width = 800
        options.height = 560
        options.pixelScale = 2.0
        let rendered = try WorkbenchRenderPipeline.render(WorkbenchRenderPipeline.Input(payload: payload, baseOptions: options, showTitle: true))
        try rendered.imageData.write(to: imageURL, options: .atomic)

        let figData = FigureData(
            reportID: report.id,
            variable: report.input.variable,
            variableUnit: report.input.variableUnit,
            quantity: report.input.quantity,
            quantityUnit: report.input.quantityUnit,
            harmonic: harmonic,
            method: method,
            substrate: substrate,
            points: points,
            summary: report.summary
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(figData).write(to: dataURL, options: .atomic)
        return (imageURL.path, dataURL.path)
    }
}

private extension CompareOfSamples {
    struct PartitionCandidate {
        var sampleUID: String
        var sampleName: String
        var substrate: String
        var harmonic: Int
        var value: Double
        var sweep: ThreeOmegaReadOnlyAnalysis.Sweep
        var groupLabel: String
        var variableValue: Double?
    }
}
