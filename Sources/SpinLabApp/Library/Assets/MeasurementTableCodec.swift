import Foundation
import SpinLabDomain

// MARK: - WP2 — standard table Dataset (`measurement_table_v1`)
//
// One faithful, workflow-neutral encoding of a `LoadedMeasurement`: every column in file order with
// its label, unit, quantity tag and the loader diagnostics, values as column-major IEEE 754
// Float64 (little endian, NaN bit patterns preserved). No scientific interpretation lives here:
// what a column *means* (channels, harmonics, Rxy) stays in workflow code (K12).
// Measurement context is never written into the Dataset (K7).

struct MeasurementTableCodec: DatasetPayloadCodec {
    static let format = "measurement_table_v1"
    static let codecVersion = 1
    static let columnsFile = "columns.json"
    static let valuesFile = "values.bin"

    var datasetFormat: String { Self.format }

    // MARK: Stored form

    struct StoredUnit: Codable, Equatable {
        /// `magneticField`, `temperature`, `current`, `resistance`, `voltage`, `angle`, `frequency`,
        /// `raw`, `undeclared`.
        let kind: String
        let value: String?
    }

    struct StoredColumn: Codable, Equatable {
        let stableSourceKey: String
        let sourceColumnIndex: Int
        let rawLabel: String?
        let unit: StoredUnit
        let physicalQuantityID: String?
        let instrumentChannelLabel: String?
    }

    struct StoredDiagnostic: Codable, Equatable {
        let code: String
        let message: String
        let columnKey: String?
        let rowIndex: Int?
    }

    struct StoredTable: Codable, Equatable {
        let codecVersion: Int
        let loaderFormat: String
        let rowCount: Int
        let columns: [StoredColumn]
        let diagnostics: [StoredDiagnostic]
        let rawMetadata: MeasurementRawMetadata?
    }

    enum CodecError: Error, Equatable {
        case unsupportedVersion(Int)
        case unknownLoaderFormat(String)
        case unknownUnit(kind: String, value: String?)
        case unknownQuantity(String)
        case valuesSizeMismatch(expected: Int, actual: Int)
        case invalidShape(String)
        /// A mapped (version 2) Dataset was asked for through the raw-unit interface.
        case requiresSemanticConsumer
    }

    // MARK: Encode

    static func encode(_ measurement: LoadedMeasurement) throws -> StandardizedDatasetContent {
        guard !measurement.signals.isEmpty else { throw CodecError.invalidShape("no columns") }
        for column in measurement.signals where column.values.count != measurement.rowCount {
            throw CodecError.invalidShape("column '\(column.stableSourceKey)' has \(column.values.count) values, expected \(measurement.rowCount)")
        }
        let stored = StoredTable(
            codecVersion: codecVersion,
            loaderFormat: measurement.format.rawValue,
            rowCount: measurement.rowCount,
            columns: measurement.signals.map { column in
                StoredColumn(
                    stableSourceKey: column.stableSourceKey, sourceColumnIndex: column.sourceColumnIndex,
                    rawLabel: column.rawLabel, unit: storedUnit(column.sourceUnit),
                    physicalQuantityID: column.physicalQuantityID?.rawValue,
                    instrumentChannelLabel: column.instrumentChannelLabel
                )
            },
            diagnostics: measurement.diagnostics.map {
                StoredDiagnostic(code: $0.code, message: $0.message, columnKey: $0.columnKey, rowIndex: $0.rowIndex)
            },
            rawMetadata: measurement.rawMetadata
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = encodeValues(measurement.signals.map(\.values), rowCount: measurement.rowCount)
        return StandardizedDatasetContent(format: format, files: [
            StandardizedFile(name: columnsFile, data: try encoder.encode(stored)),
            StandardizedFile(name: valuesFile, data: bytes)
        ])
    }

    // MARK: Decode

    func decode(files: [String: Data]) throws -> LoadedMeasurement {
        guard let columnsData = files[Self.columnsFile], let valuesData = files[Self.valuesFile] else {
            throw CodecError.invalidShape("columns.json or values.bin is missing")
        }
        let version = try Self.storedVersion(files: files)
        guard version != Self.mappedCodecVersion else { throw CodecError.requiresSemanticConsumer }
        guard version == Self.codecVersion else { throw CodecError.unsupportedVersion(version) }
        let stored = try JSONDecoder().decode(StoredTable.self, from: columnsData)
        guard let format = MeasurementFileFormat(rawValue: stored.loaderFormat) else {
            throw CodecError.unknownLoaderFormat(stored.loaderFormat)
        }
        let allValues = try Self.decodeValues(valuesData, columnCount: stored.columns.count, rowCount: stored.rowCount)
        var columns: [MeasurementColumn] = []
        for (index, column) in stored.columns.enumerated() {
            var quantity: PhysicalQuantityID?
            if let raw = column.physicalQuantityID {
                guard let known = PhysicalQuantityID(rawValue: raw) else { throw CodecError.unknownQuantity(raw) }
                quantity = known
            }
            columns.append(MeasurementColumn(
                stableSourceKey: column.stableSourceKey, rawLabel: column.rawLabel,
                sourceColumnIndex: column.sourceColumnIndex, values: allValues[index],
                sourceUnit: try Self.legacyUnit(column.unit), physicalQuantityID: quantity,
                instrumentChannelLabel: column.instrumentChannelLabel
            ))
        }
        return LoadedMeasurement(
            sourceFilePath: "", format: format, signals: columns, rowCount: stored.rowCount,
            diagnostics: stored.diagnostics.map {
                MeasurementDiagnostic(code: $0.code, message: $0.message, columnKey: $0.columnKey, rowIndex: $0.rowIndex)
            },
            rawMetadata: stored.rawMetadata
        )
    }

    // MARK: Values (column-major Float64, little endian)

    static func encodeValues(_ columns: [[Double]], rowCount: Int) -> Data {
        var bytes = Data(capacity: columns.count * rowCount * 8)
        for column in columns {
            for value in column {
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
            }
        }
        return bytes
    }

    static func decodeValues(_ data: Data, columnCount: Int, rowCount: Int) throws -> [[Double]] {
        guard columnCount > 0, rowCount >= 0 else { throw CodecError.invalidShape("no columns") }
        let (cells, overflow) = columnCount.multipliedReportingOverflow(by: rowCount)
        let expected = cells.multipliedReportingOverflow(by: 8)
        guard !overflow, !expected.overflow else { throw CodecError.invalidShape("table dimensions overflow") }
        guard data.count == expected.partialValue else {
            throw CodecError.valuesSizeMismatch(expected: expected.partialValue, actual: data.count)
        }
        return (0..<columnCount).map { index in
            var values = [Double](); values.reserveCapacity(rowCount)
            let base = index * rowCount * 8
            for row in 0..<rowCount {
                let offset = base + row * 8
                var bits: UInt64 = 0
                for byte in 0..<8 { bits |= UInt64(data[data.startIndex + offset + byte]) << (8 * UInt64(byte)) }
                values.append(Double(bitPattern: bits))
            }
            return values
        }
    }

    /// Version 1 never stored the unit families introduced with version 2.
    private static func legacyUnit(_ stored: StoredUnit) throws -> PhysicalQuantityUnitTag {
        switch stored.kind {
        case "resistance", "voltage", "angle", "frequency": throw CodecError.unknownUnit(kind: stored.kind, value: stored.value)
        default: return try unit(stored)
        }
    }

    // MARK: Unit mapping (explicit and reversible; an unknown value fails instead of becoming "undeclared")

    static func storedUnit(_ tag: PhysicalQuantityUnitTag) -> StoredUnit {
        switch tag {
        case let .magneticField(unit): return StoredUnit(kind: "magneticField", value: unit.rawValue)
        case let .temperature(unit): return StoredUnit(kind: "temperature", value: unit.rawValue)
        case let .current(unit): return StoredUnit(kind: "current", value: unit.rawValue)
        case let .resistance(unit): return StoredUnit(kind: "resistance", value: unit.rawValue)
        case let .voltage(unit): return StoredUnit(kind: "voltage", value: unit.rawValue)
        case let .angle(unit): return StoredUnit(kind: "angle", value: unit.rawValue)
        case let .frequency(unit): return StoredUnit(kind: "frequency", value: unit.rawValue)
        case let .raw(text): return StoredUnit(kind: "raw", value: text)
        case .undeclared: return StoredUnit(kind: "undeclared", value: nil)
        }
    }

    static func unit(_ stored: StoredUnit) throws -> PhysicalQuantityUnitTag {
        switch (stored.kind, stored.value) {
        case let ("magneticField", value?):
            guard let unit = MagneticFieldUnit(rawValue: value) else { throw CodecError.unknownUnit(kind: stored.kind, value: value) }
            return .magneticField(unit)
        case let ("temperature", value?):
            guard let unit = TemperatureUnit(rawValue: value) else { throw CodecError.unknownUnit(kind: stored.kind, value: value) }
            return .temperature(unit)
        case let ("current", value?):
            guard let unit = CurrentUnit(rawValue: value) else { throw CodecError.unknownUnit(kind: stored.kind, value: value) }
            return .current(unit)
        case let ("resistance", value?):
            guard let unit = ResistanceUnit(rawValue: value) else { throw CodecError.unknownUnit(kind: stored.kind, value: value) }
            return .resistance(unit)
        case let ("voltage", value?):
            guard let unit = VoltageUnit(rawValue: value) else { throw CodecError.unknownUnit(kind: stored.kind, value: value) }
            return .voltage(unit)
        case let ("angle", value?):
            guard let unit = AngleUnit(rawValue: value) else { throw CodecError.unknownUnit(kind: stored.kind, value: value) }
            return .angle(unit)
        case let ("frequency", value?):
            guard let unit = FrequencyUnit(rawValue: value) else { throw CodecError.unknownUnit(kind: stored.kind, value: value) }
            return .frequency(unit)
        case let ("raw", value?): return .raw(value)
        case ("undeclared", nil): return .undeclared
        default: throw CodecError.unknownUnit(kind: stored.kind, value: stored.value)
        }
    }
}
