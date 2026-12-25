// Test-only one-call legend resolution. The render pipeline runs the two legend rules as separate
// steps (`resolveDimension` before layout, `applyUserOverrides` after it); the legend tests check
// their combined priority order through this composition of the same rules (unused-code rule 6a:
// code only tests call is not product code).
import Foundation
@testable import SpinLabApp

/// Input contract: everything the Legend module needs to decide final legend text.
struct LegendResolutionInput: Sendable {
    /// Per-series resolver-facing input. Order is index-aligned with the caller's series array.
    struct SeriesEntry: Sendable {
        /// Stable series identity — used only to look up `userOverrides`, never as label content.
        var identityKey: String
        /// Workflow-declared semantic/fallback label (literal text or `math:`-markup expression).
        /// Selected by this module as the final label whenever automatic resolution does not
        /// produce a distinguishing value for this series.
        var semanticLabel: String
        /// Canonical resolver-facing metadata (temperature, field, device, harmonic, substrate,
        /// energy, pressure, growthTemperature, thickness, ...). Workflow-specific identity/
        /// bookkeeping fields (tabKey, seriesRole, stableSemanticID, seriesIdentityKey) must not
        /// be placed here — they must never participate in dimension inference.
        var metadata: [String: String]

        init(identityKey: String, semanticLabel: String, metadata: [String: String] = [:]) {
            self.identityKey = identityKey
            self.semanticLabel = semanticLabel
            self.metadata = metadata
        }
    }

    var series: [SeriesEntry]
    /// User rename overrides, keyed by stable identity key. Highest priority, always wins.
    var userOverrides: [String: String] = [:]
    /// Resolver priority chain. Defaults to the shared chain — do not fork per workflow.
    var chain: [LegendDimensionResolver.DimensionEntry] = LegendDimensionResolver.defaultChain
}

/// Output contract: the only thing layout/rendering are allowed to draw.
struct LegendResolutionOutput: Sendable {
    /// Final display labels, index-aligned with `LegendResolutionInput.series`.
    var labels: [String]
    /// Display name of the resolved/ambiguous/indeterminate legend dimension banner, if any.
    var legendDimensionDisplayName: String?
    var status: LegendResolutionStatus
    var warnings: [String]
}

extension LegendResolver {

    /// Full resolution pass: the canonical entry point implementing the priority order
    /// (user override > automatic tier resolution > shared fallback) in one call.
    static func resolve(_ input: LegendResolutionInput) -> LegendResolutionOutput {
        let series = input.series
        guard !series.isEmpty else {
            return LegendResolutionOutput(labels: [], legendDimensionDisplayName: nil, status: .notApplicable, warnings: [])
        }

        // Priority 3 (shared fallback), computed first as the baseline every other
        // priority layers on top of: the workflow-declared semantic label.
        var labels = series.map(\.semanticLabel)
        var dimensionName: String?
        var status: LegendResolutionStatus = .notApplicable
        var warnings: [String] = []

        // Priority 2: automatic tier-based dimension resolution. Only applicable to
        // multi-series payloads carrying at least some canonical metadata.
        if series.count >= 2 {
            let seriesMeta = series.map(\.metadata)
            if seriesMeta.contains(where: { !$0.isEmpty }) {
                (labels, dimensionName, status, warnings) = Self.resolveDimension(
                    semanticLabels: labels, seriesMetadata: seriesMeta, chain: input.chain
                )
            }
        }

        // Priority 1: user rename overrides, applied last so they always win.
        for i in series.indices {
            if let custom = input.userOverrides[series[i].identityKey] {
                labels[i] = custom
            }
        }

        return LegendResolutionOutput(labels: labels, legendDimensionDisplayName: dimensionName, status: status, warnings: warnings)
    }
}
