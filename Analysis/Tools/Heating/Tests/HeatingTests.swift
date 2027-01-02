import AnalysisFramework
import Testing
@testable import AnalysisHeating

/// Made-up films: a 1ω curve that falls towards a Curie temperature, and a 3ω that is heating, something else, or both.
struct HeatingTests {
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

    /// R1 in ohm, and its slope.
    static func film(_ dice: inout Dice) -> (value: (Double) -> Double, slope: (Double) -> Double) {
        let (size, bend, end) = (0.02 + 0.06 * dice.even(), -0.8 + 1.6 * dice.even(), 140 + 30 * dice.even())
        func value(_ temperature: Double) -> Double { size * max(0, 1 - pow(temperature / end, 2)).squareRoot() * (1 - bend * temperature / end) }
        return (value, { (value($0 + 0.05) - value($0 - 0.05)) / 0.1 })
    }

    static func table(_ temperatures: [Double], first: (Double) -> Double, third: (Double) -> Double) -> AnalysisTable {
        .init(csv: "temperature_K,harmonic,R_AHE_ohm\n" + temperatures.flatMap { ["\($0),1,\(first($0))", "\($0),3,\(third($0))"] }.joined(separator: "\n"))
    }

    func heating(_ table: AnalysisTable) throws -> AnalysisReport { try #require(analysis.run(table).reports.first) }

    @Test func pureHeatingIsFoundWithItsSize() throws {
        var dice = Dice(state: 1)
        let film = Self.film(&dice)
        let report = try heating(Self.table([10, 30, 50, 70, 90, 110], first: film.value, third: { -0.5 * 0.4 * film.slope($0) }))
        #expect(report.state == "fitted" && report.score ?? 0 > 0.99, "\(report.text)")
        let size = try #require(report.summary.first { $0.hasPrefix("需要的温度振荡 ΔT 是 ") }?.split(separator: " ").dropFirst(3).first).description
        #expect(abs((Double(size) ?? 0) - 0.4) < 0.02, "\(size)")
    }

    /// The same numbers from a separate program in Python (numpy), written before this one.
    @Test func agreesWithAnIndependentCalculation() throws {
        let rows = [(10, 57.729, 0.056773), (30, 53.014, 0.06667), (50, 47.015, 0.076503), (70, 40.723, 0.083)]
        let curve = Self.table(rows.map { Double($0.0) }, first: { t in rows.first { Double($0.0) == t }!.1 / 1000 }, third: { t in rows.first { Double($0.0) == t }!.2 / 1000 })
        let found = try heating(curve)
        #expect(found.score == 0.999 && found.summary.contains { $0.hasPrefix("需要的温度振荡 ΔT 是 0.5 ") }, "\(found.text)")
    }

    @Test func theRestIsNamedWithItsPlace() throws {
        var dice = Dice(state: 3)
        let film = Self.film(&dice)
        let report = try heating(Self.table([10, 30, 50, 70, 90, 110, 130], first: film.value, third: { -0.15 * film.slope($0) + ($0 < 40 ? 0.0004 : 0) }))
        #expect(report.summary[0].contains("剩下最多的在 10–30 K") && report.score ?? 1 < 0.9, "\(report.text)")
    }

    @Test func theWrongSignIsNoHeating() throws {
        var dice = Dice(state: 4)
        let film = Self.film(&dice)
        let report = try heating(Self.table([10, 30, 50, 70], first: film.value, third: { 0.2 * film.slope($0) }))
        #expect(report.score == 0 && report.summary[0].hasPrefix("发热解释不了这条 3ω"), "\(report.text)")
    }

    @Test func whereTheSignIsAgainstItNoTemperatureOscillationHelps() throws {
        // 1ω rises up to 30 K and falls after it; 3ω is above 0 everywhere.
        let report = try heating(Self.table([10, 30, 50, 70], first: { $0 < 40 ? 1 + 0.001 * $0 : 1.03 - 0.002 * ($0 - 30) }, third: { _ in 0.001 }))
        #expect(report.summary.contains { $0.contains("在 10–30 K 发热的符号和测到的相反") }, "\(report.text)")
    }

    @Test func withTheLongitudinalThirdHarmonicItIsPredictedAlsoWhenItChangesWithTemperature() throws {
        var dice = Dice(state: 5)
        let film = Self.film(&dice)
        func oscillation(_ temperature: Double) -> Double { 0.2 + 6 / temperature }
        let rows = [10.0, 25, 40, 55, 70, 90].flatMap { t in
            ["\(t),1,\(film.value(t)),\(300 + 0.8 * t)", "\(t),3,\(-0.5 * oscillation(t) * film.slope(t) + 0.0001),\(-0.5 * oscillation(t) * 0.8)"]
        }
        let report = try heating(.init(csv: "temperature_K,harmonic,R_AHE_ohm,R_xx_ohm\n" + rows.joined(separator: "\n")))
        #expect(report.state == "predicted" && report.summary.contains { $0.contains("由纵向 3ω 算出来") }, "\(report.text)")
        #expect(report.summary.filter { $0.contains("剩 0.1 mΩ") || $0.contains("剩 0.09") || $0.contains("剩 0.10") }.count >= 3, "\(report.text)")
    }

    /// Longitudinal values that cannot be heating, or are not all there, are not used, and the report says so and why.
    @Test func longitudinalValuesThatCannotServeAreNamed() throws {
        func report(along: (Double) -> (String, Double), hall: Double = -0.1) throws -> AnalysisReport {
            let rows = [10.0, 30, 50, 70].flatMap { t in ["\(t),1,\(0.06 - 0.0003 * t),\(along(t).0)", "\(t),3,\(hall * -0.0003),\(along(t).1)"] }
            return try heating(.init(csv: "temperature_K,harmonic,R_AHE_ohm,R_xx_ohm\n" + rows.joined(separator: "\n")))
        }
        let turned = try report(along: { ("\(300 + $0)", 0.1) })
        #expect(turned.state == "fitted" && turned.summary.contains { $0.contains("10–30 K、30–50 K、50–70 K 它给出的 ΔT 小于 0") }, "\(turned.text)")
        let gap = try report(along: { ($0 == 70 ? "" : "\(300 + $0)", -0.1) })
        #expect(gap.state == "fitted" && gap.summary.contains { $0.contains("纵向数据没有用：在 50–70 K 缺") }, "\(gap.text)")
        let none = try report(along: { ("\(300 + $0)", 0) })
        #expect(none.state == "predicted" && none.score == 0 && none.summary[0].contains("发热给不出这里的 3ω"), "\(none.text)")
        let tooMuch = try report(along: { ("\(300 + $0)", -0.5) })
        #expect(tooMuch.score == 0 && tooMuch.summary[0].contains("大一倍以上"), "\(tooMuch.text)")
        let against = try report(along: { ("\(300 + $0)", -0.1) }, hall: 0.1)
        #expect(against.score == 0 && against.summary[0].contains("符号和测到的相反"), "\(against.text)")
    }

    @Test func whatIsNotEnoughIsRefused() throws {
        func reason(_ rows: String) throws -> String { try #require(analysis.run(.init(csv: "temperature_K,harmonic,R_AHE_ohm\n" + rows)).refused.first).reason }
        #expect(try reason("10,1,1\n10,3,1\n30,1,2\n30,3,1\n50,1,3").contains("at 2 temperature(s)"))
        #expect(try reason("10,1,1\n10,3,0\n30,1,2\n30,3,0\n50,1,3\n50,3,0").contains("nothing to explain"))
        #expect(try reason("10,1,1\n10,3,1\n30,1,1\n30,3,1\n50,1,1\n50,3,1").contains("does not change"))
        #expect(try reason("10,2,1").contains("There is no 1ω") && reason("0,1,1").contains("larger than 0"))
    }

    /// 2ω is often recorded along with 1ω and 3ω. It is no part of the heating: nothing changes but one sentence that says it was there.
    @Test func otherHarmonicsBesideThemChangeNothing() throws {
        var dice = Dice(state: 6)
        let film = Self.film(&dice), temperatures = [10.0, 30, 50, 70, 90]
        let plain = Self.table(temperatures, first: film.value, third: { -0.2 * film.slope($0) })
        let alone = try heating(plain)
        // Large, at a temperature of its own, and a little off the temperature of the others.
        for more in [temperatures.map { "\($0 + 0.3),2,0.5" }, ["30,2,-0.5"], ["130,2,0.5"], ["30,2,0.5", "30,4,0.5"]] {
            let report = try heating(.init(csv: plain.csv + "\n" + more.joined(separator: "\n")))
            let (said, rest) = (report.summary.filter { $0.contains("没有用到") }, report.summary.filter { !$0.contains("没有用到") })
            #expect(report.score == alone.score && report.state == alone.state && rest == alone.summary, "\(report.text)")
            #expect(said.count == 1 && said[0].hasPrefix(more.count == 2 ? "表里还有 2ω、4ω" : "表里还有 2ω"), "\(report.text)")
        }
        #expect(!alone.text.contains("没有用到"))
    }

    /// A 2ω must not be taken for a missing 3ω.
    @Test func anotherHarmonicDoesNotStandInForAMissingOne() throws {
        func reason(_ rows: String) throws -> String { try #require(analysis.run(.init(csv: "temperature_K,harmonic,R_AHE_ohm\n" + rows)).refused.first).reason }
        #expect(try reason("10,1,3\n10,2,1\n30,1,2\n30,2,1\n50,1,1\n50,2,1").contains("There is no 3ω, only 1ω, 2ω"))
        #expect(try reason("10,2,3\n10,3,1\n30,2,2\n30,3,1\n50,2,1\n50,3,1").contains("There is no 1ω, only 2ω, 3ω"))
        #expect(try reason("10,1,3\n10,3,1\n30,1,2\n30,3,1\n50,1,1\n50,2,1").contains("at 2 temperature(s)"))
        #expect(try reason("10,1,3\n10,3,1\n30,1,2\n30,3,1\n50,1,1\n50,3,1\n50,2.5,1").contains("not 2.5") && reason("10,1,3\n10,3,1\n30,1,2\n30,3,1\n50,1,1\n50,3,1\n50,0,1").contains("not 0"))
    }

    /// What the share is worth: how often it reaches 80 % with 2 and 10 % noise on 3ω and a tenth of that on 1ω, for heating alone and for a 3ω that has nothing to do with it.
    @Test(arguments: [(5, 20.0, 85, 25), (7, 20.0, 75, 15), (13, 10.0, 75, 15)])
    func exam(count: Int, step: Double, heatingAtLeast: Int, otherAtMost: Int) throws {
        func high(_ third: (inout Dice, @escaping (Double) -> Double) -> ((Double) -> Double)) throws -> Int {
            var reached = 0
            for seed in 0..<100 {
                var dice = Dice(state: UInt64(seed * 977 + 5))
                let film = Self.film(&dice), noise = seed % 2 == 0 ? 0.02 : 0.1, signal = third(&dice, film.slope)
                let temperatures = (0..<count).map { 10 + step * Double($0) }, values = temperatures.map(signal)
                let size = (values.map { $0 * $0 }.reduce(0, +) / Double(count)).squareRoot()
                let (firsts, thirds) = (temperatures.map { film.value($0) * (1 + noise / 10 * dice.bell()) }, values.map { $0 + noise * size * dice.bell() })
                let report = try heating(Self.table(temperatures, first: { t in firsts[temperatures.firstIndex(of: t)!] }, third: { t in thirds[temperatures.firstIndex(of: t)!] }))
                reached += report.score ?? 0 >= 0.8 ? 1 : 0
            }
            return reached
        }
        let heated = try high { dice, slope in
            let (size, drift) = (0.05 + dice.even(), -0.4 + 0.8 * dice.even())
            return { -0.5 * size * (1 + drift * ($0 - 70) / 70) * slope($0) }
        }
        let other = try high { dice, _ in
            let waves = (0..<12).map { _ in (dice.bell(), dice.bell() / 40, 2 * .pi * dice.even()) }
            return { t in waves.map { 1e-5 * $0.0 * cos($0.1 * t + $0.2) }.reduce(0, +) }
        }
        print("[heating-exam] \(count) temperatures: heating alone reaches 80 % in \(heated) of 100, something else in \(other)")
        #expect(heated >= heatingAtLeast && other <= otherAtMost)
    }
}
