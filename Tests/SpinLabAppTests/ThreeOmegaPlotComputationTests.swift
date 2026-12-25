import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// #451: the standalone 3ω computation gives the same plot data as the renderer calls the page made before.
@Suite("ThreeOmega plot computation")
struct ThreeOmegaPlotComputationTests {

    private func sweep(device: String, temperatureK: Double, rahe1: Double, rahe3: Double) -> ThreeOmegaFieldSweepResult {
        var result = ThreeOmegaFieldSweepResult(
            temperatureK: temperatureK,
            device: device,
            hField: [-1, -0.5, 0, 0.5, 1],
            r1omega: [-rahe1, -rahe1, 0, rahe1, rahe1],
            r3omega: [-rahe3, -rahe3, 0, rahe3, rahe3],
            iRms: 1e-4,
            rahe1omega: rahe1,
            rahe1omegaWA: rahe1 * 0.98,
            hc1omega: nil, hc3omega: nil,
            v3omegaWindow: rahe3 * 1e-4,
            v3omegaFit: rahe3 * 1e-4
        )
        result.sourceFilePath = "/data/PN120/\(device)_\(Int(temperatureK))K.csv"
        return result
    }

    private func ingestion() -> ThreeOmegaIngestionResult {
        ThreeOmegaIngestionResult(
            fieldSweeps: [
                sweep(device: "D1", temperatureK: 100, rahe1: 0.10, rahe3: 0.20),
                sweep(device: "D1", temperatureK: 200, rahe1: 0.30, rahe3: 0.60),
                sweep(device: "D1", temperatureK: 300, rahe1: 0.50, rahe3: 1.00),
            ],
            rtResult: ThreeOmegaRTResult(device: "D1", temperatureK: [100, 200, 300], rxx: [10, 12, 14]),
            device: "D1"
        )
    }

    private let methods = ThreeOmegaPlotComputation.Methods(
        rahe1omega: .window, rahe3omega: .highField,
        rahe1omegaVsDevice: .window, rahe3omegaVsDevice: .highField, scaling: .window
    )

    @Test("each plot matches the renderer call it replaces")
    func parityWithRendererCalls() {
        let data = ingestion()
        let renderer = ThreeOmegaPlotRenderer()
        let sweeps = data.fieldSweeps
        let order = ThreeOmegaPlotComputation.defaultFieldSweepOrder(sweeps)

        #expect(ThreeOmegaPlotComputation.manifestPayload(.rahe, ingestion: data, seriesOrder: order, methods: methods, renderer: renderer)
            == renderer.makeRAHEPayload(sweeps: sweeps, device: "D1", seriesOrder: order, rahe1Method: .window, rahe3Method: .highField))
        #expect(ThreeOmegaPlotComputation.manifestPayload(.fieldSweep1omega, ingestion: data, seriesOrder: order, renderer: renderer)
            == renderer.makeR1omegaPayload(sweeps: sweeps, device: "D1", seriesOrder: order))
        #expect(ThreeOmegaPlotComputation.manifestPayload(.fieldSweep3omega, ingestion: data, seriesOrder: order, renderer: renderer)
            == renderer.makeR3omegaPayload(sweeps: sweeps, device: "D1", seriesOrder: order))
        #expect(ThreeOmegaPlotComputation.manifestPayload(.rahe1omegaVsDevice, ingestion: data, methods: methods, renderer: renderer)
            == renderer.makeRAHE1omegaVsDevicePayload(sweeps: sweeps, device: "D1", method: .window))
        #expect(ThreeOmegaPlotComputation.manifestPayload(.rahe3omegaVsDevice, ingestion: data, methods: methods, renderer: renderer)
            == renderer.makeRAHE3omegaVsDevicePayload(sweeps: sweeps, device: "D1", method: .highField))
        #expect(ThreeOmegaPlotComputation.manifestPayload(.hcVsT, ingestion: data, renderer: renderer)
            == renderer.makeHcPayload(sweeps: sweeps, device: "D1"))
        #expect(ThreeOmegaPlotComputation.manifestPayload(.rtCurve, ingestion: data, renderer: renderer)
            == data.rtResult.flatMap { renderer.makeRTPayload(rt: $0) })
    }

    @Test("stacked display data matches the renderer, hidden curves included")
    func displayParity() {
        let data = ingestion()
        let renderer = ThreeOmegaPlotRenderer()
        let order = ThreeOmegaPlotComputation.defaultFieldSweepOrder(data.fieldSweeps)
        let hidden = [order[1]]
        let viaComputation = ThreeOmegaPlotComputation.displayPayload(
            .fieldSweep3omega, ingestion: data, seriesOrder: order, hiddenSeriesKeys: hidden, renderer: renderer
        )
        let direct = renderer.makeR3omegaDisplayPayload(sweeps: data.fieldSweeps, device: "D1", seriesOrder: order, hiddenSeriesKeys: hidden)
        #expect(viaComputation?.payload == direct?.payload)
        #expect(viaComputation?.warnings == direct?.warnings)
    }

    @Test("scaling plot needs a scaling result and carries the method tag")
    func scalingPlot() {
        let data = ingestion()
        let renderer = ThreeOmegaPlotRenderer()
        #expect(ThreeOmegaPlotComputation.manifestPayload(.scaling, ingestion: data, renderer: renderer) == nil)
        let scaling = ThreeOmegaScalingResult(
            points: [
                ThreeOmegaScalingPoint(temperatureK: 100, sigma2xx: 4.0, scalingY: 3.0),
                ThreeOmegaScalingPoint(temperatureK: 200, sigma2xx: 9.0, scalingY: 1.0)
            ],
            segments: []
        )
        #expect(ThreeOmegaPlotComputation.manifestPayload(.scaling, ingestion: data, scaling: scaling, methods: methods, renderer: renderer)
            == renderer.makeScalingPayload(result: scaling, device: "D1", method: "(WA)"))
    }

    @Test("default curve order puts the last sweep on top")
    func defaultOrder() {
        let sweeps = ingestion().fieldSweeps
        #expect(ThreeOmegaPlotComputation.defaultFieldSweepOrder(sweeps) == sweeps.map(\.stableSourceRef).reversed())
        #expect(ThreeOmegaWorkspaceStore.defaultFieldSweepVisualSeriesOrder(from: sweeps, workflowID: "3w", tab: .fieldSweep1omega)
            == ThreeOmegaPlotComputation.defaultFieldSweepOrder(sweeps))
    }

    @Test("scaling matches the use case and records the RT source and method")
    func scalingParity() throws {
        let data = ingestion()
        var rt = try #require(data.rtResult)
        rt.sourceFilePath = "/data/PN120/rt.dat"
        rt.channelID = "2"
        let geometry = ThreeOmegaGeometry(lxx: 20, lxy: 10, dNm: 5)
        let ranges = [ThreeOmegaFitRange()]
        let viaComputation = ThreeOmegaPlotComputation.scaling(
            sweeps: data.fieldSweeps, rt: rt, geometry: geometry, fitRanges: ranges, method: .window
        )
        var direct = ThreeOmegaScalingUseCase().executeWithIRms(
            fieldSweeps: data.fieldSweeps, rtResult: rt, geometry: geometry, fitRanges: ranges, v3Method: .window
        )
        direct.rtSourceFilePath = "/data/PN120/rt.dat"
        direct.rtChannelID = "2"
        // These hand-built sweeps carry no algorithm version, so only the extraction is known.
        direct.method = SampleResultMethod(extraction: "WA", signal: nil, algorithm: nil)
        #expect(direct.segments.count == 1)
        // Each fit gives its segment a fresh id, so compare everything but the id.
        #expect(withoutSegmentIDs(viaComputation) == withoutSegmentIDs(direct))
    }

    private func withoutSegmentIDs(_ result: ThreeOmegaScalingResult) -> ThreeOmegaScalingResult {
        var copy = result
        copy.segments = result.segments.map {
            ThreeOmegaScalingSegment(
                id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
                tLo: $0.tLo, tHi: $0.tHi, alpha: $0.alpha, beta: $0.beta,
                rSquared: $0.rSquared, pointCount: $0.pointCount, participatingXValues: $0.participatingXValues
            )
        }
        return copy
    }

    @Test("ingest with nothing selected matches the use case")
    func ingestParity() {
        #expect(ThreeOmegaPlotComputation.ingest(hits: []) == IngestThreeOmegaSelectionsUseCase().execute(hits: []))
    }
}
