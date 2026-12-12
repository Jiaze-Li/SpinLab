import Foundation
import SpinLabDomain

/// Page-independent 3ω analysis for one device: selected Datasets + explicit methods -> sweeps and plot data.
///
/// The one entry for "which numbers go on which 3ω plot". The Workbench calls it for every tab, and a
/// headless caller can call the same functions, so the plot data is the same whoever asks (#451).
/// It reads no UI state and no file: every input is a parameter. Display state (hidden series, axis
/// overrides, styling) stays with the caller; only the renderer's labels, units and title settings
/// enter through `renderer`.
enum ThreeOmegaPlotComputation {

    /// The plots this computation builds. The Workbench maps its tabs onto these.
    enum Plot: String, CaseIterable, Sendable {
        case rahe
        case fieldSweep1omega
        case fieldSweep3omega
        case rahe1omegaVsDevice
        case rahe3omegaVsDevice
        case hcVsT
        case rtCurve
        case scaling

        var isFieldSweep: Bool { self == .fieldSweep1omega || self == .fieldSweep3omega }
    }

    /// Which estimate each plot uses (high-field extrapolation or window average).
    struct Methods: Sendable, Hashable {
        var rahe1omega: ThreeOmegaV3Method = .highField
        var rahe3omega: ThreeOmegaV3Method = .highField
        var rahe1omegaVsDevice: ThreeOmegaV3Method = .highField
        var rahe3omegaVsDevice: ThreeOmegaV3Method = .highField
        var scaling: ThreeOmegaV3Method = .highField
    }

    /// Reads one standard Dataset (the Library-side seam).
    typealias StandardResolver = IngestThreeOmegaSelectionsUseCase.StandardResolver

    // MARK: - Science

    /// Parses and fits the selected files of one device.
    static func ingest(
        hits: [WorkflowMeasurementSearchHit],
        rtAnalysisResult: RTAnalysisResult? = nil,
        numericDisplayBySample: [String: [String: String]] = [:],
        harmonic: Int = 3,
        resolveStandard: StandardResolver? = nil
    ) -> ThreeOmegaIngestionResult {
        IngestThreeOmegaSelectionsUseCase().execute(
            hits: hits,
            rtAnalysisResult: rtAnalysisResult,
            numericDisplayBySample: numericDisplayBySample,
            harmonic: harmonic,
            resolveStandard: resolveStandard
        )
    }

    /// Scaling law from the sweeps and the RT curve. The RT source is recorded with the result.
    static func scaling(
        sweeps: [ThreeOmegaFieldSweepResult],
        rt: ThreeOmegaRTResult,
        geometry: ThreeOmegaGeometry,
        fitRanges: [ThreeOmegaFitRange] = [ThreeOmegaFitRange()],
        method: ThreeOmegaV3Method = .highField
    ) -> ThreeOmegaScalingResult {
        var result = ThreeOmegaScalingUseCase().executeWithIRms(
            fieldSweeps: sweeps, rtResult: rt, geometry: geometry, fitRanges: fitRanges, v3Method: method
        )
        result.rtSourceFilePath = rt.sourceFilePath
        result.rtChannelID = rt.channelID
        return result
    }

    // MARK: - Plot data

    /// Default top-to-bottom order of the stacked field-sweep curves: highest row first.
    static func defaultFieldSweepOrder(_ sweeps: [ThreeOmegaFieldSweepResult]) -> [String] {
        Array(sweeps.map(\.stableSourceRef).reversed())
    }

    /// Plot data recorded with the plot (the manifest). Nil when there is nothing to plot.
    /// `seriesOrder` is used by the RAHE and field-sweep plots; `scaling` is needed only for `.scaling`.
    static func manifestPayload(
        _ plot: Plot,
        ingestion: ThreeOmegaIngestionResult,
        scaling: ThreeOmegaScalingResult? = nil,
        seriesOrder: [String]? = nil,
        methods: Methods = Methods(),
        renderer: ThreeOmegaPlotRenderer = ThreeOmegaPlotRenderer()
    ) -> WorkbenchPlotPayload? {
        let sweeps = ingestion.fieldSweeps
        let device = ingestion.device
        switch plot {
        case .rahe:
            return renderer.makeRAHEPayload(
                sweeps: sweeps, device: device, seriesOrder: seriesOrder,
                rahe1Method: methods.rahe1omega, rahe3Method: methods.rahe3omega
            )
        case .fieldSweep1omega:
            return renderer.makeR1omegaPayload(sweeps: sweeps, device: device, seriesOrder: seriesOrder)
        case .fieldSweep3omega:
            return renderer.makeR3omegaPayload(sweeps: sweeps, device: device, seriesOrder: seriesOrder)
        case .rahe1omegaVsDevice:
            return renderer.makeRAHE1omegaVsDevicePayload(sweeps: sweeps, device: device, method: methods.rahe1omegaVsDevice)
        case .rahe3omegaVsDevice:
            return renderer.makeRAHE3omegaVsDevicePayload(sweeps: sweeps, device: device, method: methods.rahe3omegaVsDevice)
        case .hcVsT:
            return renderer.makeHcPayload(sweeps: sweeps, device: device)
        case .rtCurve:
            return ingestion.rtResult.flatMap { renderer.makeRTPayload(rt: $0) }
        case .scaling:
            guard let scaling else { return nil }
            return renderer.makeScalingPayload(result: scaling, device: device, method: scalingMethodLabel(methods.scaling))
        }
    }

    /// Plot data as drawn. For the stacked field-sweep plots this is the offset, visible-only copy;
    /// for every other plot it is the manifest itself.
    static func displayPayload(
        _ plot: Plot,
        ingestion: ThreeOmegaIngestionResult,
        scaling: ThreeOmegaScalingResult? = nil,
        seriesOrder: [String]? = nil,
        hiddenSeriesKeys: [String] = [],
        methods: Methods = Methods(),
        renderer: ThreeOmegaPlotRenderer = ThreeOmegaPlotRenderer()
    ) -> (payload: WorkbenchPlotPayload, warnings: [String])? {
        let sweeps = ingestion.fieldSweeps
        let device = ingestion.device
        switch plot {
        case .fieldSweep1omega:
            return renderer.makeR1omegaDisplayPayload(
                sweeps: sweeps, device: device, seriesOrder: seriesOrder, hiddenSeriesKeys: hiddenSeriesKeys
            )
        case .fieldSweep3omega:
            return renderer.makeR3omegaDisplayPayload(
                sweeps: sweeps, device: device, seriesOrder: seriesOrder, hiddenSeriesKeys: hiddenSeriesKeys
            )
        default:
            return manifestPayload(
                plot, ingestion: ingestion, scaling: scaling, seriesOrder: seriesOrder,
                methods: methods, renderer: renderer
            ).map { ($0, []) }
        }
    }

    /// Why a plot is empty, where the computation can say (RAHE vs device only).
    static func emptyPlotWarnings(
        _ plot: Plot,
        ingestion: ThreeOmegaIngestionResult,
        methods: Methods = Methods(),
        renderer: ThreeOmegaPlotRenderer = ThreeOmegaPlotRenderer()
    ) -> [String] {
        switch plot {
        case .rahe1omegaVsDevice:
            return renderer.makeRAHE1omegaVsDeviceWarnings(sweeps: ingestion.fieldSweeps, method: methods.rahe1omegaVsDevice)
        case .rahe3omegaVsDevice:
            return renderer.makeRAHE3omegaVsDeviceWarnings(sweeps: ingestion.fieldSweeps, method: methods.rahe3omegaVsDevice)
        default:
            return []
        }
    }

    /// The method tag shown on the scaling plot.
    static func scalingMethodLabel(_ method: ThreeOmegaV3Method) -> String {
        method == .highField ? "(HFE)" : "(WA)"
    }

    // MARK: - Whole run

    /// One device's sweeps and the data of every plot that has something to show.
    struct Result: Sendable {
        let ingestion: ThreeOmegaIngestionResult
        let manifests: [Plot: WorkbenchPlotPayload]
        let warnings: [String]
    }

    /// Headless entry: computes the plot data of every plot from an ingestion, with the default
    /// series order. The Workbench builds each tab through the same `manifestPayload`.
    static func run(
        ingestion: ThreeOmegaIngestionResult,
        scaling: ThreeOmegaScalingResult? = nil,
        methods: Methods = Methods(),
        renderer: ThreeOmegaPlotRenderer = ThreeOmegaPlotRenderer()
    ) -> Result {
        let order = defaultFieldSweepOrder(ingestion.fieldSweeps)
        var manifests: [Plot: WorkbenchPlotPayload] = [:]
        var warnings = ingestion.warnings
        for plot in Plot.allCases {
            let seriesOrder: [String]? = plot.isFieldSweep ? order : nil
            if let payload = manifestPayload(
                plot, ingestion: ingestion, scaling: scaling, seriesOrder: seriesOrder,
                methods: methods, renderer: renderer
            ) {
                manifests[plot] = payload
            } else {
                warnings += emptyPlotWarnings(plot, ingestion: ingestion, methods: methods, renderer: renderer)
            }
        }
        return Result(ingestion: ingestion, manifests: manifests, warnings: warnings)
    }
}
