import AnalysisFramework

extension Noises {
    var words: [String] {
        let ratios = sweeps.map(\.ratio), worst = sweeps.min { $0.ratio < $1.ratio } ?? sweeps[0]
        var words = ["\(sweeps.count) 条霍尔曲线，回线高度是它自己误差的 \(Self.times(Self.middle(ratios))) 倍（中位数），最差 \(Self.times(worst.ratio)) 倍（\(Self.name(worst))）"]
        for harmonic in Set(sweeps.map(\.harmonic)).sorted() {
            let own = sweeps.filter { $0.harmonic == harmonic }
            func count(_ range: Range<Double>) -> Int { own.filter { range.contains($0.ratio) }.count }
            let top = own.filter { $0.ratio >= 100 }.count
            words.append("\(harmonic)ω \(own.count) 条：每个读数的噪声中位数 \(significant(Self.middle(own.map(\.scatter)), 2)) V；信噪比 100 以上 \(top) 条，10 到 100 有 \(count(10..<100)) 条，2 到 10 有 \(count(2..<10)) 条，不到 2 有 \(count(0..<2)) 条")
        }
        for (_, own) in Dictionary(grouping: sweeps, by: { "\($0.harmonic) \($0.device)" }).sorted(by: { $0.key < $1.key }) {
            let values = own.sorted { ($0.temperature, $0.place, $0.ratio) < ($1.temperature, $1.place, $1.ratio) }
            words.append("\(own[0].harmonic)ω\(own[0].device.isEmpty ? "" : " \(own[0].device)")：" + values.map { "\($0.place) \(Self.times($0.ratio))" }.joined(separator: "、"))
        }
        let flat = sweeps.filter { !$0.hasLoop }
        if !flat.isEmpty { words.append("看不出回线的，高度最多约（误差的 2 倍）：" + flat.map { "\(Self.name($0)) \(significant($0.limit, 2)) V" }.joined(separator: "、") + "。这是上限，不是坏数据") }
        if !unchecked.isEmpty { words.append("没查 \(unchecked.count) 条，高场两头的点不够，或者读数全一样：\(unchecked.joined(separator: "、"))") }
        words.append("误差只算一条曲线里面的散布，不含两次测量之间的变化。信噪比高也不等于信号是对的")
        return words
    }

    private static func name(_ sweep: NoiseSweep) -> String { ["\(sweep.harmonic)ω", sweep.device, sweep.place].filter { !$0.isEmpty }.joined(separator: " ") }
    private static func times(_ ratio: Double) -> String { ratio.isFinite ? significant(ratio, 2) : "无穷大" }
    private static func middle(_ values: [Double]) -> Double {
        let sorted = values.sorted(), low = sorted[(sorted.count - 1) / 2], high = sorted[sorted.count / 2]
        return high.isFinite ? (low + high) / 2 : low
    }
}
