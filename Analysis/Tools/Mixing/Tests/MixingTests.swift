import AnalysisFramework
import Testing
@testable import AnalysisMixing

/// Made-up sweeps whose odd and even parts are known, and sweeps that cannot answer.
struct MixingTests {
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

    enum Origin: CaseIterable { case nothing, offset, curved, drift, noise, linear, square }

    /// +1 T, -1 T, +1 T in steps of 0.04 T, with the direction the field moves in.
    static let path: [(field: Double, way: Double)] = {
        let down = (0...50).map { (field: 1 - Double($0) / 25, way: -1.0) }
        return down + down.reversed().map { (field: $0.field, way: 1.0) }
    }()

    /// A sweep with a loop of height 1, in units of it.
    static func sweep(_ origin: Origin, _ dice: inout Dice) -> [(field: Double, voltage: Double)] {
        let ordinary = dice.between(0.01, 1) * dice.sign(), turn = 0.1 + 0.3 * dice.even()
        var (linear, square, offset, bend, drift, noise) = (0.0, 0.0, 0.0, 0.0, 0.0, 0.003)
        let size = dice.between(0.15, 5) * dice.sign()
        switch origin {
        case .nothing: break
        case .offset: offset = 100 * size
        case .curved: bend = size
        case .drift: drift = size
        case .noise: noise = dice.between(0.02, 0.1)
        case .linear: (linear, offset) = (size, 10 * size)
        case .square: (square, offset) = (size, 10 * size)
        }
        return path.enumerated().map { step, point in
            let (field, way) = point, loop = tanh((field - way * turn) / 0.1)
            let odd = loop + ordinary * field + bend * (tanh(2 * field) - field), even = linear * abs(field) + square * field * field
            let time = drift * Double(step) / Double(path.count - 1)
            return (field, odd + even + offset + time + noise * dice.bell())
        }
    }

    static func rows(_ name: String, _ readings: [(field: Double, voltage: Double)], harmonic: Int = 1, _ more: String = "") -> [String] {
        readings.map { "\(name),\($0.field),\(harmonic),\($0.voltage)\(more)" }
    }

    static func table(_ rows: [String], _ more: String = "") -> AnalysisTable { .init(csv: (["sweep,field_T,harmonic,voltage_V\(more)"] + rows).joined(separator: "\n")) }

    /// Exact lines at both ends: height, offset, ordinary slope, even slope.
    static func lines(_ height: Double, _ offset: Double, _ odd: Double, _ even: Double) -> [(field: Double, voltage: Double)] {
        [1, 0.9, 0.8, 0.75, 0.3, -0.3, -0.75, -0.8, -0.9, -1].map { field in (field, (field > 0 ? height : -height) + offset + odd * field + even * abs(field)) }
    }

    func report(_ table: AnalysisTable) throws -> AnalysisReport { try #require(analysis.run(table).reports.first) }

    /// By hand: height 2, offset 6, an ordinary slope of 5 that must not count, and an even part of 0.5 at 1 T.
    @Test func theNumbersByHand() throws {
        let found = try report(Self.table(Self.rows("a", Self.lines(2, 6, 5, 0.5))))
        #expect(found.summary[0].hasPrefix("1 条霍尔曲线，随磁场变的偶部分中位数是回线高度的 0.25 倍，最大 0.25 倍（1ω a；"), "\(found.text)")
        #expect(found.summary[1].hasSuffix("不随磁场变的偶部分中位数是 3 倍"), "\(found.text)")
        #expect(found.state == "measured" && found.score == nil)
    }

    /// 200 sweeps of each origin. Counted is an even part above 0.1 of the height and above twice its error; the line is only for this count.
    @Test(arguments: [(Origin.nothing, 0, 0), (.offset, 0, 0), (.curved, 0, 0), (.drift, 0, 0), (.noise, 0, 10), (.linear, 200, 200), (.square, 200, 200)])
    func exam(origin: Origin, atLeast: Int, atMost: Int) throws {
        var (high, furthest) = (0, 0.0)
        for seed in 0..<200 {
            var dice = Dice(state: UInt64(seed * 977 + 5))
            let found = try #require(MixingSweep(harmonic: 1, device: "", place: "", temperature: 0, readings: Self.sweep(origin, &dice)))
            if found.ofHeight > 0.1, abs(found.changing) > 2 * found.changingError { high += 1 }
            if [.nothing, .offset, .linear, .square].contains(origin) { furthest = max(furthest, abs(found.height - 1)) }
        }
        #expect((atLeast...atMost).contains(high), "\(origin): \(high) of 200")
        // What is even does not reach the height, however large it is.
        #expect(furthest < 0.03, "\(origin): the height is off by \(furthest)")
    }

    @Test func harmonicsAndDevicesAreKeptApart() throws {
        let rows = Self.rows("s", Self.lines(1, 0, 0, 0.1), ",b,10") + Self.rows("s", Self.lines(1, 0, 0, 0.4), harmonic: 3, ",b,10") + Self.rows("t", Self.lines(1, 0, 0, 0.2), ",a,10") + Self.rows("u", Self.lines(-1, 0, 0, 0.3), ",a,5")
        let found = try report(Self.table(rows, ",device,temperature_K"))
        #expect(found.summary[0].contains("最大 0.4 倍（3ω b 10 K；"), "\(found.text)")
        #expect(found.summary.contains("1ω a：5 K 0.3、10 K 0.2") && found.summary.contains("1ω b：10 K 0.1") && found.summary.contains("3ω b：10 K 0.4"), "\(found.text)")
    }

    @Test func whatCannotBeCheckedIsNamedAndRefusedWhenNothingIsLeft() throws {
        let oneSided = Self.lines(1, 0, 0, 0).filter { $0.field > 0 }
        var dice = Dice(state: 3)
        let flat = Self.path.map { (field: $0.field, voltage: 1 + dice.bell()) }
        let stuck = Self.path.map { (field: $0.field, voltage: 5.46e-5) }
        let found = try report(Self.table(Self.rows("a", Self.lines(1, 0, 0, 0)) + Self.rows("x", oneSided) + Self.rows("z", stuck) + Self.rows("y", flat)))
        #expect(found.summary.contains("没查 2 条，高场两头的点不够，或者读数全一样：1ω x、1ω z") && found.summary.contains("回线高度不到误差的 2 倍，比不了：1ω y"), "\(found.text)")
        #expect(try report(Self.table(Self.rows("y", flat))).summary[0].contains("都看不出回线"))
        func reason(_ rows: [String]) throws -> String { try #require(analysis.run(Self.table(rows)).refused.first).reason }
        #expect(try reason(Self.rows("x", oneSided)).contains("both signs") && reason(Self.rows("a", Self.lines(1, 0, 0, 0), harmonic: 4)).contains("not 4"))
    }
}
