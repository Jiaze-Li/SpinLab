import AnalysisFramework
import Testing
@testable import AnalysisBackground

/// Made-up sweeps: a 1ω loop on a longitudinal part, and a 3ω whose background has a known origin, or none.
struct BackgroundTests {
    struct Dice {
        var state: UInt64
        mutating func even() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992
        }
        mutating func bell() -> Double { (-2 * log(1 - even())).squareRoot() * cos(2 * .pi * even()) }
        /// Between the two, evenly on a scale of factors.
        mutating func between(_ low: Double, _ high: Double) -> Double { low * pow(high / low, even()) }
        mutating func sign() -> Double { even() < 0.5 ? -1 : 1 }
    }

    enum Origin: CaseIterable { case nothing, heating, loop, noise, added, clipped }

    /// The first and third harmonic of sin ωt that is cut off at `limit`.
    static func clipped(_ limit: Double) -> (first: Double, third: Double) {
        let steps = 2000
        func part(_ n: Double) -> Double {
            (0..<steps).map { step in
                let phase = 2 * .pi * (Double(step) + 0.5) / Double(steps)
                return 2 * min(limit, max(-limit, sin(phase))) * sin(n * phase) / Double(steps)
            }.reduce(0, +)
        }
        return (part(1), part(3))
    }

    /// 1ω and 3ω of one sweep, in volt.
    static func sweep(_ origin: Origin, _ dice: inout Dice) -> (first: [Double], third: [Double]) {
        let size = dice.between(1e-5, 1e-3), longitudinal = size * dice.between(0.3, 30) * dice.sign(), turn = 0.1 + 0.3 * dice.even()
        let fields = (0...50).map { 1 - Double($0) / 25 }, loop = fields.map { tanh(($0 + turn) / 0.1) } + fields.reversed().map { tanh(($0 - turn) / 0.1) }
        var (gain, leak) = (1.0, 0.0), added = 0.0, own = 0.0, noise = 1e-4
        switch origin {
        case .nothing: break
        case .heating: leak = -dice.between(2e-4, 5e-3)
        case .loop: own = dice.between(1e-3, 0.05) * dice.sign()
        case .noise: noise = dice.between(3e-3, 3e-2)
        case .added: added = dice.between(0.05, 0.8) * dice.sign()
        case .clipped: (gain, leak) = clipped(dice.between(0.3, 0.9))
        }
        let scale = abs(longitudinal) + size
        return (loop.map { ($0 * size + longitudinal) * gain + 1e-4 * size * dice.bell() },
                loop.map { ($0 * size + longitudinal) * leak + own * size * $0 + added * scale + noise * size * dice.bell() })
    }

    static func rows(_ name: String, _ sweep: (first: [Double], third: [Double]), _ more: String = "") -> [String] {
        zip(sweep.first, sweep.third).enumerated().flatMap { ["\(name),\($0),1,\($1.0)\(more)", "\(name),\($0),3,\($1.1)\(more)"] }
    }

    static func table(_ rows: [String], _ more: String = "") -> AnalysisTable { .init(csv: (["sweep,point,harmonic,voltage_V\(more)"] + rows).joined(separator: "\n")) }

    func report(_ table: AnalysisTable) throws -> AnalysisReport { try #require(analysis.run(table).reports.first) }

    /// By hand: 1ω is 3 ± 1 and 3ω is 0.5 and 0.7, so D = 0.6 / (3 + 1), the means are 0.2 apart and the loops 0.2 / 2.
    @Test func theNumbersByHand() throws {
        let found = try report(Self.table(Self.rows("a", ([2, 2, 4, 4], [0.5, 0.5, 0.7, 0.7]))))
        #expect(found.summary[0].hasPrefix("1 条 3ω 曲线，底子 D 最高 0.15（a）"), "\(found.text)")
        #expect(found.summary[2].contains("3ω 的平均值是 1ω 的 0.2 倍，3ω 随磁场变的部分是 1ω 的 0.1 倍") && found.summary[2].hasSuffix("这里回线的倍数是平均值的 50%"), "\(found.text)")
        #expect(found.state == "measured" && found.score == nil)
    }

    /// A current that is cut off: all of 3ω is the same multiple of 1ω, and that is between 0 and 1/3.
    @Test(arguments: [0.1, 0.5, 0.8]) func aClippedCurrentGivesEqualMultiples(limit: Double) throws {
        let (first, third) = Self.clipped(limit)
        #expect(third / first > 0 && third / first < 1.0 / 3)
        let loop = [-3.0, -2, 1, 5, 4], found = try report(Self.table(Self.rows("a", (loop.map { $0 * first }, loop.map { $0 * third }))))
        #expect(found.summary[2].hasSuffix("这里回线的倍数是平均值的 100%"), "\(found.text)")
    }

    @Test func whatClippingCannotDoIsSaid() throws {
        for (third, why) in [(-0.5, "是负的"), (0.4, "超过 1/3")] {
            let found = try report(Self.table(Self.rows("a", ([1, 1, 1.5, 1.5], [third, third, third, third].map { $0 * 1.25 }))))
            #expect(found.summary[2].contains(why), "\(found.text)")
        }
        #expect(try report(Self.table(Self.rows("a", ([1, 1, 1, 1], [0.1, 0.1, 0.1, 0.1])))).summary[2].contains("没法和电流失真对照"))
        // What heating alone can give needs no other origin.
        #expect(try !report(Self.table(Self.rows("a", ([1, 1, 1.5, 1.5], [-0.01, -0.01, -0.01, -0.01])))).text.contains("削顶做不到"))
    }

    /// How often D is above 0.02 for 200 sweeps of each origin. The line is only for this count; the report draws none.
    @Test(arguments: [(Origin.nothing, 0, 0), (.heating, 0, 0), (.loop, 0, 0), (.noise, 0, 0), (.added, 200, 200), (.clipped, 190, 200)])
    func exam(origin: Origin, atLeast: Int, atMost: Int) throws {
        let high = (0..<200).filter { seed in
            var dice = Dice(state: UInt64(seed * 977 + 5))
            let sweep = Self.sweep(origin, &dice)
            return BackgroundSweep(device: "", place: "", temperature: 0, first: sweep.first, third: sweep.third).map { $0.share > 0.02 } ?? false
        }.count
        #expect((atLeast...atMost).contains(high), "\(origin): \(high) of 200 above 0.02")
    }

    @Test func everySweepIsNamedOnceAndTheWorstDeviceComesFirst() throws {
        func flat(_ third: Double) -> (first: [Double], third: [Double]) { ([1, 1, 3, 3], [third, third, third, third]) }
        let rows = Self.rows("s1", flat(0.003), ",b,10,0.001") + Self.rows("s2", flat(0.6), ",a,50,0.001") + Self.rows("s3", flat(0.03), ",a,10,0.001") + Self.rows("s4", flat(0.006), ",a,50,0.002")
        let found = try report(Self.table(rows, ",device,temperature_K,current_A"))
        #expect(found.summary[0].contains("最高 0.2（a 50 K 1 mA），中位数 0.006"), "\(found.text)")
        #expect(found.summary[1].hasPrefix("分布：0.1 以上 1 条，0.01 到 0.1 有 1 条，0.001 到 0.01 有 2 条，更小 0 条"), "\(found.text)")
        #expect(found.summary.contains("a：10 K 1 mA 0.01、50 K 1 mA 0.2、50 K 2 mA 0.002") && found.summary.firstIndex { $0.hasPrefix("a：") }! < found.summary.firstIndex { $0.hasPrefix("b：") }!, "\(found.text)")
    }

    @Test func whatCannotBeCheckedIsNamedAndRefusedWhenNothingIsLeft() throws {
        let alone = (0..<6).map { "x,\($0),3,1" }, few = ["y,0,1,1", "y,0,3,1", "y,1,3,1"], zero = Self.rows("z", ([0, 0, 0, 0], [1, 1, 1, 1]))
        let found = try report(Self.table(Self.rows("a", ([1, 1, 2, 2], [0, 0, 0, 1])) + alone + few + zero))
        #expect(found.summary.contains("没查 1 条，没有同时记录 1ω：x") && found.summary.contains("没查 1 条，1ω 和 3ω 一起读的点不到 4 个：y") && found.summary.contains("没查 1 条，1ω 全是 0：z"), "\(found.text)")
        func reason(_ rows: [String]) throws -> String { try #require(analysis.run(Self.table(rows)).refused.first).reason }
        #expect(try reason(alone).contains("没有同时记录 1ω") && reason(["a,0,2,1"]).contains("no row with harmonic 3"))
        #expect(try reason(Self.rows("a", ([1, 2, 3, 4], [1, 2, 3, 4])) + ["a,0,3,7"]).contains("twice"))
    }
}
