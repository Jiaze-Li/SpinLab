import AnalysisFramework

/// Pure deterministic calculation behind `compare`: groups by parameter value, computes group summaries, pairwise differences, and trends.
enum CompareCalculation {
    struct Output {
        let score: Double?
        let summary: [String]
    }

    private struct GroupSummary {
        let parameter: Double
        let label: String
        let count: Int
        let sampleCount: Int
        let minValue: Double
        let maxValue: Double
        let mean: Double
        let median: Double
        let spread: Double
    }

    private struct PairDifference {
        let from: GroupSummary
        let to: GroupSummary
        let deltaMean: Double
        let relativeDelta: Double?
        let signChange: Bool
        let rangesOverlap: Bool
    }

    private struct Trend {
        let direction: String
        let spearmanRho: Double?
        let slopePerUnit: Double?
        let rSquared: Double?
        let spanDelta: Double
    }

    static func run(_ rows: AnalysisRows) throws -> Output {
        let parameters = try rows.numbers("parameter")
        let values = try rows.numbers("value")
        let samples = try rows.texts("sample")
        let parameterName = try rows.textCondition("by") ?? "parameter"
        let paramUnit = rows.unit("parameter")
        let valueUnit = rows.unit("value")
        let harmonic = try rows.condition("harmonic")

        // Group rows by rounded parameter value so floating-point formatting noise does not split one group.
        var buckets: [Double: [(value: Double, sample: String)]] = [:]
        for i in rows.indices {
            let key = rounded(parameters[i], 6)
            buckets[key, default: []].append((value: values[i], sample: samples[i] ?? ""))
        }

        let sortedKeys = buckets.keys.sorted()
        guard sortedKeys.count >= 2 else {
            throw AnalysisRefusal("至少需要 2 个不同的参数值才能对比（当前只有 \(sortedKeys.count) 组）")
        }

        let summaries: [GroupSummary] = sortedKeys.map { key in
            let items = buckets[key] ?? []
            let sortedVals = items.map(\.value).sorted()
            let count = sortedVals.count
            let minValue = sortedVals.first ?? 0
            let maxValue = sortedVals.last ?? 0
            let mean = sortedVals.reduce(0, +) / Double(count)
            let median = count % 2 == 1
                ? sortedVals[count / 2]
                : (sortedVals[count / 2 - 1] + sortedVals[count / 2]) / 2.0
            let sampleCount = Set(items.map(\.sample)).count
            let label = paramUnit.isEmpty || paramUnit == "1"
                ? significant(key, 4)
                : "\(significant(key, 4)) \(paramUnit)"
            return GroupSummary(
                parameter: key,
                label: label,
                count: count,
                sampleCount: sampleCount,
                minValue: minValue,
                maxValue: maxValue,
                mean: mean,
                median: median,
                spread: maxValue - minValue
            )
        }

        var pairs: [PairDifference] = []
        for i in 0..<(summaries.count - 1) {
            for j in (i + 1)..<summaries.count {
                let from = summaries[i]
                let to = summaries[j]
                let deltaMean = to.mean - from.mean
                let denom = max(abs(from.mean), abs(to.mean))
                let relativeDelta = denom > 0 ? deltaMean / denom : nil
                let signChange = (from.mean < 0 && to.mean > 0) || (from.mean > 0 && to.mean < 0)
                let rangesOverlap = from.minValue <= to.maxValue && to.minValue <= from.maxValue
                pairs.append(PairDifference(
                    from: from,
                    to: to,
                    deltaMean: deltaMean,
                    relativeDelta: relativeDelta,
                    signChange: signChange,
                    rangesOverlap: rangesOverlap
                ))
            }
        }

        let trend = computeTrend(summaries)
        let warnings = computeWarnings(summaries: summaries, pairs: pairs)
        let lines = buildSummary(
            parameterName: parameterName,
            paramUnit: paramUnit,
            valueUnit: valueUnit,
            harmonic: harmonic,
            summaries: summaries,
            pairs: pairs,
            trend: trend,
            warnings: warnings
        )
        let score = trend.rSquared.map { rounded(min(max($0, 0), 1), 3) }
        return Output(score: score, summary: lines)
    }

    private static func computeTrend(_ summaries: [GroupSummary]) -> Trend {
        let xs = summaries.map(\.parameter)
        let ys = summaries.map(\.mean)
        let yMin = ys.min() ?? 0
        let yMax = ys.max() ?? 0
        let scale = max(abs(yMin), abs(yMax), 1e-12)
        let flatThreshold = 1e-9 * scale

        let spanDelta = (ys.last ?? 0) - (ys.first ?? 0)
        var hasPositiveStep = false
        var hasNegativeStep = false
        for i in 1..<ys.count {
            let dy = ys[i] - ys[i - 1]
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
            direction = "non-monotonic"
        }

        let n = Double(xs.count)
        let meanX = xs.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n
        var sxx = 0.0
        var sxy = 0.0
        var syy = 0.0
        for i in xs.indices {
            let dx = xs[i] - meanX
            let dy = ys[i] - meanY
            sxx += dx * dx
            sxy += dx * dy
            syy += dy * dy
        }
        let slope = sxx > 0 ? sxy / sxx : nil
        // A line goes through any two points, and equal means have nothing for a line to explain: neither says how well it fits.
        let hasFit = xs.count >= 3 && direction != "flat"
        let rSquared = hasFit && sxx > 0 && syy > 0 ? (sxy * sxy) / (sxx * syy) : nil
        let rho = hasFit ? spearman(xs, ys) : nil
        return Trend(direction: direction, spearmanRho: rho, slopePerUnit: slope, rSquared: rSquared, spanDelta: spanDelta)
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
        let meanX = rx.reduce(0, +) / n
        let meanY = ry.reduce(0, +) / n
        var num = 0.0
        var sumX = 0.0
        var sumY = 0.0
        for i in rx.indices {
            let dx = rx[i] - meanX
            let dy = ry[i] - meanY
            num += dx * dy
            sumX += dx * dx
            sumY += dy * dy
        }
        let denom = sumX.squareRoot() * sumY.squareRoot()
        guard denom > 0 else { return nil }
        let raw = max(-1.0, min(1.0, num / denom))
        if abs(raw - 1.0) < 1e-12 { return 1.0 }
        if abs(raw + 1.0) < 1e-12 { return -1.0 }
        return raw
    }

    private static func computeWarnings(summaries: [GroupSummary], pairs: [PairDifference]) -> [String] {
        var warnings: [String] = []
        if summaries.contains(where: { $0.count == 1 }) {
            warnings.append("One or more groups have a single observation; spread cannot be estimated.")
        }
        if summaries.contains(where: { $0.count > $0.sampleCount }) {
            warnings.append("Repeated measurements are kept as separate entries and never silently dropped.")
        }
        if pairs.contains(where: { $0.rangesOverlap }) {
            warnings.append("Group value ranges overlap in at least one pair; mean differences alone may not separate groups.")
        }
        return warnings
    }

    private static func buildSummary(
        parameterName: String,
        paramUnit: String,
        valueUnit: String,
        harmonic: Double?,
        summaries: [GroupSummary],
        pairs: [PairDifference],
        trend: Trend,
        warnings: [String]
    ) -> [String] {
        let harmonicText = harmonic.map { "(\(Int($0))ω)" } ?? ""
        let unitSuffix = valueUnit.isEmpty ? "" : " \(valueUnit)"
        let paramUnitSuffix = paramUnit.isEmpty || paramUnit == "1" ? "" : " (\(paramUnit))"

        var detail = "span Δ = \(significant(trend.spanDelta, 4))\(unitSuffix)"
        if let rho = trend.spearmanRho {
            detail += ", ρ = \(significant(rho, 3))"
        }
        if let slope = trend.slopePerUnit {
            let slopeUnit = paramUnit.isEmpty || paramUnit == "1" ? valueUnit : "\(valueUnit)/\(paramUnit)"
            detail += ", slope = \(significant(slope, 4)) \(slopeUnit)"
        }
        var lines = ["\(harmonicText.isEmpty ? "" : "\(harmonicText) ")vs \(parameterName)\(paramUnitSuffix): \(trend.direction) across \(summaries.count) groups (\(detail))."]

        let groupText = summaries.map { g in
            if g.count > 1 {
                return "\(g.label): \(significant(g.mean, 4))\(unitSuffix) [\(significant(g.minValue, 4))…\(significant(g.maxValue, 4)), n=\(g.count)]"
            }
            return "\(g.label): \(significant(g.mean, 4))\(unitSuffix) (n=1)"
        }.joined(separator: "; ")
        lines.append("Groups: \(groupText).")

        if let largest = pairs.max(by: { abs($0.deltaMean) < abs($1.deltaMean) }) {
            var line = "Largest difference: \(largest.to.label) − \(largest.from.label) = \(significant(largest.deltaMean, 4))\(unitSuffix)"
            if let rel = largest.relativeDelta {
                let pct = significant(rel * 100, 3)
                line += " (\(rel >= 0 ? "+" : "")\(pct)%)"
            }
            if largest.signChange { line += ", sign changes" }
            if largest.rangesOverlap { line += ", ranges overlap" }
            lines.append(line + ".")
        }

        for warning in warnings {
            lines.append("Note: \(warning)")
        }
        return lines
    }
}
