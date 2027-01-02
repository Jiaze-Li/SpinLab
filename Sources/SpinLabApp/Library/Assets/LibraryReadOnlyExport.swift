// Full-fidelity read-only CSV + metadata export of a stored measurement table Dataset (#1012 Stage 1).
import Foundation
import SpinLabCore
import SpinLabDomain

struct ExportedColumnDescription: Codable, Equatable, Sendable {
    var index: Int
    var csvColumnName: String
    var stableSourceKey: String
    var sourceColumnIndex: Int
    var rawHeader: String?
    var instrumentChannelLabel: String?
    var physicalQuantity: String?
    var unit: String
    var sourceUnit: String?
    var harmonic: String?
    var component: String?
    var amplitudeBasis: String?
    var valueOrigin: String?
    var role: String?
    var channelSlot: String?
    var meaningConfirmed: Bool
    var meaningNote: String
}

struct LibraryExportTableReport: Codable, Equatable, Sendable {
    var schema = "spinlab.library-export-table/v1"
    var datasetID: String
    var datasetFormat: String
    var codecVersion: Int
    var revision: Int
    var datasetSHA256: String?
    var sourceID: String
    var sourceSHA256: String?
    var originalFileName: String
    var sampleUID: String
    var sampleDisplayName: String
    var batchID: String
    var workflow: ProvenancedValue
    var measuredAt: ProvenancedValue
    var conditions: [String: ProvenancedValue]
    var effectiveChannels: [EffectiveChannel]?
    var mappingProvenance: MappingProvenanceSnapshot?
    var rowCount: Int
    var columnCount: Int
    var tableFile: String
    var tableSHA256: String
    var metadataFile: String
    var columns: [ExportedColumnDescription]
    var diagnostics: [MeasurementTableCodec.StoredDiagnostic]
    var conflicts: [SourceConflict]
}

enum LibraryReadOnlyTableExport {
    static func run(
        datasetID: String, outputFolder: URL, rootURL: URL, service: LibraryAssetService
    ) throws -> LibraryExportTableReport {
        let catalog = try service.listMeasurementCatalog(
            query: MeasurementCatalogQuery(datasetID: datasetID), includeSourceOnly: false, rootURL: rootURL
        )
        guard let entry = catalog.datasets.first else {
            throw LibraryAssetError.assetNotFound(datasetID)
        }
        guard entry.datasetFormat == MeasurementTableCodec.format else {
            throw LibraryAssetError.invalidPayload("dataset '\(datasetID)' is format '\(entry.datasetFormat)', not '\(MeasurementTableCodec.format)'")
        }
        let hashMeta = try service.datasetHashMetadata(datasetID: datasetID, rootURL: rootURL)
        let loaded = try service.loadDatasetForAnalysis(
            datasetID: datasetID, codec: VersionedMeasurementTableCodec(), rootURL: rootURL
        )

        let sourceMetas = try service.activeSourceReadMetadata(sampleUIDs: [entry.sampleUID], rootURL: rootURL)
        let sourceMeta = sourceMetas[entry.sourceID]
        let conflicts = LibrarySourceConflictDetector.detect(in: Array(sourceMetas.values))
            .filter { $0.sources.contains { $0.sourceID == entry.sourceID } }

        let codecVersion: Int
        let rowCount: Int
        let mappingProvenance: MappingProvenanceSnapshot?
        let diagnostics: [MeasurementDiagnostic]
        let columnArrays: [[Double]]
        let descriptions: [ExportedColumnDescription]

        switch loaded.dataset {
        case let .standardized(table):
            codecVersion = MeasurementTableCodec.mappedCodecVersion
            rowCount = table.rowCount
            mappingProvenance = table.mappingProvenance
            diagnostics = table.diagnostics
            let names = uniqueColumnNames(table.columns.map { ($0.rawLabel, $0.stableSourceKey, $0.sourceColumnIndex) })
            columnArrays = table.columns.map(\.values)
            descriptions = zip(table.columns.indices, table.columns).map { idx, col in
                let sem = col.semantics
                return ExportedColumnDescription(
                    index: idx,
                    csvColumnName: names[idx],
                    stableSourceKey: col.stableSourceKey,
                    sourceColumnIndex: col.sourceColumnIndex,
                    rawHeader: col.rawLabel,
                    instrumentChannelLabel: col.instrumentChannelLabel,
                    physicalQuantity: sem?.quantity.rawValue,
                    unit: unitText(col.valueUnit),
                    sourceUnit: col.sourceUnit.map(unitText),
                    harmonic: sem.map { harmonicText($0.harmonic) },
                    component: sem?.component?.rawValue,
                    amplitudeBasis: sem?.amplitudeBasis?.rawValue,
                    valueOrigin: sem?.valueOrigin.rawValue,
                    role: sem?.role?.rawValue,
                    channelSlot: sem?.channelSlot,
                    meaningConfirmed: sem != nil,
                    meaningNote: sem != nil ? "已确认映射语义" : "未映射辅助列，含义未确认"
                )
            }
        case let .legacyUnmapped(measurement):
            codecVersion = MeasurementTableCodec.codecVersion
            rowCount = measurement.rowCount
            mappingProvenance = nil
            diagnostics = measurement.diagnostics
            let names = uniqueColumnNames(measurement.signals.map { ($0.rawLabel, $0.stableSourceKey, $0.sourceColumnIndex) })
            columnArrays = measurement.signals.map(\.values)
            descriptions = zip(measurement.signals.indices, measurement.signals).map { idx, col in
                ExportedColumnDescription(
                    index: idx,
                    csvColumnName: names[idx],
                    stableSourceKey: col.stableSourceKey,
                    sourceColumnIndex: col.sourceColumnIndex,
                    rawHeader: col.rawLabel,
                    instrumentChannelLabel: col.instrumentChannelLabel,
                    physicalQuantity: col.physicalQuantityID?.rawValue,
                    unit: unitText(col.sourceUnit),
                    sourceUnit: unitText(col.sourceUnit),
                    harmonic: nil,
                    component: nil,
                    amplitudeBasis: nil,
                    valueOrigin: nil,
                    role: nil,
                    channelSlot: nil,
                    meaningConfirmed: false,
                    meaningNote: "原始未映射表格，含义未确认"
                )
            }
        }

        let header = descriptions.map(\.csvColumnName)
        var rows: [[String]] = []
        rows.reserveCapacity(rowCount)
        for rowIndex in 0..<rowCount {
            rows.append(columnArrays.map { String($0[rowIndex]) })
        }
        let csvData = Data(CSVText.table([header] + rows).utf8)
        let tableSHA = AssetHashing.sha256Hex(csvData)

        let tableURL = outputFolder.appending(path: "table.csv")
        let metadataURL = outputFolder.appending(path: "metadata.json")
        let report = LibraryExportTableReport(
            datasetID: entry.datasetID,
            datasetFormat: entry.datasetFormat,
            codecVersion: codecVersion,
            revision: loaded.revision,
            datasetSHA256: hashMeta.sha256,
            sourceID: entry.sourceID,
            sourceSHA256: sourceMeta?.sha256,
            originalFileName: entry.originalFileName,
            sampleUID: entry.sampleUID,
            sampleDisplayName: entry.sampleDisplayName,
            batchID: entry.batchID,
            workflow: ProvenancedValue.recorded(entry.workflowID, origin: entry.workflowOrigin),
            measuredAt: ProvenancedValue.recorded(entry.measuredAt, origin: entry.measuredAtOrigin),
            conditions: entry.conditions.mapValues { ProvenancedValue.recorded($0.value, origin: $0.origin) },
            effectiveChannels: entry.effectiveChannels,
            mappingProvenance: mappingProvenance,
            rowCount: rowCount,
            columnCount: descriptions.count,
            tableFile: tableURL.path,
            tableSHA256: tableSHA,
            metadataFile: metadataURL.path,
            columns: descriptions,
            diagnostics: diagnostics.map {
                MeasurementTableCodec.StoredDiagnostic(
                    code: $0.code, message: $0.message, columnKey: $0.columnKey, rowIndex: $0.rowIndex
                )
            },
            conflicts: conflicts
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let metaData = try encoder.encode(report)

        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        try AtomicFileWriter().commit([
            AtomicWriteEntry(destinationURL: tableURL, data: csvData),
            AtomicWriteEntry(destinationURL: metadataURL, data: metaData),
        ])
        return report
    }

    private static func uniqueColumnNames(_ items: [(rawLabel: String?, stableSourceKey: String, sourceColumnIndex: Int)]) -> [String] {
        let baseNames = items.map { item -> String in
            let trimmed = item.rawLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? item.stableSourceKey : trimmed
        }
        var counts: [String: Int] = [:]
        for name in baseNames { counts[name, default: 0] += 1 }
        return zip(baseNames, items).map { name, item in
            (counts[name] ?? 0) > 1 ? "\(name) (col \(item.sourceColumnIndex))" : name
        }
    }

    private static func unitText(_ tag: PhysicalQuantityUnitTag) -> String {
        if let symbol = tag.symbol { return symbol }
        switch tag {
        case let .raw(text): return text
        case .undeclared: return "undeclared"
        default: return "undeclared"
        }
    }

    private static func harmonicText(_ harmonic: HarmonicSpec) -> String {
        switch harmonic {
        case .dc: return "dc"
        case let .order(n): return "\(n)"
        case .unknown: return "unknown"
        case .unspecified: return "unspecified"
        }
    }
}
