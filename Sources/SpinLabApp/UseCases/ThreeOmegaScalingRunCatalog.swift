import Foundation

// MARK: - ThreeOmegaScalingRunCatalog
//
// Canonical projection of every saved 3ω Scaling Law fit "run" reconstructable
// from a sample's persisted `measurement_data.json` metric records. This is the
// SINGLE shared source of truth for what a complete, atomic Scaling Law result
// is — both the Library Measurement Data UI and the Scaling vs Angle workflow
// must consume this catalog rather than re-deriving groups from raw records
// independently, so neither can see (or hide) a run the other doesn't.
//
// Invariants:
// - A run is complete only when alpha, beta, AND r_squared resolve from the
//   SAME group identity (sampleKey + runID + device + method + fitRange).
//   Values are never cross-stitched from different runIDs.
// - Signed alpha/beta values are preserved exactly (no abs()).
// - `latestIndex` is irrelevant here — every run built from `records` history
//   is included, not just the one currently pointed to as "latest".
// - Incomplete/partial groups (missing one or more of alpha/beta/r_squared)
//   are never silently dropped and never guessed into a complete run — they
//   are surfaced separately as legacy/unlinked records.

/// A complete, atomic 3ω Scaling Law fit result.
struct ThreeOmegaScalingRun: Identifiable, Hashable, Sendable {
    var sampleKey: String
    var runID: String
    var device: String
    var method: String
    var fitRange: String
    var alpha: Double
    var beta: Double
    var rSquared: Double
    var generatedAt: Date?
    /// Every backing `WorkbenchMetricRecord.recordID` that makes up this run
    /// (alpha's, beta's, r_squared's) — the exact set an atomic hard delete
    /// must remove. Never a heuristic re-match.
    var recordIDs: Set<String>
    /// Real provenance back to the raw measurement file this run was fit
    /// from (the `sourcemeasurement` condition, when the save path could
    /// determine it unambiguously). `nil` when unknown — such a run is never
    /// heuristically linked to a measurement for cascade-delete purposes.
    var sourceMeasurement: String?

    var id: String { "\(sampleKey)|\(runID)|\(device)|\(method)|\(fitRange)" }

    /// Candidate identity used by Scaling vs Angle to distinguish repeat runs
    /// of the same sample/device/method/range (sampleKey|runID).
    var candidateID: String { sampleKey.isEmpty ? runID : "\(sampleKey)|\(runID)" }
}

/// A group of metric records that could not be safely reconstructed into a
/// complete `ThreeOmegaScalingRun` — missing one or more of alpha/beta/r².
/// Exposed to the user in Library as Legacy / Unlinked / Incomplete data;
/// never guessed into a complete run and never fed to Scaling vs Angle.
struct ThreeOmegaScalingLegacyRecord: Identifiable, Hashable, Sendable {
    var sampleKey: String
    var runID: String
    var device: String
    var method: String
    var fitRange: String
    var alpha: Double?
    var beta: Double?
    var rSquared: Double?
    var generatedAt: Date?
    var recordIDs: Set<String>
    var sourceMeasurement: String?

    var id: String { "\(sampleKey)|\(runID)|\(device)|\(method)|\(fitRange)" }

    var missingMetrics: [String] {
        var m: [String] = []
        if alpha == nil { m.append("α") }
        if beta == nil { m.append("β") }
        if rSquared == nil { m.append("R²") }
        return m
    }
}

struct ThreeOmegaScalingRunCatalog: Sendable {
    var runs: [ThreeOmegaScalingRun] = []
    var legacy: [ThreeOmegaScalingLegacyRecord] = []
}

struct BuildThreeOmegaScalingRunCatalogUseCase {
    func execute(records: [WorkbenchMetricRecord]) -> ThreeOmegaScalingRunCatalog {
        let threeOmegaRecords = records.filter {
            $0.workflowID == WorkflowKey.threeOmega.rawValue || $0.workflowID == "3w"
        }
        guard !threeOmegaRecords.isEmpty else { return ThreeOmegaScalingRunCatalog() }

        struct MutableGroup {
            var sampleKey: String
            var runID: String
            var device: String
            var method: String
            var fitRange: String
            var alpha: Double?
            var beta: Double?
            var rSquared: Double?
            var generatedAt: Date?
            var recordIDs: Set<String> = []
            var sourceMeasurement: String?
        }

        var groups: [String: MutableGroup] = [:]
        var order: [String] = []

        for record in threeOmegaRecords {
            let metric = record.metric.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard metric == "alpha" || metric == "beta" || metric == "r_squared" || metric == "r2" else {
                continue
            }

            let device = record.conditions["device"] ?? record.conditions["dev"] ?? ""
            let method = record.conditions["v3method"] ?? record.conditions["method"] ?? ""
            let fitRange = record.conditions["range"] ?? record.conditions["fitranges"] ?? "default"
            let runID = record.runID.isEmpty ? record.recordID : record.runID
            let groupKey = "\(record.sampleKey)|\(runID)|\(device)|\(method)|\(fitRange)"

            var group = groups[groupKey] ?? {
                order.append(groupKey)
                return MutableGroup(
                    sampleKey: record.sampleKey,
                    runID: runID,
                    device: device,
                    method: method,
                    fitRange: fitRange
                )
            }()

            switch metric {
            case "alpha": group.alpha = record.value
            case "beta": group.beta = record.value
            case "r_squared", "r2": group.rSquared = record.value
            default: break
            }
            group.recordIDs.insert(record.recordID)
            if group.generatedAt == nil || record.generatedAt > (group.generatedAt ?? .distantPast) {
                group.generatedAt = record.generatedAt
            }
            if let source = record.conditions["sourcemeasurement"], !source.isEmpty {
                group.sourceMeasurement = source
            }
            groups[groupKey] = group
        }

        var catalog = ThreeOmegaScalingRunCatalog()
        for key in order {
            guard let g = groups[key] else { continue }
            if let alpha = g.alpha, let beta = g.beta, let rSquared = g.rSquared {
                catalog.runs.append(ThreeOmegaScalingRun(
                    sampleKey: g.sampleKey,
                    runID: g.runID,
                    device: g.device,
                    method: g.method,
                    fitRange: g.fitRange,
                    alpha: alpha,
                    beta: beta,
                    rSquared: rSquared,
                    generatedAt: g.generatedAt,
                    recordIDs: g.recordIDs,
                    sourceMeasurement: g.sourceMeasurement
                ))
            } else {
                catalog.legacy.append(ThreeOmegaScalingLegacyRecord(
                    sampleKey: g.sampleKey,
                    runID: g.runID,
                    device: g.device,
                    method: g.method,
                    fitRange: g.fitRange,
                    alpha: g.alpha,
                    beta: g.beta,
                    rSquared: g.rSquared,
                    generatedAt: g.generatedAt,
                    recordIDs: g.recordIDs,
                    sourceMeasurement: g.sourceMeasurement
                ))
            }
        }
        return catalog
    }
}

// MARK: - Numeric angle ordering for Library grouping

enum ThreeOmegaScalingDeviceSortKey {
    /// Sorts device/angle labels numerically when a parseable angle exists
    /// (0°, 30°, 60°, ...), and places non-parseable device names afterward in
    /// deterministic (lexical) order. Reuses `ThreeOmegaDeviceAngleParser` so
    /// Library and Scaling vs Angle share the exact same angle interpretation.
    static func sort(_ devices: [String]) -> [String] {
        devices.sorted { lhs, rhs in
            let lAngle = ThreeOmegaDeviceAngleParser.parseDegrees(lhs)
            let rAngle = ThreeOmegaDeviceAngleParser.parseDegrees(rhs)
            switch (lAngle, rAngle) {
            case let (l?, r?):
                return l == r ? lhs < rhs : l < r
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case (nil, nil):
                return lhs < rhs
            }
        }
    }
}
