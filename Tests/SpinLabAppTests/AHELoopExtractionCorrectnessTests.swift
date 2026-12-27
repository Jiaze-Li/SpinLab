import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("AHE loop extraction correctness (exchange bias, half-sweep, independent failure)")
struct AHELoopExtractionCorrectnessTests {

    /// Full hysteresis loop `+hMax -> -hMax -> +hMax` with switching at `hDesc` (descending) and `hAsc` (ascending).
    /// True coercivity `Hc = 0.5 * |hAsc - hDesc|`, exchange bias `H_ex = 0.5 * (hAsc + hDesc)`, plateau `±amplitude`.
    private func makeLoop(
        hMax: Double = 1.0,
        step: Double = 0.01,
        hDesc: Double,
        hAsc: Double,
        amplitude: Double = 2.0,
        sampleID: String = "S1"
    ) -> WorkbenchPlotSeries {
        let count = Int((2.0 * hMax / step).rounded())
        var xs: [Double] = []
        var ys: [Double] = []
        for i in 0...count {
            let h = hMax - Double(i) * step
            xs.append(h)
            ys.append(h >= hDesc ? amplitude : -amplitude)
        }
        for i in 1...count {
            let h = -hMax + Double(i) * step
            xs.append(h)
            ys.append(h >= hAsc ? amplitude : -amplitude)
        }
        return WorkbenchPlotSeries(label: "\(sampleID) | ch1", x: xs, y: ys, sampleID: sampleID)
    }

    @Test("Exchange-biased loop computes Hc = |H_asc - H_desc|/2 and matches ThreeOmegaLoopExtraction")
    func exchangeBiasedLoop() throws {
        // hDesc = +0.05 T, hAsc = +0.15 T => true Hc = 0.05 T, H_ex = +0.10 T, R_AHE = 2.0 Ω
        let series = makeLoop(hDesc: 0.05, hAsc: 0.15, amplitude: 2.0)
        let metric = try #require(ExtractAHEMetricsUseCase.extractSingleSeriesMetrics(series))
        let hc = try #require(metric.hc)
        let rAHE = try #require(metric.rAHE)
        #expect(abs(hc - 0.05) < 0.01, "expected true Hc ≈ 0.05 T, got \(hc)")
        #expect(metric.hcFailureReason == nil)
        #expect(abs(rAHE - 2.0) < 1e-6, "expected R_AHE = 2.0 Ω, got \(rAHE)")
        #expect(metric.rAHEFailureReason == nil)

        // Cross-caller parity on identical preprocessed input
        let threeOmegaHc = ThreeOmegaLoopExtraction.coerciveField(field: series.x, loop: series.y).value
        #expect(threeOmegaHc == hc)
    }

    @Test("Symmetric hysteresis loop matches hand calculation and ThreeOmegaLoopExtraction")
    func symmetricLoop() throws {
        // hDesc = -0.20 T, hAsc = +0.20 T => true Hc = 0.20 T, R_AHE = 1.5 Ω
        let series = makeLoop(hDesc: -0.20, hAsc: 0.20, amplitude: 1.5)
        let metric = try #require(ExtractAHEMetricsUseCase.extractSingleSeriesMetrics(series))
        let hc = try #require(metric.hc)
        let rAHE = try #require(metric.rAHE)
        #expect(abs(hc - 0.20) < 0.01)
        #expect(abs(rAHE - 1.5) < 1e-6)
        #expect(ThreeOmegaLoopExtraction.coerciveField(field: series.x, loop: series.y).value == hc)
    }

    @Test("Descending-only half-sweep keeps R_AHE and reports Hc unavailable through candidates")
    func descendingHalfSweep() throws {
        let xs = stride(from: 1.0, through: -1.0, by: -0.05).map { $0 }
        let ys = xs.map { $0 >= 0.0 ? 2.0 : -2.0 }
        let selection = AHEPlotSelectionItem(
            sampleKey: "S1",
            sourceFilePath: "/tmp/half.dat",
            channel: .ch1,
            conditions: [:],
            workflowID: "AHE",
            batchID: "B1"
        )
        let identity = BuildAHEResultCandidatesUseCase.seriesIdentityKey(for: selection)
        let series = WorkbenchPlotSeries(
            label: "S1 | ch1",
            x: xs,
            y: ys,
            sourceRef: selection.inputKey,
            sampleID: "S1",
            metadata: [WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey: identity]
        )

        let metric = try #require(ExtractAHEMetricsUseCase.extractSingleSeriesMetrics(series))
        #expect(metric.hc == nil)
        #expect(metric.hcFailureReason?.contains("ascending") == true)
        #expect(metric.rAHE.map { abs($0 - 2.0) < 1e-6 } == true)
        #expect(metric.rAHEFailureReason == nil)

        let verdicts = BuildAHEResultCandidatesUseCase().execute(
            selections: [selection],
            correctedSeries: [series],
            metrics: ["S1": metric]
        )
        guard case let .available(base)? = verdicts["S1"] else {
            Issue.record("expected .available with R_AHE only, got \(String(describing: verdicts["S1"]))")
            return
        }
        #expect(base.hc == nil)
        #expect(base.hcUnavailableReason?.contains("ascending") == true)
        #expect(base.rAHE.map { abs($0 - 2.0) < 1e-6 } == true)
    }

    @Test("One-sided sweep without negative plateau reports R_AHE unavailable instead of (yMax-yMin)/2")
    func oneSidedSweepNoFallback() throws {
        let xs = [0.0, 0.25, 0.5, 0.75, 1.0, 0.75, 0.5, 0.25, 0.0]
        let ys = [0.0, 0.5, 1.0, 1.5, 2.0, 1.5, 1.0, 0.5, 0.0]
        let series = WorkbenchPlotSeries(label: "S1 | ch1", x: xs, y: ys, sampleID: "S1")
        let metric = try #require(ExtractAHEMetricsUseCase.extractSingleSeriesMetrics(series))
        #expect(metric.rAHE == nil)
        #expect(metric.rAHEFailureReason?.contains("80%") == true)
    }

    @Test("Flat full ±1 T sweep returns genuine zero R_AHE and reports Hc unavailable")
    func flatFullSweep() throws {
        let xs = [1.0, 0.5, 0.0, -0.5, -1.0, -0.5, 0.0, 0.5, 1.0]
        let ys = Array(repeating: 1.0, count: xs.count)
        let series = WorkbenchPlotSeries(label: "S1 | ch1", x: xs, y: ys, sampleID: "S1")
        let metric = try #require(ExtractAHEMetricsUseCase.extractSingleSeriesMetrics(series))
        #expect(metric.rAHE == 0.0)
        #expect(metric.rAHEFailureReason == nil)
        #expect(metric.hc == nil)
        #expect(metric.hcFailureReason != nil)
    }

    @Test("Ambiguous multi-crossing ascending branch fails Hc identically to ThreeOmegaLoopExtraction while keeping R_AHE")
    func ambiguousAscendingCrossings() throws {
        let xs = [1.0, 0.5, 0.0, -0.5, -1.0, -0.6, -0.2, 0.1, 0.4, 0.7, 1.0]
        let ys = [2.0, 2.0, -2.0, -2.0, -2.0, 2.0, -2.0, 2.0, 2.0, 2.0, 2.0]
        let series = WorkbenchPlotSeries(label: "S1 | ch1", x: xs, y: ys, sampleID: "S1")
        let metric = try #require(ExtractAHEMetricsUseCase.extractSingleSeriesMetrics(series))
        #expect(metric.hc == nil)
        #expect(metric.hcFailureReason == ThreeOmegaLoopExtraction.coerciveField(field: xs, loop: ys).reason)
        #expect(metric.rAHE.map { abs($0 - 2.0) < 1e-6 } == true)
    }
}
