import Foundation
import SpinLabDomain

/// Page-independent 3ω analysis for one device: selected Datasets + explicit methods -> sweeps and plot data.
///
/// The one entry for "which numbers go on which 3ω plot". The Workbench calls it for every tab; a later
/// headless caller calls the same functions, so the plot data is the same whoever asks (#451).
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
    }

    /// Which estimate each plot uses (high-field extrapolation or window average).
    struct Methods: Sendable, Hashable {
        var rahe1omega: ThreeOmegaV3Method = .highField
        var rahe3omega: ThreeOmegaV3Method = .highField
        var rahe1omegaVsDevice: ThreeOmegaV3Method = .highField
        var rahe3omegaVsDevice: ThreeOmegaV3Method = .highField
        var scaling: ThreeOmegaV3Method = .highField
        /// Layout of the RAHE-vs-device plots (Sample comparison).
        var comparisonView: ThreeOmegaSampleComparison.View = .byTemperature
        /// The visible tolerances that decide what counts as the same temperature and current.
        var comparisonSettings: ThreeOmegaSampleComparison.Settings = ThreeOmegaSampleComparison.Settings()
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
        result.method = ThreeOmegaAlgorithm.method(sweeps: sweeps, extraction: method)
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
        case .rahe1omegaVsDevice, .rahe3omegaVsDevice:
            let comparison = sampleComparison(plot, ingestion: ingestion, methods: methods)
            return renderer.makeSampleComparisonPayload(
                result: comparison, view: methods.comparisonView, device: device, method: comparisonMethod(plot, methods)
            )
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
        case .rahe1omegaVsDevice, .rahe3omegaVsDevice:
            return manifestPayload(plot, ingestion: ingestion, methods: methods, renderer: renderer)
                .map { ($0, comparisonNotes(plot, ingestion: ingestion, methods: methods)) }
        case .rahe:
            return manifestPayload(plot, ingestion: ingestion, seriesOrder: seriesOrder, methods: methods, renderer: renderer)
                .map { ($0, raheNotes(ingestion: ingestion, methods: methods)) }
        default:
            return manifestPayload(
                plot, ingestion: ingestion, scaling: scaling, seriesOrder: seriesOrder,
                methods: methods, renderer: renderer
            ).map { ($0, []) }
        }
    }

    /// Temperatures left off the R_AHE–T plot, for 1ω and for the analysed harmonic alike, with the reason from the extraction.
    /// One line per curve and reason, so a curve that is missing altogether reads as one sentence.
    static func raheNotes(ingestion: ThreeOmegaIngestionResult, methods: Methods = Methods()) -> [String] {
        let sweeps = ingestion.fieldSweeps.sorted { ($0.temperatureK, $0.device) < ($1.temperatureK, $1.device) }
        let namesDevice = Set(sweeps.map(\.device)).count > 1
        return [(1, methods.rahe1omega), (3, methods.rahe3omega)].flatMap { harmonic, method -> [String] in
            var places: [String: [String]] = [:], order: [String] = []
            for sweep in sweeps {
                guard let why = sweep.raheAbsenceReason(harmonic: harmonic, method: method) else { continue }
                let curve = harmonic == 1 ? 1 : sweep.standardInput?.harmonic ?? 3
                let other = method == .highField ? "the window average is not used in its place" : "HFE is not used in its place"
                let text = "\(method.rawValue) gives no R_AHE(\(curve)ω) (\(why)); not drawn, and \(other)"
                if places[text] == nil { order.append(text) }
                places[text, default: []].append(
                    String(format: "%g K", (sweep.temperatureK * 10).rounded() / 10) + (namesDevice ? " (\(sweep.device))" : "")
                )
            }
            return order.map { "\((places[$0] ?? []).joined(separator: ", ")): \($0)" }
        }
    }

    // MARK: - Sample comparison (#508)

    /// Compares one fitted quantity across the devices and temperatures of the selected sweeps.
    /// `plot` must be `.rahe1omegaVsDevice` or `.rahe3omegaVsDevice`.
    static func sampleComparison(
        _ plot: Plot,
        ingestion: ThreeOmegaIngestionResult,
        methods: Methods = Methods()
    ) -> ThreeOmegaSampleComparison.Result {
        ThreeOmegaSampleComparison.compute(
            sweeps: ingestion.fieldSweeps,
            quantity: plot == .rahe1omegaVsDevice ? .rahe1omega : .rahe3omega,
            method: comparisonMethod(plot, methods),
            settings: methods.comparisonSettings
        )
    }

    /// The same comparison for any fitted quantity (R_AHE or, #513, Hc) of already fitted sweeps; the figure set and
    /// the Workbench's comparison share `ThreeOmegaSampleComparison.compute`.
    static func comparison(
        _ quantity: ThreeOmegaSampleComparison.Quantity,
        sweeps: [ThreeOmegaFieldSweepResult],
        method: ThreeOmegaV3Method = .highField,
        settings: ThreeOmegaSampleComparison.Settings = ThreeOmegaSampleComparison.Settings()
    ) -> ThreeOmegaSampleComparison.Result {
        ThreeOmegaSampleComparison.compute(sweeps: sweeps, quantity: quantity, method: method, settings: settings)
    }

    /// Who took part, repeats and their spread, what is not comparable, and the tolerances.
    static func comparisonNotes(_ plot: Plot, ingestion: ThreeOmegaIngestionResult, methods: Methods = Methods()) -> [String] {
        ThreeOmegaSampleComparison.notes(sampleComparison(plot, ingestion: ingestion, methods: methods), view: methods.comparisonView)
    }

    private static func comparisonMethod(_ plot: Plot, _ methods: Methods) -> ThreeOmegaV3Method {
        plot == .rahe1omegaVsDevice ? methods.rahe1omegaVsDevice : methods.rahe3omegaVsDevice
    }

    /// The method tag shown on the scaling plot.
    static func scalingMethodLabel(_ method: ThreeOmegaV3Method) -> String {
        method == .highField ? "(HFE)" : "(WA)"
    }
}
