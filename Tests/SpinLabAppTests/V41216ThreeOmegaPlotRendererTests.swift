import Foundation
import Testing
import SpinLabDomain
@testable import SpinLabApp

// MARK: - v4.1.2.16 — ThreeOmegaPlotRenderer scaling segment rendering tests
//
// Coverage:
//   - Fit line endpoints lie on the display-unit fit y = alpha·x + beta
//   - Δx = 0 (single unique x value) still yields a finite fit line
//   - Single full-range segment uses label "Fitting Results" (legacy) and shows R² in the title
//   - Multi-segment uses temperature-annotated label "Fit XxxK–XxxK" and no R² in the title
//   - No segments renders the scatter series only

private func makeSegment(
    tLo: Double = 100,
    tHi: Double = 300,
    alpha: Double = 1.0,
    beta: Double = 0.0,
    xValues: [Double]
) -> ThreeOmegaScalingSegment {
    ThreeOmegaScalingSegment(
        id: UUID(),
        tLo: tLo,
        tHi: tHi,
        alpha: alpha,
        beta: beta,
        rSquared: 1.0,
        pointCount: xValues.count,
        participatingXValues: xValues
    )
}

private func makePoints(sigma2xxValues: [Double]) -> [ThreeOmegaScalingPoint] {
    sigma2xxValues.enumerated().map { i, x in
        ThreeOmegaScalingPoint(
            temperatureK: Double(100 + i * 50),
            sigma2xx: x,
            scalingY: x * 1e-18   // arbitrary
        )
    }
}

@Suite("V41216 ThreeOmegaPlotRenderer — scaling segment rendering")
struct V41216PlotRendererScalingTests {

    private func makePayload(_ result: ThreeOmegaScalingResult) throws -> WorkbenchPlotPayload {
        try #require(ThreeOmegaPlotRenderer().makeScalingPayload(result: result))
    }

    // MARK: fit line geometry

    @Test("Fit line endpoints lie on the display-unit fit line")
    func fitLineEndpointsLieOnFit() throws {
        let xSI: [Double] = [1e11, 2e11, 3e11, 4e11, 5e11]
        let seg = makeSegment(alpha: 2e-31, beta: 1e-20, xValues: xSI)
        let payload = try makePayload(ThreeOmegaScalingResult(points: makePoints(sigma2xxValues: xSI), segments: [seg]))

        #expect(payload.series.count == 2)
        let fit = try #require(payload.series.last)
        #expect(fit.x.count == 2 && fit.y.count == 2)
        let alphaD = try #require(UnitBook.convertSlope(
            seg.alpha, fromX: "S²/m²", fromY: "Ω·m³/V²", toX: "kS²/cm²", toY: "mΩ·μm³/V²"
        ))
        let betaD = UnitBook.convert(seg.beta, fromSymbol: "Ω·m³/V²", toSymbol: "mΩ·μm³/V²")
        for (x, y) in zip(fit.x, fit.y) {
            #expect(abs(y - (alphaD * x + betaD)) <= 1e-9 * max(1, abs(y)))
        }
        #expect(fit.x[0] < fit.x[1])
    }

    @Test("Δx = 0 (all x identical) still yields a finite fit line")
    func deltaXZeroGivesFiniteFitLine() throws {
        let xSI: [Double] = [2e11, 2e11, 2e11]
        let seg = makeSegment(xValues: xSI)
        let payload = try makePayload(ThreeOmegaScalingResult(points: makePoints(sigma2xxValues: xSI), segments: [seg]))

        let fit = try #require(payload.series.last)
        #expect(fit.x.count == 2 && fit.y.count == 2)
        #expect((fit.x + fit.y).allSatisfy { $0.isFinite })
    }

    // MARK: series labels and title

    @Test("Single full-range segment uses legacy label and shows R² in the title")
    func singleFullRangeLabel() throws {
        let xSI: [Double] = [1e11, 3e11, 5e11]
        let result = ThreeOmegaScalingResult(points: makePoints(sigma2xxValues: xSI), segments: [makeSegment(xValues: xSI)])
        #expect(result.isSingleFullRange())
        let payload = try makePayload(result)

        #expect(payload.series.map(\.label) == ["Experiment Data", "Fitting Results"])
        #expect(payload.title.contains("R²=1.000"))
    }

    @Test("Multi-segment uses temperature-annotated labels and no R² in the title")
    func multiSegmentLabels() throws {
        let xLo: [Double] = [1e11, 2e11]
        let xHi: [Double] = [4e11, 5e11]
        let segLo = makeSegment(tLo: 100, tHi: 200, xValues: xLo)
        let segHi = makeSegment(tLo: 300, tHi: 400, xValues: xHi)
        let result = ThreeOmegaScalingResult(points: makePoints(sigma2xxValues: xLo + xHi), segments: [segLo, segHi])
        #expect(!result.isSingleFullRange())
        let payload = try makePayload(result)

        #expect(payload.series.map(\.label) == ["Experiment Data", "Fit 100K–200K", "Fit 300K–400K"])
        #expect(!payload.title.contains("R²"))
    }

    @Test("A single segment over part of the points uses a temperature label and no R² in the title")
    func singlePartialSegmentHasNoR2() throws {
        let xFit: [Double] = [1e11, 2e11]
        let xAll: [Double] = xFit + [4e11, 5e11]
        let seg = makeSegment(tLo: 100, tHi: 150, xValues: xFit)
        let result = ThreeOmegaScalingResult(points: makePoints(sigma2xxValues: xAll), segments: [seg])
        #expect(!result.isSingleFullRange())
        let payload = try makePayload(result)

        #expect(payload.series.map(\.label) == ["Experiment Data", "Fit 100K–150K"])
        #expect(!payload.title.contains("R²"))
    }

    // MARK: empty segments

    @Test("No segments renders the scatter series only")
    func noSegmentsRendersScatterOnly() throws {
        let xSI: [Double] = [1e11, 2e11, 3e11]
        let payload = try makePayload(ThreeOmegaScalingResult(points: makePoints(sigma2xxValues: xSI), segments: []))

        #expect(payload.series.map(\.label) == ["Experiment Data"])
        #expect(payload.series[0].x.count == 3)
    }
}
