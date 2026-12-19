import Foundation

/// Page-independent comparison of fitted 3ω quantities across the devices (crystal directions) and
/// temperatures of one Sample (#508). Input: fitted sweeps; output: comparable groups, repeats with
/// their spread, and what could not be compared and why. Nothing is scored, ranked, averaged or dropped.
///
/// Reached through `ThreeOmegaPlotComputation`; the Workbench and a later headless caller get the same groups.
enum ThreeOmegaSampleComparison {

    /// Which fitted number is compared.
    enum Quantity: Sendable, Hashable {
        case rahe1omega
        case rahe3omega
        /// Coercive field (#513): the 1ω loop's, or the analysed harmonic n's. It has no HFE/WA choice, and a sweep
        /// with no unambiguous crossing simply has no point.
        ///
        /// `ThreeOmegaFieldSweepResult.hc3omega` is the stored slot of the analysed harmonic n, not of 3ω alone: the fit
        /// fills it from the loop of the harmonic the sweep was read at (a 2ω sweep carries Hc(2ω) there), like `r3omega`.
        /// `hcNomega` reads that slot, so Hc(T) of harmonic n takes the sweeps read at n.
        case hc1omega
        case hcNomega

        /// The storage slot read: 1 is the 1ω control, 3 the analysed harmonic.
        var harmonic: Int { self == .rahe1omega || self == .hc1omega ? 1 : 3 }
        var isCoerciveField: Bool { self == .hc1omega || self == .hcNomega }
    }

    /// How the comparison is laid out.
    enum View: String, Sendable, Hashable, CaseIterable {
        /// x = device angle, one series per temperature (and excitation current).
        case byTemperature
        /// x = temperature, one series per device (and excitation current).
        case byDevice

        var title: String { self == .byTemperature ? "By temperature (x = angle)" : "By device (x = T)" }
    }

    /// The visible tolerances. Points closer than these are one condition; points further apart never merge.
    struct Settings: Sendable, Hashable {
        /// Two sweeps at temperatures within this many kelvin (from the first of the group) are the same temperature.
        var temperatureToleranceK: Double = 0.5
        /// Two sweeps with excitation currents within this fraction (of the first of the group) are the same current.
        var currentRelativeTolerance: Double = 0.02
        /// Two sweeps with excitation frequencies within this fraction (of the first of the group) are the same frequency.
        var frequencyRelativeTolerance: Double = 0.02
    }

    struct Point: Sendable, Hashable {
        var device: String
        var angle: Double?
        var temperatureK: Double
        /// Excitation current (A rms) of the sweep.
        var currentA: Double
        /// Excitation frequency (Hz) when recorded by the source.
        var frequencyHz: Double? = nil
        var value: Double
        var sourceRef: String
        /// Actual extraction method that produced `value` (nil only for legacy synthetic callers).
        var actualMethod: ThreeOmegaV3Method? = nil
        /// True only when a fallback method substituted for the requested method.
        var isFallback: Bool = false
    }

    /// Key used by the single canonical anchor-based condition clustering shared with `ThreeOmegaBatchOverview`.
    struct ConditionKeyInput: Sendable {
        var temperatureK: Double
        var currentA: Double
        var frequencyHz: Double?
        /// Deterministic tie-breaker so identical (T, I, f) values never depend on input array order.
        var tieBreaker: String
    }

    /// A sweep whose requested extraction method failed (e.g. HFE fit unavailable while WA succeeded) and was
    /// excluded instead of silently falling back to another method.
    struct MissingFitItem: Sendable, Hashable {
        var device: String
        var angle: Double?
        var temperatureK: Double
        var currentA: Double
        var frequencyHz: Double?
        var sourceRef: String
        var requestedMethod: ThreeOmegaV3Method
        var reason: String
    }

    /// Several points of one device under one condition. All stay in the plot; this reports how far apart they are.
    struct Repeat: Sendable, Hashable {
        var device: String
        var count: Int
        var absoluteSpread: Double
        /// Spread over the mean magnitude; nil when the mean is zero.
        var relativeSpread: Double?
    }

    /// All points of one temperature, one excitation current, and one excitation frequency.
    struct Group: Sendable, Hashable {
        var temperatureK: Double
        var currentA: Double
        var frequencyHz: Double? = nil
        var points: [Point]

        /// Lowest and highest actual sweep temperature in the group.
        var temperatureRangeK: ClosedRange<Double> {
            let values = points.map(\.temperatureK)
            return (values.min() ?? temperatureK)...(values.max() ?? temperatureK)
        }

        /// Devices with a readable angle, in ascending angle.
        var devicesWithAngle: [String] {
            var seen = Set<String>()
            return points.filter { $0.angle != nil }
                .sorted { ($0.angle ?? 0, $0.device) < ($1.angle ?? 0, $1.device) }
                .compactMap { seen.insert($0.device).inserted ? $0.device : nil }
        }

        /// Distinct crystal angles (rounded to 0.1°) represented in this group. Two different devices at the
        /// same angle still give only one distinct angle and do not form a cross-direction comparison.
        var distinctAngles: [Double] {
            var seen = Set<Int>()
            var result: [Double] = []
            for angle in points.compactMap(\.angle).sorted() {
                let bucket = Int((angle * 10).rounded())
                if seen.insert(bucket).inserted {
                    result.append(Double(bucket) / 10.0)
                }
            }
            return result
        }
    }

    /// One device's points under one excitation current and frequency, ascending in temperature.
    struct DeviceSeries: Sendable, Hashable {
        var device: String
        var currentA: Double
        var frequencyHz: Double? = nil
        var points: [Point]
    }

    struct ExcludedDevice: Sendable, Hashable {
        var device: String
        var reason: String
    }

    struct Result: Sendable, Hashable {
        /// Physical order of the selected signal, independent of the legacy storage key.
        var signalHarmonic: Int? = 3
        var settings: Settings
        /// Groups where at least two devices with an angle took part: the by-temperature comparisons.
        var comparableGroups: [Group]
        /// Groups where fewer than two devices with an angle took part.
        var notComparableGroups: [Group]
        var deviceSeries: [DeviceSeries]
        /// Devices left out of the by-temperature view, with the reason.
        var excludedFromAngleView: [ExcludedDevice]
        var repeatsByGroup: [Group: [Repeat]]
        var repeatsBySeries: [DeviceSeries: [Repeat]]
        /// More than one excitation current is present, so labels must say which.
        var hasMultipleCurrents: Bool
        /// More than one excitation frequency (or mixed known/unknown frequency) is present, so labels must say which.
        var hasMultipleFrequencies: Bool = false
        /// Sweeps excluded because the requested method's fit was unavailable (never silently substituted).
        var missingFitItems: [MissingFitItem] = []

        /// Source references of exactly the sweeps the chosen view draws (the plot and its manifest share this).
        func plottedSourceRefs(view: View) -> Set<String> {
            switch view {
            case .byTemperature:
                return Set(comparableGroups.flatMap(\.points).filter { $0.angle != nil }.map(\.sourceRef))
            case .byDevice:
                return Set(deviceSeries.flatMap(\.points).map(\.sourceRef))
            }
        }
    }

    // MARK: - Computation

    static func compute(
        sweeps: [ThreeOmegaFieldSweepResult],
        quantity: Quantity,
        method: ThreeOmegaV3Method,
        settings: Settings = Settings(),
        allowMethodFallback: Bool = false
    ) -> Result {
        var points: [Point] = []
        var missingFitItems: [MissingFitItem] = []
        for sweep in sweeps {
            if quantity.isCoerciveField {
                let hc = quantity.harmonic == 1 ? sweep.hc1omega : sweep.hc3omega
                if let hc, hc.isFinite {
                    points.append(Point(
                        device: sweep.device,
                        angle: ThreeOmegaDeviceAngleParser.parseDegrees(sweep.device),
                        temperatureK: sweep.temperatureK,
                        currentA: abs(sweep.iRms),
                        frequencyHz: sweep.frequencyHz,
                        value: hc,
                        sourceRef: sweep.stableSourceRef
                    ))
                }
                continue
            }
            if let extracted = sweep.raheExtraction(harmonic: quantity.harmonic, method: method, allowFallback: allowMethodFallback),
               extracted.value.isFinite {
                points.append(Point(
                    device: sweep.device,
                    angle: ThreeOmegaDeviceAngleParser.parseDegrees(sweep.device),
                    temperatureK: sweep.temperatureK,
                    currentA: abs(sweep.iRms),
                    frequencyHz: sweep.frequencyHz,
                    value: extracted.value,
                    sourceRef: sweep.stableSourceRef,
                    actualMethod: extracted.actualMethod,
                    isFallback: extracted.isFallback
                ))
            } else if !allowMethodFallback,
                      method == .highField,
                      sweep.raheExtraction(harmonic: quantity.harmonic, method: .window, allowFallback: false) != nil {
                missingFitItems.append(MissingFitItem(
                    device: sweep.device,
                    angle: ThreeOmegaDeviceAngleParser.parseDegrees(sweep.device),
                    temperatureK: sweep.temperatureK,
                    currentA: abs(sweep.iRms),
                    frequencyHz: sweep.frequencyHz,
                    sourceRef: sweep.stableSourceRef,
                    requestedMethod: method,
                    reason: "HFE fit unavailable; excluded rather than falling back to WA"
                ))
            }
        }

        let groups: [Group] = clusterByCondition(points, settings: settings) {
            ConditionKeyInput(temperatureK: $0.temperatureK, currentA: $0.currentA, frequencyHz: $0.frequencyHz, tieBreaker: $0.sourceRef)
        }.map { freqCluster in
            let freqs = freqCluster.compactMap(\.frequencyHz)
            return Group(
                temperatureK: mean(freqCluster.map(\.temperatureK)),
                currentA: mean(freqCluster.map(\.currentA)),
                frequencyHz: freqs.isEmpty ? nil : mean(freqs),
                points: freqCluster
            )
        }.sorted { ($0.temperatureK, $0.currentA, $0.frequencyHz ?? -1) < ($1.temperatureK, $1.currentA, $1.frequencyHz ?? -1) }

        var deviceSeries: [DeviceSeries] = []
        let devices = Dictionary(grouping: points, by: \.device)
        for device in devices.keys.sorted() {
            let devicePoints = devices[device] ?? []
            for currentCluster in cluster(
                devicePoints,
                key: \.currentA,
                tieBreaker: \.sourceRef,
                tolerance: { settings.currentRelativeTolerance * abs($0) }
            ) {
                for freqCluster in clusterByFrequency(currentCluster, relativeTolerance: settings.frequencyRelativeTolerance, frequency: \.frequencyHz, tieBreaker: \.sourceRef) {
                    let freqs = freqCluster.compactMap(\.frequencyHz)
                    deviceSeries.append(DeviceSeries(
                        device: device,
                        currentA: mean(freqCluster.map(\.currentA)),
                        frequencyHz: freqs.isEmpty ? nil : mean(freqs),
                        points: freqCluster.sorted { ($0.temperatureK, $0.sourceRef) < ($1.temperatureK, $1.sourceRef) }
                    ))
                }
            }
        }
        deviceSeries.sort { ($0.currentA, $0.frequencyHz ?? -1, $0.device) < ($1.currentA, $1.frequencyHz ?? -1, $1.device) }

        var excluded: [ExcludedDevice] = []
        for device in devices.keys.sorted() where (devices[device] ?? []).allSatisfy({ $0.angle == nil }) {
            excluded.append(ExcludedDevice(device: device, reason: "no angle readable from the device name"))
        }

        var repeatsByGroup: [Group: [Repeat]] = [:]
        for group in groups {
            let found = repeats(in: group.points)
            if !found.isEmpty { repeatsByGroup[group] = found }
        }
        var repeatsBySeries: [DeviceSeries: [Repeat]] = [:]
        for series in deviceSeries {
            // Repeats of a device at one temperature inside this series.
            var found: [Repeat] = []
            for temperatureCluster in cluster(
                series.points,
                key: \.temperatureK,
                tieBreaker: \.sourceRef,
                tolerance: { _ in settings.temperatureToleranceK }
            ) {
                found += repeats(in: temperatureCluster)
            }
            if !found.isEmpty { repeatsBySeries[series] = found }
        }

        let comparable = groups.filter { $0.distinctAngles.count >= 2 }
        let multiplicity = conditionMultiplicity(points, settings: settings) {
            ConditionKeyInput(temperatureK: $0.temperatureK, currentA: $0.currentA, frequencyHz: $0.frequencyHz, tieBreaker: $0.sourceRef)
        }
        return Result(
            signalHarmonic: quantity.harmonic == 1 ? 1 : ThreeOmegaFieldSweepResult.signalHarmonic(sweeps),
            settings: settings,
            comparableGroups: comparable,
            notComparableGroups: groups.filter { $0.distinctAngles.count < 2 },
            deviceSeries: deviceSeries,
            excludedFromAngleView: excluded,
            repeatsByGroup: repeatsByGroup,
            repeatsBySeries: repeatsBySeries,
            hasMultipleCurrents: multiplicity.hasMultipleCurrents,
            hasMultipleFrequencies: multiplicity.hasMultipleFrequencies,
            missingFitItems: missingFitItems.sorted { ($0.temperatureK, $0.device, $0.sourceRef) < ($1.temperatureK, $1.device, $1.sourceRef) }
        )
    }

    /// Canonical anchor-based condition clustering (T -> I -> f), deterministic regardless of input array order.
    /// Reused directly by `ThreeOmegaBatchOverview` so no second grouping or mean-based re-matching exists.
    static func clusterByCondition<T>(
        _ items: [T],
        settings: Settings,
        key: (T) -> ConditionKeyInput
    ) -> [[T]] {
        var result: [[T]] = []
        for temperatureCluster in cluster(items, key: { key($0).temperatureK }, tieBreaker: { key($0).tieBreaker }, tolerance: { _ in settings.temperatureToleranceK }) {
            for currentCluster in cluster(temperatureCluster, key: { key($0).currentA }, tieBreaker: { key($0).tieBreaker }, tolerance: { settings.currentRelativeTolerance * abs($0) }) {
                for freqCluster in clusterByFrequency(currentCluster, relativeTolerance: settings.frequencyRelativeTolerance, frequency: { key($0).frequencyHz }, tieBreaker: { key($0).tieBreaker }) {
                    result.append(freqCluster)
                }
            }
        }
        return result
    }

    /// Returns whether a collection of items spans more than one excitation current or frequency cluster
    /// (including mixed known/unknown frequency). Used across all harmonics/methods so distinct single-value
    /// groups never lose their distinguishing labels.
    static func conditionMultiplicity<T>(
        _ items: [T],
        settings: Settings,
        key: (T) -> ConditionKeyInput
    ) -> (hasMultipleCurrents: Bool, hasMultipleFrequencies: Bool) {
        let currents = cluster(items, key: { key($0).currentA }, tieBreaker: { key($0).tieBreaker }, tolerance: { settings.currentRelativeTolerance * abs($0) })
        let frequencies = clusterByFrequency(items, relativeTolerance: settings.frequencyRelativeTolerance, frequency: { key($0).frequencyHz }, tieBreaker: { key($0).tieBreaker })
        return (currents.count > 1, frequencies.count > 1)
    }

    // MARK: - Notes shown with the plot

    /// Plain-language notes: who took part, repeats and their spread, what is not comparable, and the tolerances.
    static func notes(_ result: Result, view: View) -> [String] {
        var lines: [String] = []
        switch view {
        case .byTemperature:
            if result.comparableGroups.isEmpty {
                lines.append("No temperature was measured on two or more devices with a readable angle; use the by-device view.")
            }
            for group in result.comparableGroups {
                lines.append("\(conditionText(group, result)): devices \(angleList(group))")
                for rep in result.repeatsByGroup[group] ?? [] { lines.append(repeatText(rep, at: conditionText(group, result))) }
            }
            for group in result.notComparableGroups {
                let names = Set(group.points.map(\.device)).sorted().joined(separator: ", ")
                if group.devicesWithAngle.count >= 2, let onlyAngle = group.distinctAngles.first {
                    let angleStr = String(format: "%g°", onlyAngle)
                    lines.append("\(conditionText(group, result)): measured at one crystal angle only (\(angleStr): \(names)); not comparable across crystal directions")
                } else {
                    lines.append("\(conditionText(group, result)): measured on one device only (\(names)); not comparable here")
                }
            }
            for item in result.excludedFromAngleView {
                lines.append("Device \(item.device): \(item.reason); left out of this view")
            }
        case .byDevice:
            for series in result.deviceSeries {
                lines.append("\(seriesText(series, result)): \(series.points.count) points")
                for rep in result.repeatsBySeries[series] ?? [] { lines.append(repeatText(rep, at: seriesText(series, result))) }
            }
        }
        let plottedPoints: [Point] = {
            switch view {
            case .byTemperature:
                return result.comparableGroups.flatMap(\.points).filter { $0.angle != nil }
            case .byDevice:
                return result.deviceSeries.flatMap(\.points)
            }
        }()
        for p in plottedPoints where p.isFallback {
            var parts = [String(format: "%g K", (p.temperatureK * 10).rounded() / 10), "device \(p.device)"]
            if result.hasMultipleCurrents { parts.append(currentText(p.currentA)) }
            if result.hasMultipleFrequencies { parts.append(frequencyText(p.frequencyHz)) }
            let methodName = p.actualMethod?.rawValue ?? "fallback"
            lines.append("\(parts.joined(separator: ", ")): used \(methodName) fallback")
        }
        for item in result.missingFitItems {
            var parts = [String(format: "%g K", (item.temperatureK * 10).rounded() / 10), "device \(item.device)"]
            if let angle = item.angle { parts.append(String(format: "%g°", angle)) }
            if result.hasMultipleCurrents { parts.append(currentText(item.currentA)) }
            if result.hasMultipleFrequencies { parts.append(frequencyText(item.frequencyHz)) }
            lines.append("\(parts.joined(separator: ", ")): \(item.requestedMethod.rawValue) — \(item.reason)")
        }
        lines.append(String(
            format: "Same temperature: within %g K; same excitation current: within %g%%; same frequency: within %g%%",
            result.settings.temperatureToleranceK,
            result.settings.currentRelativeTolerance * 100,
            result.settings.frequencyRelativeTolerance * 100
        ))
        return lines
    }

    // MARK: - Labels

    /// The group's mean temperature; when its sweeps differ by more than 0.05 K the actual range is shown too.
    static func conditionText(_ group: Group, _ result: Result) -> String {
        var t = String(format: "%g K", (group.temperatureK * 10).rounded() / 10)
        let range = group.temperatureRangeK
        if range.upperBound - range.lowerBound > 0.05 {
            t += String(format: " (%g–%g K)", (range.lowerBound * 100).rounded() / 100, (range.upperBound * 100).rounded() / 100)
        }
        var parts = [t]
        if result.hasMultipleCurrents { parts.append(currentText(group.currentA)) }
        if result.hasMultipleFrequencies { parts.append(frequencyText(group.frequencyHz)) }
        return parts.joined(separator: ", ")
    }

    static func seriesText(_ series: DeviceSeries, _ result: Result) -> String {
        var parts = [series.device]
        if result.hasMultipleCurrents { parts.append(currentText(series.currentA)) }
        if result.hasMultipleFrequencies { parts.append(frequencyText(series.frequencyHz)) }
        return parts.joined(separator: ", ")
    }

    static func currentText(_ currentA: Double) -> String {
        String(format: "%.3g μA", currentA * 1e6)
    }

    static func frequencyText(_ frequencyHz: Double?) -> String {
        guard let frequencyHz else { return "freq unknown" }
        return String(format: "%.4g Hz", frequencyHz)
    }

    static func angleList(_ group: Group) -> String {
        var seen = Set<String>()
        return group.points.filter { $0.angle != nil }
            .sorted { ($0.angle ?? 0, $0.device) < ($1.angle ?? 0, $1.device) }
            .compactMap { p -> String? in
                let n = group.points.filter { $0.device == p.device }.count
                guard seen.insert(p.device).inserted else { return nil }
                let a = String(format: "%g°", p.angle ?? 0)
                return n > 1 ? "\(a) ×\(n)" : a
            }
            .joined(separator: ", ")
    }

    private static func repeatText(_ rep: Repeat, at condition: String) -> String {
        let relative = rep.relativeSpread.map { String(format: " (%.1f%%)", $0 * 100) } ?? ""
        return String(format: "%@, device %@: %d repeats kept, spread %.3g%@", condition, rep.device, rep.count, rep.absoluteSpread, relative)
    }

    // MARK: - Helpers

    private static func repeats(in points: [Point]) -> [Repeat] {
        Dictionary(grouping: points, by: \.device).keys.sorted().compactMap { device in
            let values = points.filter { $0.device == device }.map(\.value)
            guard values.count >= 2, let lo = values.min(), let hi = values.max() else { return nil }
            let m = mean(values.map(abs))
            return Repeat(device: device, count: values.count, absoluteSpread: hi - lo, relativeSpread: m > 0 ? (hi - lo) / m : nil)
        }
    }

    /// Sorted single pass: an item joins the open cluster while it is within tolerance of the cluster's first item.
    private static func cluster<T>(
        _ items: [T],
        key: (T) -> Double,
        tieBreaker: (T) -> String,
        tolerance: (Double) -> Double
    ) -> [[T]] {
        var result: [[T]] = []
        var anchor = 0.0
        for item in items.sorted(by: { (key($0), tieBreaker($0)) < (key($1), tieBreaker($1)) }) {
            if let last = result.last, abs(key(item) - anchor) <= tolerance(anchor) {
                result[result.count - 1] = last + [item]
            } else {
                result.append([item])
                anchor = key(item)
            }
        }
        return result
    }

    /// Known frequencies cluster within relativeTolerance; sweeps with unknown frequency stay separate
    /// so an unrecorded frequency is never silently merged with a known one.
    private static func clusterByFrequency<T>(
        _ items: [T],
        relativeTolerance: Double,
        frequency: (T) -> Double?,
        tieBreaker: (T) -> String
    ) -> [[T]] {
        let known = items.filter { frequency($0) != nil }
        let unknown = items.filter { frequency($0) == nil }
            .sorted { tieBreaker($0) < tieBreaker($1) }
        var clusters = cluster(known, key: { frequency($0) ?? 0 }, tieBreaker: tieBreaker, tolerance: { relativeTolerance * abs($0) })
        if !unknown.isEmpty { clusters.append(unknown) }
        return clusters
    }

    private static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }
}
