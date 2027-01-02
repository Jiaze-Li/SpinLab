import AnalysisFramework

extension Backgrounds {
    /// The sweeps with the highest background first.
    private var ranked: [BackgroundSweep] { sweeps.sorted { ($1.share, $0.device, $0.place) < ($0.share, $1.device, $1.place) } }

    var words: [String] {
        let ranked = ranked, shares = ranked.map(\.share)
        guard let worst = ranked.first else { return [] }
        let middle = (shares[(shares.count - 1) / 2] + shares[shares.count / 2]) / 2
        var words = ["\(sweeps.count) 条 3ω 曲线，底子 D 最高 \(significant(worst.share, 2))（\(Self.name(worst))）\(sweeps.count > 1 ? "，中位数 \(significant(middle, 2))" : "")。D 是 3ω 的平均值比上同一次扫描的 1ω"]
        func count(_ low: Double, _ high: Double) -> Int { shares.filter { $0 >= low && $0 < high }.count }
        words.append("分布：0.1 以上 \(count(0.1, .infinity)) 条，0.01 到 0.1 有 \(count(0.01, 0.1)) 条，0.001 到 0.01 有 \(count(0.001, 0.01)) 条，更小 \(count(0, 0.001)) 条。可以对照的：专门加热薄膜来测的时候，3ω 一般是 1ω 的 0.001 到 0.01")
        // Below what heating on purpose gives there is nothing that needs another origin.
        if worst.share > Self.heatedOnPurpose { words.append(Self.reason(worst)) }
        let devices = Dictionary(grouping: ranked, by: \.device).values.sorted { ($0[0].share, $1[0].device) > ($1[0].share, $0[0].device) }
        words += devices.map { own in
            let values = own.sorted { ($0.temperature, $0.place, $0.share) < ($1.temperature, $1.place, $1.share) }
            return "\(own[0].device.isEmpty ? "D" : own[0].device)：" + values.map { "\($0.place) \(significant($0.share, 2))" }.joined(separator: "、")
        }
        words += unchecked.map { "没查 \($0.places.count) 条，\($0.reason)：\($0.places.joined(separator: "、"))" }
        words.append("D 高，分不开是接触不好、电流源顶到电压上限、发热混进纵向、电容耦合，还是薄膜自己不随磁场变的 3ω。D 低也不说明噪声、1ω 的比例和接线没有问题")
        return words
    }

    /// The largest 3ω beside 1ω where a film is heated on purpose (Dames 2013).
    private static let heatedOnPurpose = 0.01

    private static func name(_ sweep: BackgroundSweep) -> String { [sweep.device, sweep.place].filter { !$0.isEmpty }.joined(separator: " ") }

    /// What a distorted current alone could do, and what it could not.
    private static func reason(_ sweep: BackgroundSweep) -> String {
        guard let mean = sweep.ofMean, let loop = sweep.ofLoop else { return "最高那条的 1ω 平均值是 0 或者不随磁场变，没法和电流失真对照" }
        let numbers = "最高那条：3ω 的平均值是 1ω 的 \(significant(mean, 2)) 倍，3ω 随磁场变的部分是 1ω 的 \(significant(loop, 2)) 倍。只是电流失真的话，这两个倍数相等，被削顶时在 0 到 1/3 之间"
        if mean < 0 || mean > 1.0 / 3 { return "\(numbers)。平均值那个倍数\(mean < 0 ? "是负的" : "超过 1/3")，光靠削顶做不到" }
        return "\(numbers)。这里回线的倍数是平均值的 \(significant(loop / mean * 100, 2))%"
    }
}
