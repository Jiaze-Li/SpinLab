import AnalysisFramework
import Testing
@testable import AnalysisNoise

/// Made-up sweeps whose height is known, with known noise, and sweeps without a loop.
struct NoiseTests {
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
    }

    enum Origin: CaseIterable { case loop, weak, none, leaning, wandering }

    /// +1 T, -1 T, +1 T in steps of 0.04 T, with the direction the field moves in.
    static let path: [(field: Double, way: Double)] = {
        let down = (0...50).map { (field: 1 - Double($0) / 25, way: -1.0) }
        return down + down.reversed().map { (field: $0.field, way: 1.0) }
    }()

    /// A sweep with noise of 1 in each reading, and the height of its loop.
    static func sweep(_ origin: Origin, _ dice: inout Dice) -> (height: Double, readings: [(field: Double, voltage: Double)]) {
        let height: Double = switch origin { case .loop: 100; case .weak: 8; case .none, .leaning: 0; case .wandering: 100 }
        let slope: Double = origin == .leaning ? 200 : 0
        var walk = 0.0
        return (height, path.map { field, way in
            if origin == .wandering { walk += dice.bell() }
            return (field, height * tanh((field - way * 0.3) / 0.1) + slope * field + 5000 + walk + dice.bell())
        })
    }

    static func rows(_ name: String, _ readings: [(field: Double, voltage: Double)], harmonic: Int = 1, _ more: String = "") -> [String] {
        readings.map { "\(name),\($0.field),\(harmonic),\($0.voltage)\(more)" }
    }

    static func table(_ rows: [String], _ more: String = "") -> AnalysisTable { .init(csv: (["sweep,field_T,harmonic,voltage_V\(more)"] + rows).joined(separator: "\n")) }

    /// Four readings at each end, off the line of height `height` by +1, -1, -1, +1 times `off`.
    static func ends(_ height: Double, _ off: Double) -> [(field: Double, voltage: Double)] {
        var readings: [(field: Double, voltage: Double)] = []
        for (field, sign) in [(1.0, 1.0), (0.9, -1.0), (0.8, -1.0), (0.7 + 1e-9, 1.0)] {
            readings.append((field: field, voltage: height + sign * off))
            readings.append((field: -field, voltage: sign * off - height))
        }
        return readings
    }

    func report(_ table: AnalysisTable) throws -> AnalysisReport { try #require(analysis.run(table).reports.first) }

    /// By hand: each end leaves 4 off², so s² = 8 off² / (8 - 4) = 2 off². At zero field s²(b) = s² (1/4 + 0.85² / 0.05) = 14.7 s², and
    /// the error of half the difference is s √(2 × 14.7) / 2 = 2.711 s.
    @Test func theNumbersByHand() throws {
        let found = try #require(NoiseSweep(harmonic: 1, device: "", place: "", temperature: 0, readings: Self.ends(7, 0.1)))
        #expect(abs(found.height - 7) < 1e-9 && abs(found.scatter - 0.1 * 2.0.squareRoot()) < 1e-6 && abs(found.error / found.scatter - 2.711) < 1e-3, "\(found)")
        let told = try report(Self.table(Self.rows("a", Self.ends(7, 0.1))))
        #expect(told.summary[0].hasPrefix("1 条霍尔曲线，回线高度是它自己误差的 18 倍（中位数），最差 18 倍（1ω a）") && told.summary[1].contains("每个读数的噪声中位数 0.14 V") && told.state == "measured" && told.score == nil, "\(told.text)")
    }

    /// 400 sweeps of each origin: how often the height is within one and within two errors of the truth, and how often a loop is seen.
    /// By the normal distribution 273 and 382 are within; with no loop 18 are seen by chance.
    @Test(arguments: [(Origin.loop, 250...290, 370...390, 400...400), (.weak, 250...290, 370...390, 390...400), (.none, 250...290, 370...390, 10...30), (.leaning, 250...290, 370...390, 10...30), (.wandering, 220...300, 340...390, 400...400)])
    func exam(origin: Origin, one: ClosedRange<Int>, two: ClosedRange<Int>, loops: ClosedRange<Int>) throws {
        var (within, twice, seen) = (0, 0, 0)
        for seed in 0..<400 {
            var dice = Dice(state: UInt64(seed * 977 + 5))
            let made = Self.sweep(origin, &dice), found = try #require(NoiseSweep(harmonic: 1, device: "", place: "", temperature: 0, readings: made.readings))
            let off = abs(found.height - made.height) / found.error
            within += off < 1 ? 1 : 0
            twice += off < 2 ? 1 : 0
            seen += found.hasLoop ? 1 : 0
        }
        #expect(one.contains(within) && two.contains(twice) && loops.contains(seen), "\(origin): \(within) within one error, \(twice) within two, \(seen) seen")
    }

    @Test func aHeightThatIsNotSeenGivesALimit() throws {
        let rows = Self.rows("s", Self.ends(7, 0.01), ",b,10") + Self.rows("s", Self.ends(0, 0.1), harmonic: 3, ",b,10") + Self.rows("t", Self.ends(1, 0.1), ",a,10") + Self.rows("u", Self.ends(1, 0), ",a,5")
        let found = try report(Self.table(rows, ",device,temperature_K"))
        // Two errors of 2.711 × 0.1414.
        #expect(found.summary.contains { $0.hasPrefix("看不出回线的，高度最多约（误差的 2 倍）：3ω b 10 K 0.77 V") }, "\(found.text)")
        #expect(found.summary.contains("1ω a：5 K 无穷大、10 K 2.6") || found.summary.contains { $0.hasPrefix("1ω a：5 K") && $0.hasSuffix("10 K 2.6") }, "\(found.text)")
        #expect(found.summary[1].hasPrefix("1ω 3 条") && found.summary[2].contains("3ω 1 条") && found.summary[2].hasSuffix("不到 2 有 1 条"), "\(found.text)")
    }

    @Test func whatCannotBeCheckedIsNamedAndRefusedWhenNothingIsLeft() throws {
        let oneSided = Self.ends(1, 0.1).filter { $0.field > 0 }, stuck = Self.path.map { (field: $0.field, voltage: 5.46e-5) }
        let found = try report(Self.table(Self.rows("a", Self.ends(1, 0.1)) + Self.rows("x", oneSided) + Self.rows("z", stuck)))
        #expect(found.summary.contains("没查 2 条，高场两头的点不够，或者读数全一样：1ω x、1ω z"), "\(found.text)")
        func reason(_ rows: [String]) throws -> String { try #require(analysis.run(Self.table(rows)).refused.first).reason }
        #expect(try reason(Self.rows("x", oneSided)).contains("both signs") && reason(Self.rows("a", Self.ends(1, 0.1), harmonic: 4)).contains("not 4"))
    }
}
