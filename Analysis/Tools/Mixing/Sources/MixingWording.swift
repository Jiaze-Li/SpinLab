import AnalysisFramework

extension Mixings {
    var words: [String] {
        let looped = sweeps.filter(\.hasLoop)
        var words: [String] = []
        if let worst = looped.max(by: { $0.ofHeight < $1.ofHeight }) {
            words.append("\(looped.count) 条霍尔曲线，随磁场变的偶部分中位数是回线高度的 \(Self.middle(looped.map(\.ofHeight))) 倍，最大 \(significant(worst.ofHeight, 2)) 倍（\(Self.name(worst))；回线本身小，倍数就大）。高场两头不平行就是它，混入 XX 是最常见的来源")
        } else {
            words.append("\(sweeps.count) 条霍尔曲线都看不出回线，没法说偶部分有多大")
        }
        for harmonic in Set(looped.map(\.harmonic)).sorted() {
            let own = looped.filter { $0.harmonic == harmonic }, seen = own.filter { abs($0.changing) > 2 * $0.changingError }.count
            words.append("\(harmonic)ω \(own.count) 条：随磁场变的偶部分中位数是回线的 \(Self.middle(own.map(\.ofHeight))) 倍，\(seen) 条超过误差的 2 倍；不随磁场变的偶部分中位数是 \(Self.middle(own.map { abs($0.constant / $0.height) })) 倍")
        }
        if !looped.isEmpty { words.append("回线高度用的是两头外推之差的一半，这两部分都抵消，所以只有这个毛病的曲线，回线高度可以照用。只看一头，或者没有配对就相减，才会受影响") }
        for (_, own) in Dictionary(grouping: looped, by: { "\($0.harmonic) \($0.device)" }).sorted(by: { $0.key < $1.key }) {
            let values = own.sorted { ($0.temperature, $0.place, $0.ofHeight) < ($1.temperature, $1.place, $1.ofHeight) }
            words.append("\(own[0].harmonic)ω\(own[0].device.isEmpty ? "" : " \(own[0].device)")：" + values.map { "\($0.place) \(significant($0.ofHeight, 2))" }.joined(separator: "、"))
        }
        let flat = sweeps.filter { !$0.hasLoop }
        if !flat.isEmpty, !looped.isEmpty { words.append("回线高度不到误差的 2 倍，比不了：\(flat.map(Self.name).joined(separator: "、"))") }
        if !unchecked.isEmpty { words.append("没查 \(unchecked.count) 条，高场两头的点不够，或者读数全一样：\(unchecked.joined(separator: "、"))") }
        words.append("分不开的：低对称晶体的霍尔电压自己也可以有偶的部分；不随磁场变的那部分还可能是仪器的零点。XX 自己有没有回线，这里看不到")
        return words
    }

    private static func name(_ sweep: MixingSweep) -> String { ["\(sweep.harmonic)ω", sweep.device, sweep.place].filter { !$0.isEmpty }.joined(separator: " ") }
    private static func middle(_ values: [Double]) -> String {
        let sorted = values.sorted()
        return significant((sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2, 2)
    }
}
