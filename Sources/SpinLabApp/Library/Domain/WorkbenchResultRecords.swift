import Foundation
import SpinLabDomain

// Read models for stored chart references, measurements and run manifests.

struct WorkbenchAxisMapping: Codable, Hashable, Sendable {
    var xField: String
    var yField: String
}

enum OverrideSource: String, Codable, Hashable, Sendable {
    /// User manually entered a corrected value before persisting.
    case manual
    /// Value was supplied by an import/batch pipeline rather than live computation.
    case `import`
    /// Value was updated by a re-computation pass (e.g. algorithm update).
    case recompute
}

struct WorkbenchMetricOverrideInfo: Codable, Hashable, Sendable {
    var oldValue: Double
    var newValue: Double
    var reason: String
    /// How this override was produced (Adj-7).
    var source: OverrideSource
    var at: Date
}

struct WorkbenchMetricRecord: Codable, Hashable, Identifiable, Sendable {
    var recordID: String
    var sampleKey: String
    var displayKey: String
    var workflowID: String
    var metric: String
    var value: Double
    var canonicalUnit: String
    var displayUnitHint: String?
    var conditions: [String: String] = [:]
    var generatedAt: Date
    var runID: String
    var overrideInfo: WorkbenchMetricOverrideInfo?
    var id: String { recordID }
}

struct WorkbenchRunManifest: Codable, Hashable, Identifiable, Sendable {
    var schemaVersion: Int = 1
    var manifestID: String
    var runID: String
    var workflowID: String
    var inputFiles: [String]
    var filters: [String: String]
    var axisMapping: WorkbenchAxisMapping
    var semanticParams: [String: String]
    var outputImagePath: String
    var generatedAt: Date
    var appVersion: String

    var id: String { manifestID }
}

/// Keys under which the Library stores the results of the 3ω Workbench tabs, in display order; stored keys
/// not listed sort after these. The Workbench takes its tab keys and tab order from here. The raw value is
/// stored: never rename one.
enum ThreeOmegaTabKey: String, CaseIterable {
    case rahe, fieldSweep1omega, fieldSweep3omega, rahe1omegaVsT, rahe3omegaVsT
    case rahe1omegaVsDevice, rahe3omegaVsDevice, hcVsT, rtCurve, scaling, temperatureDependence
}

struct WorkbenchResultReference: Codable, Hashable, Sendable {
    var chartIdentityKey: String
    var chartImagePath: String
    var manifestPath: String
    var workflowID: String
    var generatedAt: Date
    var tabKey: String?

    /// Returns stored `tabKey` if present, otherwise infers from `chartImagePath` filename prefix.
    var resolvedTabKey: String? {
        if let tabKey { return tabKey }
        let filename = URL(fileURLWithPath: chartImagePath).lastPathComponent
        if filename.hasPrefix("R1ω_") || filename.hasPrefix("R1\u{03C9}_")   { return ThreeOmegaTabKey.fieldSweep1omega.rawValue }
        if filename.hasPrefix("R3ω_") || filename.hasPrefix("R3\u{03C9}_")   { return ThreeOmegaTabKey.fieldSweep3omega.rawValue }
        if filename.hasPrefix("RAHE1ω") || filename.hasPrefix("RAHE1\u{03C9}") { return ThreeOmegaTabKey.rahe1omegaVsT.rawValue }
        if filename.hasPrefix("RAHE3ω") || filename.hasPrefix("RAHE3\u{03C9}") { return ThreeOmegaTabKey.rahe3omegaVsT.rawValue }
        if filename.hasPrefix("Hc_")             { return ThreeOmegaTabKey.hcVsT.rawValue }
        if filename.hasPrefix("Rxx_vs_T_") || filename.hasPrefix("RT_") { return ThreeOmegaTabKey.rtCurve.rawValue }
        if filename.hasPrefix("Scaling_Law_")    { return ThreeOmegaTabKey.scaling.rawValue }
        return nil
    }
}

extension WorkbenchResultReference {
    private static let tabKeyRank = Dictionary(
        uniqueKeysWithValues: ThreeOmegaTabKey.allCases.enumerated().map { ($1.rawValue, $0) }
    )

    /// Canonical sort: tab rank (1ω → 3ω → RAHE → Hc → RT → Scaling), then generatedAt ascending.
    /// Shared by Library detail and Workbench related-charts popover.
    static func sortedByTabRank(_ refs: [WorkbenchResultReference]) -> [WorkbenchResultReference] {
        let rankMap = tabKeyRank
        let fallbackRank = rankMap.count
        return refs.enumerated()
            .sorted { a, b in
                let rankA = a.element.resolvedTabKey.flatMap { rankMap[$0] } ?? fallbackRank
                let rankB = b.element.resolvedTabKey.flatMap { rankMap[$0] } ?? fallbackRank
                if rankA != rankB { return rankA < rankB }
                if a.element.generatedAt != b.element.generatedAt {
                    return a.element.generatedAt < b.element.generatedAt
                }
                return a.offset < b.offset
            }
            .map(\.element)
    }

    /// Returns true if `self` refers to the same chart target as `target` for deletion/filtering.
    /// Uses `chartIdentityKey` when non-empty; falls back to `chartImagePath` when `chartIdentityKey` is empty.
    func matchesDeletionTarget(_ target: WorkbenchResultReference) -> Bool {
        if !target.chartIdentityKey.isEmpty {
            return chartIdentityKey == target.chartIdentityKey
        }
        return chartIdentityKey.isEmpty && chartImagePath == target.chartImagePath
    }
}

struct WorkbenchResultsIndex: Codable, Hashable, Sendable {
    var schemaVersion: Int = 1
    var sampleKey: String
    var updatedAt: Date
    var references: [WorkbenchResultReference]
}

struct WorkbenchLatestMetricPointer: Codable, Hashable, Sendable {
    var recordID: String
    var value: Double
    var canonicalUnit: String
    var generatedAt: Date
}

// MARK: - MeasurementPlotIndex (v4.1.2.17)

/// Reverse index from source measurement filename to chart identity keys.
/// Stored at `samples/{sampleKey}/_spinlab/measurement_plot_index.json`.
/// Images are NOT duplicated — this struct holds only `chartIdentityKey` references
/// that point into `WorkbenchResultsIndex.references`.
struct MeasurementPlotIndex: Codable, Hashable, Sendable {
    var schemaVersion: Int
    var sampleKey: String
    var updatedAt: Date
    /// Key: `URL(fileURLWithPath: sourceRef).lastPathComponent` (matches `AppliedMeasurement.sourceFileName`)
    /// Value: ordered list of `chartIdentityKey` strings
    var entries: [String: [String]]

    init(
        schemaVersion: Int = 1,
        sampleKey: String,
        updatedAt: Date,
        entries: [String: [String]] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.sampleKey = sampleKey
        self.updatedAt = updatedAt
        self.entries = entries
    }

    /// Adds `chartIdentityKey` under the normalized filename key for `sourceFile`.
    /// Idempotent: duplicate keys are not inserted.
    mutating func upsert(chartIdentityKey: String, sourceFile: String) {
        let key = URL(fileURLWithPath: sourceFile).lastPathComponent
        var ids = entries[key] ?? []
        if !ids.contains(chartIdentityKey) {
            ids.append(chartIdentityKey)
        }
        entries[key] = ids
    }
}

struct WorkbenchMeasurementDataStore: Codable, Hashable, Sendable {
    var schemaVersion: Int = 1
    var records: [WorkbenchMetricRecord] = []
    var latestIndex: [String: WorkbenchLatestMetricPointer] = [:]
}
