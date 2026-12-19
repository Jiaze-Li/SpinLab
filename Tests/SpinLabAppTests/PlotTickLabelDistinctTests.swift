import Testing
@testable import SpinLabApp

/// #521: the labels of one axis tell its ticks apart; an axis whose labels already differ is unchanged.
@Suite("Plot tick labels")
struct PlotTickLabelDistinctTests {
    typealias Calc = PlotAxisSpacingCalculator

    @Test("Ticks a fraction of a percent apart do not all read 2e2")
    func tinySpanKeepsDigits() {
        let step = 0.0005
        let values = (0..<5).map { 200.0 + Double($0) * step }
        #expect(values.map { Calc.formatTick($0, step: step) }.allSatisfy { $0 == "2e2" })  // the old labels
        let labels = Calc.formatTicks(values, step: step)
        #expect(Set(labels).count == values.count, "\(labels)")
        #expect(labels.first == "200.0000" && labels.last == "200.0020")
    }

    @Test("Small values in scientific notation stay distinct")
    func smallValues() {
        let step = 1e-6
        let values = (0..<4).map { 2.8300e-4 + Double($0) * step }
        let labels = Calc.formatTicks(values, step: step)
        #expect(Set(labels).count == values.count, "\(labels)")
    }

    @Test("Labels that are already distinct do not change")
    func distinctUnchanged() {
        for (values, step) in [([0.0, 50, 100, 150], 50.0), ([-0.4, -0.2, 0, 0.2], 0.2), ([0.0, 20000, 40000], 20000.0), ([196.0, 198, 200], 2.0)] {
            #expect(Calc.formatTicks(values, step: step) == values.map { Calc.formatTick($0, step: step) })
        }
        #expect(Calc.formatTicks([196, 198, 200], step: 2) == ["196", "198", "200"])
    }

    @Test("Data that differs only by floating-point noise gets the axis of constant data")
    func noiseIsConstant() {
        #expect(PlotAxisBounds.isDegenerate(0.2, 0.2))
        #expect(PlotAxisBounds.isDegenerate(0.1999999999999999, 0.20000000000000007))
        #expect(!PlotAxisBounds.isDegenerate(0.2, 0.2000001))
        #expect(!PlotAxisBounds.isDegenerate(0, 1e-15))
    }
}
