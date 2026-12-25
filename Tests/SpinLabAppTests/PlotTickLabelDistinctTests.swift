import Foundation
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

    @Test("A label never rounds its tick to another number")
    func halfStepsAreShown() {
        #expect(Calc.formatTicks([7.5, 10, 12.5, 15], step: 2.5) == ["7.5", "10.0", "12.5", "15.0"])
        #expect(Calc.formatTicks([185.375, 185.4, 185.425], step: 0.025) == ["185.375", "185.400", "185.425"])
        #expect(Calc.formatTicks([0, 25, 50], step: 25) == ["0", "25", "50"])
    }

    @Test("Data that differs only by floating-point noise gets the axis of constant data")
    func noiseIsConstant() {
        #expect(PlotAxisBounds.isDegenerate(0.2, 0.2))
        #expect(PlotAxisBounds.isDegenerate(0.1999999999999999, 0.20000000000000007))
        #expect(!PlotAxisBounds.isDegenerate(0.2, 0.2000001))
        #expect(!PlotAxisBounds.isDegenerate(0, 1e-15))
    }

    @Test("Narrow ranges starting at 200 stay distinguishable through step 5e-10 and below (#696)")
    func narrowRangesAt200StayDistinct() {
        for exp in 4...12 {
            let step = 5.0 * pow(10.0, Double(-exp))
            let values = (0..<5).map { 200.0 + Double($0) * step }
            let lo = values.first!
            let hi = values.last!
            let degenerate = PlotAxisBounds.isDegenerate(lo, hi)

            if exp <= 11 {
                #expect(!degenerate, "exp=-\(exp) span=\(hi - lo) should not be degenerate at 200")
                #expect(Set(values).count == values.count)

                let labels = Calc.formatTicks(values, step: step)
                #expect(Set(labels).count == values.count, "exp=-\(exp) labels collided: \(labels)")
                if exp == 4 {
                    #expect(labels == ["200.0000", "200.0005", "200.0010", "200.0015", "200.0020"])
                }
                if exp == 9 {
                    #expect(labels.first == "200.000000000" && labels.last == "200.000000020")
                }

                // Exercise the real PlotAxisLayoutPlan path for both X and Y axes.
                let payload = WorkbenchPlotPayload(
                    workflowID: "narrow-axis",
                    workflowDisplayName: "NarrowAxis",
                    title: "NarrowAxis",
                    axisMapping: WorkbenchAxisMapping(xField: "X", yField: "Y"),
                    series: [WorkbenchPlotSeries(label: "S", x: values, y: values)]
                )
                let plan = PlotAxisLayoutPlan.compute(options: .init(), payload: payload)
                #expect(plan.xTicks.count >= 2)
                #expect(plan.yTicks.count >= 2)
                #expect(
                    Set(plan.xTicks.map(\.label)).count == Set(plan.xTicks.map(\.tickPoint.x)).count,
                    "exp=-\(exp) xTicks collided: \(plan.xTicks.map(\.label))"
                )
                #expect(
                    Set(plan.yTicks.map(\.label)).count == Set(plan.yTicks.map(\.tickPoint.y)).count,
                    "exp=-\(exp) yTicks collided: \(plan.yTicks.map(\.label))"
                )
            } else {
                #expect(degenerate, "exp=-\(exp) span=\(hi - lo) should be degenerate at 200")
                let payload = WorkbenchPlotPayload(
                    workflowID: "narrow-axis",
                    workflowDisplayName: "NarrowAxis",
                    title: "NarrowAxis",
                    axisMapping: WorkbenchAxisMapping(xField: "X", yField: "Y"),
                    series: [WorkbenchPlotSeries(label: "S", x: values, y: values)]
                )
                let bounds = PlotAxisBounds.resolve(payload: payload, options: .init())
                // Degenerate fallback uses raw span 1.0 with ±5% padding (~0.1 total span).
                #expect(abs((bounds.xMax - bounds.xMin) - 0.1) < 1e-6)
                #expect(abs((bounds.yMax - bounds.yMin) - 0.1) < 1e-6)
            }
        }
    }

    @Test("Multi-magnitude non-degenerate narrow tick sets produce distinct labels (#696)")
    func multiMagnitudeNarrowTicksStayDistinct() {
        let origins: [Double] = [-1e7, -200.0, 200.0, 1e4, 1e7, 1e-4]
        let relativeSteps: [Double] = [1e-5, 1e-7, 1e-9, 1e-11, 2.5e-12]

        for origin in origins {
            for relStep in relativeSteps {
                let step = abs(origin) * relStep
                let (ticks, chosenStep) = Calc.niceTicks(min: origin, max: origin + 4.0 * step, targetCount: 4)
                guard ticks.count >= 2,
                      let lo = ticks.first,
                      let hi = ticks.last,
                      !PlotAxisBounds.isDegenerate(lo, hi) else { continue }
                let labels = Calc.formatTicks(ticks, step: chosenStep)
                #expect(
                    Set(labels).count == Set(ticks).count,
                    "origin=\(origin) relStep=\(relStep) ticks=\(ticks) labels=\(labels)"
                )
            }
        }
    }
}
