import CryptoKit
import Foundation

/// Deterministic report of the standalone compare tool; the same canonical input and version always yield the same ID.
struct CompareReport: Codable, Equatable, Sendable {
    enum State: String, Codable, Equatable, Sendable {
        case compared
        case insufficient
    }

    struct GroupSummary: Codable, Equatable, Sendable {
        var label: String
        var variableValue: Double?
        var count: Int
        var sampleCount: Int
        var min: Double
        var max: Double
        var mean: Double
        var median: Double
        var spread: Double
        var sampleNames: [String]
    }

    struct PairwiseDifference: Codable, Equatable, Sendable {
        var fromLabel: String
        var toLabel: String
        var fromVariableValue: Double?
        var toVariableValue: Double?
        var deltaMean: Double
        var relativeDelta: Double?
        var ratio: Double?
        var signChange: Bool
        var rangesOverlap: Bool
        var allPairsMinDelta: Double
        var allPairsMaxDelta: Double
    }

    struct Trend: Codable, Equatable, Sendable {
        /// `"increasing"`, `"decreasing"`, `"nonMonotonic"`, or `"flat"`.
        var direction: String
        var spearmanRho: Double?
        var slopePerUnit: Double?
        var rSquared: Double?
        var spanDelta: Double
    }

    static let schemaName = "spinlab.compare-tool/v1"
    static let currentVersion = 1

    var schema = CompareReport.schemaName
    var toolVersion = CompareReport.currentVersion
    var id: String
    var input: CompareInput
    var state: State
    var groupSummaries: [GroupSummary]
    var pairwise: [PairwiseDifference]
    var trend: Trend?
    var summary: [String]
    var warnings: [String]

    init(checkedInput: CompareInput, toolVersion: Int = CompareReport.currentVersion) throws {
        self.schema = Self.schemaName
        self.toolVersion = toolVersion
        self.input = checkedInput
        self.id = try Self.makeID(input: checkedInput, toolVersion: toolVersion)

        let summaries = checkedInput.groups.map(Self.summarize)
        self.groupSummaries = summaries
        self.state = summaries.count >= 2 ? .compared : .insufficient

        var pairs: [PairwiseDifference] = []
        if summaries.count >= 2 {
            for i in 0..<(summaries.count - 1) {
                for j in (i + 1)..<summaries.count {
                    pairs.append(Self.compare(
                        from: checkedInput.groups[i], fromSummary: summaries[i],
                        to: checkedInput.groups[j], toSummary: summaries[j]
                    ))
                }
            }
        }
        self.pairwise = pairs
        self.trend = Self.computeTrend(summaries)
        self.warnings = Self.computeWarnings(summaries: summaries, pairwise: pairs, input: checkedInput)
        self.summary = Self.buildSummary(
            input: checkedInput,
            state: self.state,
            summaries: summaries,
            pairwise: pairs,
            trend: self.trend,
            warnings: self.warnings
        )
    }

    private struct IDPayload: Encodable {
        var toolVersion: Int
        var input: CompareInput
    }

    private static func makeID(input: CompareInput, toolVersion: Int) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(IDPayload(toolVersion: toolVersion, input: input))
        let digest = SHA256.hash(data: data)
        let prefix = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return "cmp-\(prefix)"
    }

    private static func summarize(_ group: CompareInput.Group) -> GroupSummary {
        let values = group.entries.map(\.value).sorted()
        let count = values.count
        let minVal = values.first ?? 0
        let maxVal = values.last ?? 0
        let meanVal = values.reduce(0, +) / Double(count)
        let medianVal: Double
        if count % 2 == 1 {
            medianVal = values[count / 2]
        } else {
            medianVal = (values[count / 2 - 1] + values[count / 2]) / 2.0
        }
        let sampleNames = Array(Set(group.entries.map(\.sample))).sorted()
        return GroupSummary(
            label: group.label,
            variableValue: group.variableValue,
            count: count,
            sampleCount: sampleNames.count,
            min: minVal,
            max: maxVal,
            mean: meanVal,
            median: medianVal,
            spread: maxVal - minVal,
            sampleNames: sampleNames
        )
    }

    private static func compare(
        from: CompareInput.Group,
        fromSummary: GroupSummary,
        to: CompareInput.Group,
        toSummary: GroupSummary
    ) -> PairwiseDifference {
        let deltaMean = toSummary.mean - fromSummary.mean
        let denom = max(abs(fromSummary.mean), abs(toSummary.mean))
        let relativeDelta: Double? = denom > 0 ? (deltaMean / denom) : nil
        let ratio: Double? = fromSummary.mean != 0 ? (toSummary.mean / fromSummary.mean) : nil
        let signChange = (fromSummary.mean < 0 && toSummary.mean > 0) || (fromSummary.mean > 0 && toSummary.mean < 0)
        let rangesOverlap = fromSummary.min <= toSummary.max && toSummary.min <= fromSummary.max

        var allDeltas: [Double] = []
        allDeltas.reserveCapacity(from.entries.count * to.entries.count)
        for a in from.entries {
            for b in to.entries {
                allDeltas.append(b.value - a.value)
            }
        }
        return PairwiseDifference(
            fromLabel: fromSummary.label,
            toLabel: toSummary.label,
            fromVariableValue: fromSummary.variableValue,
            toVariableValue: toSummary.variableValue,
            deltaMean: deltaMean,
            relativeDelta: relativeDelta,
            ratio: ratio,
            signChange: signChange,
            rangesOverlap: rangesOverlap,
            allPairsMinDelta: allDeltas.min() ?? deltaMean,
            allPairsMaxDelta: allDeltas.max() ?? deltaMean
        )
    }

    private static func computeTrend(_ summaries: [GroupSummary]) -> Trend? {
        guard summaries.count >= 2, summaries.allSatisfy({ $0.variableValue != nil }) else {
            return nil
        }
        let points = summaries.compactMap { s -> (x: Double, y: Double)? in
            guard let x = s.variableValue else { return nil }
            return (x, s.mean)
        }
        let distinctX = Set(points.map(\.x))
        guard distinctX.count >= 2 else { return nil }

        let yMin = points.map(\.y).min() ?? 0
        let yMax = points.map(\.y).max() ?? 0
        let scale = max(abs(yMin), abs(yMax), 1e-12)
        let flatThreshold = 1e-9 * scale

        let spanDelta = (points.last?.y ?? 0) - (points.first?.y ?? 0)
        var hasPositiveStep = false
        var hasNegativeStep = false
        for i in 1..<points.count {
            let dy = points[i].y - points[i - 1].y
            if dy > flatThreshold { hasPositiveStep = true }
            else if dy < -flatThreshold { hasNegativeStep = true }
        }
        let direction: String
        if !hasPositiveStep && !hasNegativeStep {
            direction = "flat"
        } else if hasPositiveStep && !hasNegativeStep {
            direction = "increasing"
        } else if hasNegativeStep && !hasPositiveStep {
            direction = "decreasing"
        } else {
            direction = "nonMonotonic"
        }

        // Ordinary least squares slope & R^2
        let n = Double(points.count)
        let meanX = points.map(\.x).reduce(0, +) / n
        let meanY = points.map(\.y).reduce(0, +) / n
        let sxx = points.reduce(0.0) { $0 + ($1.x - meanX) * ($1.x - meanX) }
        let sxy = points.reduce(0.0) { $0 + ($1.x - meanX) * ($1.y - meanY) }
        let syy = points.reduce(0.0) { $0 + ($1.y - meanY) * ($1.y - meanY) }
        let slope: Double? = sxx > 0 ? (sxy / sxx) : nil
        let rSquared: Double?
        if sxx > 0 && syy > 0 {
            rSquared = (sxy * sxy) / (sxx * syy)
        } else if sxx > 0 {
            rSquared = 1.0
        } else {
            rSquared = nil
        }

        let spearmanRho: Double? = points.count >= 3 ? spearman(points.map(\.x), points.map(\.y)) : nil
        return Trend(
            direction: direction,
            spearmanRho: spearmanRho,
            slopePerUnit: slope,
            rSquared: rSquared,
            spanDelta: spanDelta
        )
    }

    private static func averageRanks(_ values: [Double]) -> [Double] {
        let indexed = values.enumerated().sorted { $0.element < $1.element }
        var ranks = Array(repeating: 0.0, count: values.count)
        var i = 0
        while i < indexed.count {
            var j = i + 1
            while j < indexed.count && indexed[j].element == indexed[i].element {
                j += 1
            }
            let avgRank = Double(i + 1 + j) / 2.0
            for k in i..<j {
                ranks[indexed[k].offset] = avgRank
            }
            i = j
        }
        return ranks
    }

    private static func spearman(_ xs: [Double], _ ys: [Double]) -> Double? {
        let rx = averageRanks(xs)
        let ry = averageRanks(ys)
        let n = Double(xs.count)
        let mx = rx.reduce(0, +) / n
        let my = ry.reduce(0, +) / n
        let num = zip(rx, ry).reduce(0.0) { $0 + ($1.0 - mx) * ($1.1 - my) }
        let dx = sqrt(rx.reduce(0.0) { $0 + ($1 - mx) * ($1 - mx) })
        let dy = sqrt(ry.reduce(0.0) { $0 + ($1 - my) * ($1 - my) })
        guard dx > 0 && dy > 0 else { return nil }
        let raw = max(-1.0, min(1.0, num / (dx * dy)))
        if abs(raw - 1.0) < 1e-12 { return 1.0 }
        if abs(raw + 1.0) < 1e-12 { return -1.0 }
        return raw
    }

    private static func computeWarnings(
        summaries: [GroupSummary],
        pairwise: [PairwiseDifference],
        input: CompareInput
    ) -> [String] {
        var warnings: [String] = []
        if summaries.count < 2 {
            warnings.append("Only one group provided; at least two groups are required for a comparison.")
        }
        if summaries.contains(where: { $0.sampleCount == 1 && $0.count == 1 }) {
            warnings.append("One or more groups have a single observation; spread cannot be estimated.")
        }
        if summaries.contains(where: { $0.count > $0.sampleCount }) {
            warnings.append("Repeated measurements are kept as separate entries and never silently dropped.")
        }
        if pairwise.contains(where: { $0.rangesOverlap }) {
            warnings.append("Group value ranges overlap in at least one pair; mean differences alone may not separate groups.")
        }
        if !input.groups.allSatisfy({ $0.variableValue != nil }) {
            warnings.append("Not all groups have numeric values for \(input.variable); no numeric trend or slope was fitted.")
        }
        return warnings
    }

    private static func formatNumber(_ value: Double) -> String {
        if value == 0 { return "0" }
        let absVal = abs(value)
        if absVal >= 1e-3 && absVal < 1e4 {
            return String(format: "%.4g", value)
        }
        return String(format: "%.3e", value)
    }

    private static func buildSummary(
        input: CompareInput,
        state: State,
        summaries: [GroupSummary],
        pairwise: [PairwiseDifference],
        trend: Trend?,
        warnings: [String]
    ) -> [String] {
        let harmonicText = input.harmonic.map { "(\($0)ω)" } ?? ""
        let methodText = input.method.map { " \($0)" } ?? ""
        let unitSuffix = input.quantityUnit.isEmpty ? "" : " \(input.quantityUnit)"
        let varUnitSuffix = input.variableUnit.map { " (\($0))" } ?? ""

        if state == .insufficient {
            let only = summaries.first.map { "\($0.label): \(formatNumber($0.mean))\(unitSuffix) (n=\($0.count))" } ?? "none"
            return ["Insufficient groups to compare \(input.quantity)\(harmonicText)\(methodText) by \(input.variable)\(varUnitSuffix). Only \(only)."]
        }

        var lines: [String] = []
        let headline: String
        if let trend {
            let directionWord: String
            switch trend.direction {
            case "increasing": directionWord = "increasing"
            case "decreasing": directionWord = "decreasing"
            case "flat": directionWord = "flat"
            default: directionWord = "non-monotonic"
            }
            var detail = "span Δ = \(formatNumber(trend.spanDelta))\(unitSuffix)"
            if let rho = trend.spearmanRho {
                detail += ", ρ = \(formatNumber(rho))"
            }
            if let slope = trend.slopePerUnit {
                let slopeUnit = input.variableUnit.map { "\(input.quantityUnit)/\($0)" } ?? input.quantityUnit
                detail += ", slope = \(formatNumber(slope)) \(slopeUnit)"
            }
            headline = "\(input.quantity)\(harmonicText)\(methodText) vs \(input.variable)\(varUnitSuffix): \(directionWord) across \(summaries.count) groups (\(detail))."
        } else {
            headline = "\(input.quantity)\(harmonicText)\(methodText) across \(summaries.count) \(input.variable) groups."
        }
        lines.append(headline)

        let groupText = summaries.map { g in
            if g.count > 1 {
                return "\(g.label): \(formatNumber(g.mean))\(unitSuffix) [\(formatNumber(g.min))…\(formatNumber(g.max)), n=\(g.count)]"
            }
            return "\(g.label): \(formatNumber(g.mean))\(unitSuffix) (n=1)"
        }.joined(separator: "; ")
        lines.append("Groups: \(groupText).")

        if let largest = pairwise.max(by: { abs($0.deltaMean) < abs($1.deltaMean) }) {
            var line = "Largest difference: \(largest.toLabel) − \(largest.fromLabel) = \(formatNumber(largest.deltaMean))\(unitSuffix)"
            if let rel = largest.relativeDelta {
                line += String(format: " (%+.1f%%)", rel * 100)
            }
            if largest.signChange {
                line += ", sign changes"
            }
            if largest.rangesOverlap {
                line += ", ranges overlap"
            }
            lines.append(line + ".")
        }

        if let firstWarning = warnings.first {
            lines.append("Note: \(firstWarning)")
        }
        return lines
    }
}
