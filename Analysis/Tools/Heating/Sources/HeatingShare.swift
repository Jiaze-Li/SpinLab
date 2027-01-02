import AnalysisFramework

/// The 3ω the heating gives beside the one that was measured.
struct Heating {
    let steps: [HeatingStep]
    let unpaired: [Double]
    /// Harmonics that were recorded as well and are not used.
    let others: [Double]
    /// ΔT of each step follows from the longitudinal 3ω; otherwise one ΔT is fitted to all.
    let predicted: Bool
    /// The size of the 2ω temperature oscillation: of all steps, or the largest predicted one.
    let oscillation: Double
    /// Its standard error, from how far the steps are from the fit.
    let error: Double?
    /// Why the longitudinal values that are there were not used.
    let unused: String?
    /// For each step: the 3ω from heating.
    let heat: [Double]
    /// The share of the squared 3ω it explains. Below 0 when it makes things worse.
    let share: Double

    init(_ curve: HeatingCurve) throws {
        (steps, unpaired, others) = (curve.steps, curve.unpaired, curve.others)
        let measured = steps.map(\.third), slopes = steps.map(\.slope)
        let total = Self.square(measured), steep = Self.square(slopes)
        guard total > 0 else { throw AnalysisRefusal("Every 3ω value is 0, so there is nothing to explain") }
        let known = steps.compactMap(\.oscillation)
        // ΔT is never below 0. Where the longitudinal 3ω says so, it is not heating alone or its sign is wrong, and nothing can be predicted from it.
        let impossible = steps.filter { $0.oscillation ?? 0 < 0 }
        predicted = known.count == steps.count && impossible.isEmpty
        if !impossible.isEmpty {
            unused = "纵向 3ω 没有用：在 \(impossible.map(Self.range).joined(separator: "、")) 它给出的 ΔT 小于 0，发热做不到。可能是符号接反、信号太小，或者纵向 3ω 有别的来源"
        } else if curve.longitudinal && !predicted {
            unused = "纵向数据没有用：在 \(steps.filter { $0.oscillation == nil }.map(Self.range).joined(separator: "、")) 缺纵向 1ω 或 3ω，或者纵向 1ω 不随温度变，算不出 ΔT"
        } else {
            unused = nil
        }
        if predicted {
            heat = zip(known, slopes).map { -$0 * $1 / 2 }
            (oscillation, error) = (known.max() ?? 0, nil)
        } else {
            guard steep > 0 else { throw AnalysisRefusal("1ω does not change with temperature here, so heating gives no 3ω at all") }
            // Least squares for R3 = -½ ΔT dR1/dT. Heating cannot make the film oscillate by less than nothing.
            let best = max(0, -2 * zip(measured, slopes).map { $0 * $1 }.reduce(0, +) / steep)
            heat = slopes.map { -best * $0 / 2 }
            let rest = Self.square(zip(measured, heat).map { $0 - $1 })
            (oscillation, error) = (best, 2 * (rest / Double(steps.count - 1) / steep).squareRoot())
        }
        share = 1 - Self.square(zip(measured, heat).map { $0 - $1 }) / total
    }

    private static func square(_ values: [Double]) -> Double { values.map { $0 * $0 }.reduce(0, +) }

    /// What another shape explains when it may be scaled freely, like the heating.
    private func explained(by shape: [Double]) -> Double {
        let (overlap, size) = (zip(steps.map(\.third), shape).map { $0 * $1 }.reduce(0, +), Self.square(shape))
        return size > 0 ? overlap * overlap / size / Self.square(steps.map(\.third)) : 0
    }

    // MARK: In words

    var words: [String] {
        let left = zip(steps, heat).map { ($0, $0.third - $1) }
        guard let worst = left.max(by: { abs($0.1) < abs($1.1) }) else { return [] }
        let toward = zip(steps, heat).map { $0.third * $1 }.reduce(0, +)
        let most = predicted ? "发热能解释 3ω 的 \(percent(share))" : "发热最多能解释 3ω 的 \(percent(share))"
        let place = "剩下最多的在 \(Self.range(worst.0))：测到 \(milli(worst.0.third)) mΩ，剩 \(milli(worst.1)) mΩ"
        var words: [String]
        if share > 0 {
            words = ["\(most)，\(place)"]
        } else if predicted, toward > 0 {
            words = ["发热解释不了这条 3ω：纵向 3ω 算出来的发热符号对，但比测到的大一倍以上。要么两边的标度不一样，要么有别的来源把它抵消了。\(place)"]
        } else if predicted, toward == 0 {
            words = ["发热解释不了这条 3ω：按纵向 3ω 算，发热给不出这里的 3ω。\(place)"]
        } else {
            words = ["发热解释不了这条 3ω：按 1ω 随温度的变化，它给出的符号和测到的相反。\(place)"]
        }
        if predicted {
            words.append("温度振荡 ΔT 由纵向 3ω 算出来，最大 \(significant(oscillation)) K。所以发热这部分是预测，不是拟合")
        } else if oscillation > 0 {
            words.append("需要的温度振荡 ΔT 是 \(significant(oscillation)) ± \(significant(error ?? 0, 2)) K。它是从这条 3ω 自己拟合出来的，所以这是发热最多能占多少，不是发热的证明")
        }
        if let unused { words.append(unused) }
        if let coldest = steps.first, oscillation > 0.1 * coldest.low { words.append("这个 ΔT 超过最低温度的十分之一，公式要求它很小，低温那一端只能当作大概") }
        words += zip(steps, heat).map { "\(Self.range($0))：测到 \(milli($0.third))，发热 \(milli($1))，剩 \(milli($0.third - $1)) mΩ" }
        words.append("对照：同样只放一个参数，和 1ω 成正比能解释 \(percent(explained(by: steps.map(\.first))))（接触或电流源失真是这个形状），不随温度变能解释 \(percent(explained(by: steps.map { _ in 1 })))")
        // ΔT is never below 0, so the sign of the heating is known without any fit.
        let against = steps.filter { $0.third * $0.slope > 0 }
        if !against.isEmpty, share > 0 { words.append("在 \(against.map(Self.range).joined(separator: "、")) 发热的符号和测到的相反：那里不管 ΔT 怎么随温度变，发热都解释不了") }
        if !predicted { words.append("把 ΔT 当作不随温度变。低温下（尤其 10 K 附近）它变化很大，所以符号相同的低温段，剩下的也可能还是发热") }
        words.append("前提：1ω 和 3ω 在同一个标度上，3ω 取的是和电流同相的分量，符号没有接反")
        if steps.count < 4 { words.append("只有 \(steps.count + 1) 个温度，能拟合上也说明不了多少") }
        if !unpaired.isEmpty { words.append("这些温度缺 1ω 或 3ω，没有用：\(unpaired.map { "\(significant($0)) K" }.joined(separator: "、"))") }
        if !others.isEmpty { words.append("表里还有 \(others.map(HeatingCurve.name).joined(separator: "、"))，没有用到：这里只算发热给 3ω 的部分，只要 1ω 和 3ω") }
        words.append(predicted ? "没有检查的：纵向 3ω 本身有没有别的来源" : unused != nil ? "能分清发热和别的来源的数据：每个温度都有、符号核对过的纵向 1ω 和 3ω，或者改变频率的 3ω（发热随频率升高变小）" : "能分清发热和别的来源的数据：同一个器件的纵向 1ω 和 3ω，或者改变频率的 3ω（发热随频率升高变小）")
        return words
    }

    private static func range(_ step: HeatingStep) -> String { "\(significant(step.low))–\(significant(step.high)) K" }
    private func percent(_ share: Double) -> String { share < 1 && share >= 0.995 ? "99% 以上" : "\(significant(max(share, 0) * 100, 2))%" }
    private func milli(_ ohm: Double) -> String { significant(ohm * 1000) }
}
