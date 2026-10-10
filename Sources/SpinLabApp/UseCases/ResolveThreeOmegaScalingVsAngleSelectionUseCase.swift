import Foundation

// MARK: - ResolveThreeOmegaScalingVsAngleSelectionUseCase
//
// Redesigned Scaling vs Angle engine: consumes ONLY the shared
// `ThreeOmegaScalingRunCatalog` (never raw records) plus explicit,
// user-approved per-angle selections. Replaces implicit "auto-pick / average /
// fold" behavior with an explicit selection model:
//
// - At most one plotted point per angle.
// - A persisted per-angle selection (identified by run identity, not just an
//   opaque candidate ID) is honored exactly; if the selected run no longer
//   resolves (e.g. it was deleted), the angle becomes "missing" — it is never
//   silently replaced by another run.
// - When there is no persisted selection, a run is auto-preselected only if
//   exactly one candidate at that angle matches the current global defaults
//   (method + fit range). Any other case requires explicit user choice.
// - Once an angle has been explicitly resolved and its run is later removed,
//   the angle is never auto-repopulated by the default-matching rule again —
//   the caller must pass its key back in `forceExplicitAngleKeys` (persisted
//   by the store) so a stale selection can't silently reappear as "the
//   default choice" once ambiguity/removal already required a human decision.

struct ThreeOmegaScalingAngleSelection: Codable, Hashable, Sendable {
    var runID: String
    var device: String
    var method: String
    var fitRange: String
    var isOverride: Bool
}

struct ThreeOmegaScalingAngleCandidate: Identifiable, Hashable, Sendable {
    var run: ThreeOmegaScalingRun
    var angleDeg: Double
    var matchesDefaults: Bool
    var id: String { run.id }
}

struct ThreeOmegaScalingAnglePlotPoint: Identifiable, Hashable, Sendable {
    var angleDeg: Double
    var run: ThreeOmegaScalingRun
    var isOverride: Bool
    var id: String { run.id }

    func coefficientValue(_ kind: ThreeOmegaScalingCoefficientKind) -> Double {
        kind == .beta ? run.beta : run.alpha
    }
}

struct ThreeOmegaScalingAngleSelectionResult: Sendable {
    var points: [ThreeOmegaScalingAnglePlotPoint] = []
    /// angleKey -> every candidate run available at that angle. Populated for
    /// every angle that needs (or offers) an explicit choice: zero/multiple
    /// default matches, or a persisted selection that no longer resolves.
    var candidatesByAngleKey: [String: [ThreeOmegaScalingAngleCandidate]] = [:]
    /// Every angle's full candidate list, regardless of whether it is already
    /// resolved — lets the UI offer "change selection" even for an angle that
    /// currently has a single, already-applied choice.
    var allCandidatesByAngleKey: [String: [ThreeOmegaScalingAngleCandidate]] = [:]
    /// Angles whose persisted selection referenced a run that could not be
    /// resolved (e.g. deleted) — surfaced as missing, never auto-substituted.
    var missingSelectionAngleKeys: Set<String> = []
    var warnings: [String] = []
}

struct ResolveThreeOmegaScalingVsAngleSelectionUseCase {
    func execute(
        catalog: ThreeOmegaScalingRunCatalog,
        defaultMethod: String,
        defaultFitRange: String?,
        selections: [String: ThreeOmegaScalingAngleSelection],
        forceExplicitAngleKeys: Set<String> = []
    ) -> ThreeOmegaScalingAngleSelectionResult {
        var result = ThreeOmegaScalingAngleSelectionResult()

        struct Item {
            var run: ThreeOmegaScalingRun
            var angle: Double
        }

        var items: [Item] = []
        var unparseableWarned: Set<String> = []
        for run in catalog.runs {
            guard let angle = ThreeOmegaDeviceAngleParser.parseDegrees(run.device) else {
                if !run.device.isEmpty, unparseableWarned.insert(run.device).inserted {
                    result.warnings.append("Device '\(run.device)' angle cannot be parsed — skipped.")
                }
                continue
            }
            items.append(Item(run: run, angle: angle))
        }

        let byAngleKey = Dictionary(grouping: items, by: { ThreeOmegaScalingVsAngleResult.angleKey($0.angle) })

        for (angleKey, angleItems) in byAngleKey.sorted(by: { $0.key < $1.key }) {
            let angle = angleItems[0].angle
            let candidates = angleItems.map { item in
                ThreeOmegaScalingAngleCandidate(
                    run: item.run,
                    angleDeg: angle,
                    matchesDefaults: item.run.method == defaultMethod
                        && (defaultFitRange == nil || item.run.fitRange == defaultFitRange)
                )
            }
            result.allCandidatesByAngleKey[angleKey] = candidates

            if let persisted = selections[angleKey] {
                if let match = angleItems.first(where: {
                    $0.run.runID == persisted.runID
                        && $0.run.device == persisted.device
                        && $0.run.method == persisted.method
                        && $0.run.fitRange == persisted.fitRange
                }) {
                    result.points.append(ThreeOmegaScalingAnglePlotPoint(
                        angleDeg: angle,
                        run: match.run,
                        isOverride: persisted.isOverride
                    ))
                } else {
                    result.missingSelectionAngleKeys.insert(angleKey)
                    result.candidatesByAngleKey[angleKey] = candidates
                }
                continue
            }

            guard !forceExplicitAngleKeys.contains(angleKey) else {
                result.candidatesByAngleKey[angleKey] = candidates
                continue
            }

            let defaultMatches = angleItems.filter {
                $0.run.method == defaultMethod && (defaultFitRange == nil || $0.run.fitRange == defaultFitRange)
            }
            if defaultMatches.count == 1 {
                let only = defaultMatches[0]
                result.points.append(ThreeOmegaScalingAnglePlotPoint(angleDeg: angle, run: only.run, isOverride: false))
            } else {
                result.candidatesByAngleKey[angleKey] = candidates
            }
        }

        // A persisted selection whose angle no longer has ANY candidate (the
        // sole run at that angle was deleted, not merely replaced) never
        // entered the loop above — surface it as missing too, so a deleted
        // selection is always invalidated rather than lingering unresolved.
        for angleKey in selections.keys where byAngleKey[angleKey] == nil {
            result.missingSelectionAngleKeys.insert(angleKey)
        }

        result.points.sort { lhs, rhs in
            if lhs.angleDeg != rhs.angleDeg { return lhs.angleDeg < rhs.angleDeg }
            if lhs.run.sampleKey != rhs.run.sampleKey { return lhs.run.sampleKey < rhs.run.sampleKey }
            if lhs.run.device != rhs.run.device { return lhs.run.device < rhs.run.device }
            return lhs.run.runID < rhs.run.runID
        }

        return result
    }
}
