import Foundation
import SpinLabDomain

// MARK: - Task 11 P2a — the mapped form of `measurement_table_v1` (codec version 2)
//
// A mapped Dataset stores exactly one set of numbers, and `unit` always names the unit of those
// stored numbers (canonical for mapped columns, the source unit for unmapped auxiliary columns).
// It is deliberately a different type from `LoadedMeasurement`: raw-unit consumers cannot receive
// already converted values by accident.

struct MappingProvenanceSnapshot: Codable, Equatable, Sendable {
    let profileID: String
    let profileVersion: Int
    let profileContentHash: String
    let profileSnapshotJSON: String
    let contextDigest: String
    let appliedAt: String
}

/// The confirmed facts that were in force when the Dataset was made.
struct EffectiveContextSnapshot: Codable, Equatable, Sendable {
    let workflowID: String?
    let conditions: [String: ContextConditionValue]
    let effectiveChannels: [EffectiveChannel]?
    let deviceScope: MeasurementDeviceScope
}

enum MeasurementDeviceScope: String, Codable, Equatable, Sendable {
    /// Signals belong to confirmed PPMS channels.
    case channelScoped
    /// The whole file is one device; its channel is the virtual `file`.
    case singleDevice
}

struct SemanticDatasetColumn: Sendable {
    let stableSourceKey: String
    let sourceColumnIndex: Int
    let rawLabel: String?
    let instrumentChannelLabel: String?
    /// Values in `valueUnit`.
    let values: [Double]
    let valueUnit: PhysicalQuantityUnitTag
    /// Unit of the original file (audit only).
    let sourceUnit: PhysicalQuantityUnitTag?
    /// `nil` = kept faithfully but unmapped; analysis must not read it.
    let semantics: MeasurementColumnSemantics?
}

struct StandardizedTableDataset: Sendable {
    let loaderFormat: MeasurementFileFormat
    let rowCount: Int
    let columns: [SemanticDatasetColumn]
    let diagnostics: [MeasurementDiagnostic]
    let rawMetadata: MeasurementRawMetadata?
    let mappingProvenance: MappingProvenanceSnapshot
    let effectiveContext: EffectiveContextSnapshot
}

enum DecodedMeasurementTable: Sendable {
    /// Codec version 1: faithful loader output in source units, not semantically mapped.
    case legacyUnmapped(LoadedMeasurement)
    /// Codec version 2: mapped, unit-normalized Dataset.
    case standardized(StandardizedTableDataset)

    var isSemanticallyMapped: Bool {
        if case .standardized = self { return true }
        return false
    }
}

/// Reads either version of a table Dataset and says which one it is.
struct VersionedMeasurementTableCodec: DatasetPayloadCodec {
    var datasetFormat: String { MeasurementTableCodec.format }

    func decode(files: [String: Data]) throws -> DecodedMeasurementTable {
        switch try MeasurementTableCodec.storedVersion(files: files) {
        case MeasurementTableCodec.codecVersion: return .legacyUnmapped(try MeasurementTableCodec().decode(files: files))
        case MeasurementTableCodec.mappedCodecVersion: return .standardized(try MeasurementTableCodec.decodeMapped(files: files))
        case let other: throw MeasurementTableCodec.CodecError.unsupportedVersion(other)
        }
    }
}

extension MeasurementTableCodec {
    static let mappedCodecVersion = 2

    private struct VersionProbe: Decodable { let codecVersion: Int }

    struct StoredMappedColumn: Codable {
        let stableSourceKey: String
        let sourceColumnIndex: Int
        let rawLabel: String?
        let unit: StoredUnit
        let sourceUnit: StoredUnit?
        let physicalQuantityID: String?
        let instrumentChannelLabel: String?
        let semantics: MeasurementColumnSemantics?
    }

    struct StoredMappedTable: Codable {
        let codecVersion: Int
        let loaderFormat: String
        let rowCount: Int
        let columns: [StoredMappedColumn]
        let diagnostics: [StoredDiagnostic]
        let rawMetadata: MeasurementRawMetadata?
        let mappingProvenance: MappingProvenanceSnapshot
        let effectiveContextSnapshot: EffectiveContextSnapshot
    }

    static func storedVersion(files: [String: Data]) throws -> Int {
        guard let columns = files[columnsFile] else { throw CodecError.invalidShape("columns.json is missing") }
        return try JSONDecoder().decode(VersionProbe.self, from: columns).codecVersion
    }

    static func encode(mapped dataset: StandardizedTableDataset) throws -> StandardizedDatasetContent {
        guard !dataset.columns.isEmpty else { throw CodecError.invalidShape("no columns") }
        for column in dataset.columns {
            guard column.values.count == dataset.rowCount else {
                throw CodecError.invalidShape("column '\(column.stableSourceKey)' has \(column.values.count) values, expected \(dataset.rowCount)")
            }
            try validateMappedUnit(column.semantics, unit: column.valueUnit, key: column.stableSourceKey)
        }
        let stored = StoredMappedTable(
            codecVersion: mappedCodecVersion, loaderFormat: dataset.loaderFormat.rawValue, rowCount: dataset.rowCount,
            columns: dataset.columns.map {
                StoredMappedColumn(
                    stableSourceKey: $0.stableSourceKey, sourceColumnIndex: $0.sourceColumnIndex, rawLabel: $0.rawLabel,
                    unit: storedUnit($0.valueUnit), sourceUnit: $0.sourceUnit.map(storedUnit),
                    physicalQuantityID: $0.semantics?.quantity.rawValue,
                    instrumentChannelLabel: $0.instrumentChannelLabel, semantics: $0.semantics
                )
            },
            diagnostics: dataset.diagnostics.map {
                StoredDiagnostic(code: $0.code, message: $0.message, columnKey: $0.columnKey, rowIndex: $0.rowIndex)
            },
            rawMetadata: dataset.rawMetadata, mappingProvenance: dataset.mappingProvenance,
            effectiveContextSnapshot: dataset.effectiveContext
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return StandardizedDatasetContent(format: format, files: [
            StandardizedFile(name: columnsFile, data: try encoder.encode(stored)),
            StandardizedFile(name: valuesFile, data: encodeValues(dataset.columns.map(\.values), rowCount: dataset.rowCount))
        ])
    }

    static func decodeMapped(files: [String: Data]) throws -> StandardizedTableDataset {
        guard let columnsData = files[columnsFile], let valuesData = files[valuesFile] else {
            throw CodecError.invalidShape("columns.json or values.bin is missing")
        }
        let version = try storedVersion(files: files)
        guard version == mappedCodecVersion else { throw CodecError.unsupportedVersion(version) }
        let stored = try JSONDecoder().decode(StoredMappedTable.self, from: columnsData)
        guard let format = MeasurementFileFormat(rawValue: stored.loaderFormat) else {
            throw CodecError.unknownLoaderFormat(stored.loaderFormat)
        }
        let values = try decodeValues(valuesData, columnCount: stored.columns.count, rowCount: stored.rowCount)
        let columns = try zip(stored.columns, values).map { column, values in
            let tag = try unit(column.unit)
            try validateMappedUnit(column.semantics, unit: tag, key: column.stableSourceKey)
            return SemanticDatasetColumn(
                stableSourceKey: column.stableSourceKey, sourceColumnIndex: column.sourceColumnIndex,
                rawLabel: column.rawLabel, instrumentChannelLabel: column.instrumentChannelLabel, values: values,
                valueUnit: tag, sourceUnit: try column.sourceUnit.map { try unit($0) }, semantics: column.semantics
            )
        }
        return StandardizedTableDataset(
            loaderFormat: format, rowCount: stored.rowCount, columns: columns,
            diagnostics: stored.diagnostics.map {
                MeasurementDiagnostic(code: $0.code, message: $0.message, columnKey: $0.columnKey, rowIndex: $0.rowIndex)
            },
            rawMetadata: stored.rawMetadata, mappingProvenance: stored.mappingProvenance,
            effectiveContext: stored.effectiveContextSnapshot
        )
    }

    /// A mapped column must be legal and stored in its canonical unit.
    private static func validateMappedUnit(
        _ semantics: MeasurementColumnSemantics?, unit: PhysicalQuantityUnitTag, key: String
    ) throws {
        guard let semantics else { return }
        if let violation = semantics.violation { throw CodecError.invalidShape("column '\(key)': \(violation)") }
        guard unit == MeasurementUnitCatalog.canonical(for: semantics.unitFamily) else {
            throw CodecError.invalidShape("column '\(key)' is not stored in its canonical unit")
        }
    }
}
