import Foundation

// MARK: - XY Rotation Data Contracts

/// Source file format for XY Rotation measurements.
enum XYRotationFileKind: String, Codable, Hashable, Sendable {
    case lvm
    case dat
}

/// One angle-sweep at a given temperature.
struct XYRotationAngleSweep: Codable, Hashable, Sendable, Identifiable {
    var id: String {
        if measurementFilePath == nil, let sourceHitID { return sourceHitID }
        let path = measurementFilePath ?? ""
        let pathHash = path.isEmpty ? stem : String(path.hashValue)
        return "\(pathHash)_\(String(format: "%.1f", temperatureK))K"
    }

    var temperatureK: Double
    var stem: String
    var sourceKind: XYRotationFileKind
    var angleDeg: [Double]
    var resistanceXX: [Double]
    var resistanceXY: [Double]?
    var defaultPhiOffset: Double
    var measurementFilePath: String?

    /// Sample metadata carried from search hit for legend resolution (v5.3.4).
    /// Optional so legacy packs without this field decode safely.
    var sampleMetadata: [String: String]?

    /// The originating `WorkflowMeasurementSearchHit.id`, carried through so the
    /// rendered series can be looked up directly from Selected-hits state without fuzzy matching.
    /// Optional so legacy packs without this field decode safely.
    var sourceHitID: String? = nil
}

/// Aggregated result from ingesting multiple XY Rotation files.
struct XYRotationIngestionResult: Codable, Hashable, Sendable, DeviceScopedIngestionResult {
    var sweeps: [XYRotationAngleSweep] = []
    var device: String = ""
    var warnings: [String] = []
}

/// Tab identifiers for the XY Rotation workbench.
enum XYRotationWorkbenchTab: String, CaseIterable, Hashable, Identifiable {
    case combined
    case rxxVsPhi
    case rxyVsPhi

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .combined: return "Rxx + Rxy vs φ"
        case .rxxVsPhi: return "Rxx vs φ"
        case .rxyVsPhi: return "Rxy vs φ"
        }
    }
}
