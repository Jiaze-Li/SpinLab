import Foundation

enum SeriesStackingPolicy: Hashable, Sendable {
    case none
    /// Single Gap input: uniform net gap = max peak-to-peak × `gapFraction`; 0 = no stacking.
    case uniformGapVertical(gapFraction: Double)
}

struct SeriesVisualPlanningInput: Hashable, Sendable {
    var series: [WorkbenchPlotSeries]
    var visualSeriesOrder: [String]?
    var hiddenSeriesKeys: [String]
    var stackingPolicy: SeriesStackingPolicy
}

struct SeriesVisualPlan: Hashable, Sendable {
    var visualSeries: [WorkbenchPlotSeries]
    var displaySeries: [WorkbenchPlotSeries]
    var displayOffsetsByIdentityKey: [String: Double]
    var warnings: [String]
}

/// Thread-safe last-input/plan cache — `plan(_:)` is called from both the
/// main actor (live workspace stores) and nonisolated contexts (manifest cache helpers).
private final class SeriesVisualPlanCache: @unchecked Sendable {
    private let lock = NSLock()
    private var lastInput: SeriesVisualPlanningInput?
    private var lastPlan: SeriesVisualPlan?

    func plan(for input: SeriesVisualPlanningInput, compute: () -> SeriesVisualPlan) -> SeriesVisualPlan {
        lock.lock()
        defer { lock.unlock() }
        if let lastInput, lastInput == input, let lastPlan {
            FileHandle.standardError.write(Data("[PERF][planner] cache hit\n".utf8))
            return lastPlan
        }
        FileHandle.standardError.write(Data("[PERF][planner] cache miss\n".utf8))
        let plan = compute()
        lastInput = input
        lastPlan = plan
        return plan
    }
}

enum SeriesVisualPlanner {
    private static let cache = SeriesVisualPlanCache()

    static func plan(_ input: SeriesVisualPlanningInput) -> SeriesVisualPlan {
        cache.plan(for: input) { _plan(input) }
    }

    private static func _plan(_ input: SeriesVisualPlanningInput) -> SeriesVisualPlan {
        let orderedVisualSeries = orderedSeries(
            input.series,
            visualSeriesOrder: input.visualSeriesOrder
        )
        let hiddenVisibility = filterHiddenStackSeries(
            orderedVisualSeries,
            hiddenSeriesKeys: input.hiddenSeriesKeys
        )

        switch input.stackingPolicy {
        case .none:
            return SeriesVisualPlan(
                visualSeries: orderedVisualSeries,
                displaySeries: hiddenVisibility.ignoredAllHidden ? orderedVisualSeries : hiddenVisibility.series,
                displayOffsetsByIdentityKey: Dictionary(uniqueKeysWithValues: WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: hiddenVisibility.ignoredAllHidden ? orderedVisualSeries : hiddenVisibility.series).map { ($0.identityKey, 0.0) }),
                warnings: hiddenVisibility.ignoredAllHidden ? [allHiddenSeriesWarning] : []
            )

        case let .uniformGapVertical(gapFraction):
            let visibleTopToBottom = hiddenVisibility.ignoredAllHidden ? orderedVisualSeries : hiddenVisibility.series
            let placementBottomToTop = Array(visibleTopToBottom.reversed())
            let offsets = uniformGapOffsets(
                yValues: placementBottomToTop.map(\.y),
                gapFraction: gapFraction
            )
            let stackedBottomToTop = zip(placementBottomToTop, offsets).map { series, offset in
                guard offset != 0 else { return series }
                var shifted = series
                shifted.y = series.y.map { $0 + offset }
                return shifted
            }

            let visibleIdentityKeys = WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: visibleTopToBottom).map(\.identityKey)
            let displayOffsets = Dictionary(uniqueKeysWithValues: zip(visibleIdentityKeys, offsets.reversed()).map { ($0, $1) })

            return SeriesVisualPlan(
                visualSeries: orderedVisualSeries,
                displaySeries: Array(stackedBottomToTop.reversed()),
                displayOffsetsByIdentityKey: displayOffsets,
                warnings: hiddenVisibility.ignoredAllHidden ? [allHiddenSeriesWarning] : []
            )
        }
    }

    private static let allHiddenSeriesWarning = "series visibility ignored: all series were hidden"

    private static func orderedSeries(
        _ series: [WorkbenchPlotSeries],
        visualSeriesOrder: [String]?
    ) -> [WorkbenchPlotSeries] {
        let identities = WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: series)
        let orderedKeys = WorkbenchSeriesOrderKeyResolver.resolveOrderKeys(visualSeriesOrder, series: series)
        let lookup = Dictionary(uniqueKeysWithValues: zip(identities, series).map { identity, series in
            (identity.identityKey, series)
        })
        return orderedKeys.compactMap { lookup[$0] }
    }

    private static func bounds(_ ys: [Double]) -> (min: Double, max: Double, pp: Double) {
        guard let mn = ys.min(), let mx = ys.max() else { return (0.0, 0.0, 0.0) }
        return (min: mn, max: mx, pp: max(mx - mn, 0.0))
    }

    /// Bottom to top, leave a uniform gap of max peak-to-peak × gapFraction between envelopes.
    /// Offsets can have either sign. Invalid gaps leave every curve in place.
    static func uniformGapOffsets(yValues: [[Double]], gapFraction: Double) -> [Double] {
        let zeros = [Double](repeating: 0.0, count: yValues.count)
        guard yValues.count > 1, gapFraction.isFinite, gapFraction > 0 else { return zeros }
        let bounds = yValues.map(Self.bounds)
        let gap = (bounds.map(\.pp).max() ?? 0.0) * gapFraction
        guard gap > 0, gap.isFinite else { return zeros }

        var offsets = zeros
        for i in 0 ..< bounds.count - 1 {
            offsets[i + 1] = offsets[i] + bounds[i].max - bounds[i + 1].min + gap
        }
        return offsets
    }

    /// Filters hidden series from a stacked render set using stable identity keys.
    ///
    /// The caller is responsible for applying any offsets after filtering. If every
    /// series would be hidden, the original series set is returned and the caller
    /// should surface the standard visibility warning.
    private static func filterHiddenStackSeries(
        _ series: [WorkbenchPlotSeries],
        hiddenSeriesKeys: [String]
    ) -> (series: [WorkbenchPlotSeries], ignoredAllHidden: Bool) {
        guard !hiddenSeriesKeys.isEmpty, !series.isEmpty else {
            return (series, false)
        }

        let identities = WorkbenchSeriesOrderKeyResolver.resolveIdentities(for: series)
        let hidden = Set(hiddenSeriesKeys)
        let visible = zip(identities, series).compactMap { identity, series in
            hidden.contains(identity.identityKey) ? nil : series
        }
        if visible.isEmpty {
            return (series, true)
        }
        return (visible, false)
    }
}
