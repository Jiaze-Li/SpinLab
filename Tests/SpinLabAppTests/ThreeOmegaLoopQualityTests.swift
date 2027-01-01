import Foundation
import Testing
@testable import SpinLabApp

/// How far a loop can be trusted (#1119): its noise, the error of its HFE and its even part. Synthetic loops only.
@Suite("3ω loop quality")
struct ThreeOmegaLoopQualityTests {
    typealias X = ThreeOmegaLoopExtraction

    /// +3 T → −3 T → +3 T, switching sharply at ∓0.4 T, its background removed, with pseudo-random noise of the given standard deviation.
    func loop(height: Double = 1, noise: Double = 0, even: Double = 0, open: Double = 0) -> (field: [Double], values: [Double]) {
        let down = (0...120).map { 3 - 0.05 * Double($0) }
        let field = down + down.reversed().dropFirst()
        var generator = SeededNoise(state: 7)
        let values = field.indices.map { i -> Double in
            let h = field[i], falling = i < down.count
            let state = falling ? (h > -0.4 ? 1.0 : -1.0) : (h < 0.4 ? -1.0 : 1.0)
            let late = !falling && h > 0.4 ? -open : 0
            return height * state + late + even * h * h / 9 + noise * generator.normal()
        }
        return (field, values)
    }

    @Test("The noise is that of one point, and the error of HFE is the scatter that noise gives")
    func noise() throws {
        let clean = loop(), noisy = loop(noise: 0.05)
        let a = try #require(X.quality(field: clean.field, loop: clean.values)), b = try #require(X.quality(field: noisy.field, loop: noisy.values))
        let none = try #require(a.noise), noise = try #require(b.noise), error = try #require(b.hfeError), height = try #require(b.hfe)
        // 0.05 on lines fitted to 19 points from 2.1 T to 3 T gives 0.076 at zero field.
        #expect(none < 1e-9 && abs(noise - 0.05) < 0.01)
        #expect(abs(error - 0.076) < 0.02 && abs(height - 1) < 4 * error)
    }

    @Test("The even part is what both field directions share, without the offset")
    func even() throws {
        let bent = loop(even: 0.5), plain = loop()
        let some = try #require(X.quality(field: bent.field, loop: bent.values.map { $0 + 4 })?.even)
        let none = try #require(X.quality(field: plain.field, loop: plain.values)?.even)
        #expect(abs(some - 0.5) < 0.06 && none < 1e-9)
    }

    @Test("A loop that is open only within its noise keeps a value here; one that is really open does not, and HFE itself does not change")
    func open() throws {
        let lost = loop(height: 0.02, noise: 0.05)
        #expect(X.highField(field: lost.field, loop: lost.values).value == nil)
        #expect(X.quality(field: lost.field, loop: lost.values)?.hfe != nil)
        let wide = loop(noise: 0.01, open: 0.8)
        #expect(X.highField(field: wide.field, loop: wide.values).value == nil)
        #expect(X.quality(field: wide.field, loop: wide.values)?.hfe == nil)
        let closed = loop(noise: 0.01)
        #expect(X.quality(field: closed.field, loop: closed.values)?.hfe == X.highField(field: closed.field, loop: closed.values).value)
    }
}

/// A fixed sequence, so that the test is the same every time.
private struct SeededNoise {
    var state: UInt64
    mutating func uniform() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return (Double(state >> 11) + 0.5) / Double(1 << 53)
    }
    mutating func normal() -> Double { (-2 * log(uniform())).squareRoot() * cos(2 * .pi * uniform()) }
}
