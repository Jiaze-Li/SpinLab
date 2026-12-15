import Foundation
import SpinLabDomain

/// The 3ω figures that can be saved as formal Plots (`xy_curves_plot_v1`): the stacked field sweeps of a
/// device and the Sample comparison across devices (#508). How one is prepared for drawing and what it
/// records as inputs lives here once; the Workbench page and automatic plotting (#452) both call it, so a
/// saved figure is the same whoever made it.
@MainActor
enum ThreeOmegaFormalFigure {

    nonisolated static let savableTabs: [ThreeOmegaWorkbenchTab] = [.fieldSweep1omega, .fieldSweep3omega, .rahe1omegaVsDevice, .rahe3omegaVsDevice]

    struct Prepared {
        let input: WorkbenchRenderPipeline.Input
        /// What is recorded with the plot (all series, unstacked).
        let manifestPayload: WorkbenchPlotPayload
        /// What is drawn.
        let displayPayload: WorkbenchPlotPayload
        let warnings: [String]
        /// The curve order the field-sweep figures resolved (nil for the comparison).
        let visualOrder: [String]?
        let tabSnapshot: WorkbenchTabDisplayStateSnapshot
    }

    enum Outcome {
        case prepared(Prepared)
        /// Nothing to draw; the warnings say why (the comparison explains a missing comparable group).
        case empty(warnings: [String])
    }

    nonisolated static func renderer(_ settings: ThreeOmegaRendererGlobalSettings) -> ThreeOmegaPlotRenderer {
        var renderer = ThreeOmegaPlotRenderer()
        renderer.workflowID = settings.workflowID
        renderer.showGrid = settings.showGrid
        renderer.seriesRenderMode = settings.seriesRenderMode
        renderer.chartStyleOverrides = settings.chartStyleOverrides
        renderer.globalPlotDefaults = settings.globalPlotDefaults
        renderer.legendAnchor = settings.legendAnchor
        renderer.minGapFraction = settings.minGapFraction
        renderer.titleTemplate = settings.titleTemplate
        renderer.titleTokens = settings.titleTokens
        renderer.displayUnits = settings.displayUnits
        return renderer
    }

    /// Prepares one savable tab for drawing. `tab` must be one of `savableTabs`.
    static func prepare(
        _ tab: ThreeOmegaWorkbenchTab,
        ingestion: ThreeOmegaIngestionResult,
        globalSettings: ThreeOmegaRendererGlobalSettings,
        methods: ThreeOmegaPlotComputation.Methods,
        tabs: TabRenderManager<ThreeOmegaWorkbenchTab>,
        tabSnapshot: WorkbenchTabDisplayStateSnapshot,
        fieldSweepSeriesOrder: [String]?,
        policy: DisplayOverridePolicy
    ) -> Outcome {
        let renderer = renderer(globalSettings)
        func pipelineInput(_ payload: WorkbenchPlotPayload, options: WorkbenchChartRenderer.Options, state: WorkbenchTabDisplayStateSnapshot) -> WorkbenchRenderPipeline.Input {
            tabs.buildPipelineInput(
                payload: payload, baseOptions: options, globalPlotDefaults: globalSettings.globalPlotDefaults, tabState: state,
                showPlotGrid: globalSettings.showGrid, seriesRenderMode: globalSettings.seriesRenderMode,
                chartStyleOverrides: globalSettings.chartStyleOverrides, legendAnchor: globalSettings.legendAnchor, for: tab
            )
        }
        switch tab {
        case .fieldSweep1omega, .fieldSweep3omega:
            let plot: ThreeOmegaPlotComputation.Plot = tab == .fieldSweep1omega ? .fieldSweep1omega : .fieldSweep3omega
            let visualOrder = fieldSweepSeriesOrder ?? tabSnapshot.seriesOrder
                ?? ThreeOmegaPlotComputation.defaultFieldSweepOrder(ingestion.fieldSweeps)
            guard var manifestPayload = ThreeOmegaPlotComputation.manifestPayload(
                plot, ingestion: ingestion, seriesOrder: visualOrder, methods: methods, renderer: renderer
            ) else { return .empty(warnings: []) }
            manifestPayload.semanticParams = ThreeOmegaWorkspaceStore.fieldSweepSemanticParams(
                tab: tab, device: ingestion.device, deviceMode: ingestion.deviceMode, devices: ingestion.devices,
                harmonic: ThreeOmegaFieldSweepResult.signalHarmonic(ingestion.fieldSweeps) ?? 3
            )
            let state = tabs.preparedDisplayState(
                for: tab, sourceIdentityKey: WorkbenchChartIdentity.makeSourceIdentityKey(from: manifestPayload), policy: policy
            ).with(seriesOrder: visualOrder)
            guard let display = ThreeOmegaPlotComputation.displayPayload(
                plot, ingestion: ingestion, seriesOrder: visualOrder, hiddenSeriesKeys: state.hiddenSeriesKeys,
                methods: methods, renderer: renderer
            ) else { return .empty(warnings: []) }
            let options = ThreeOmegaPlotRenderer.stackedOptions(sweepCount: ingestion.fieldSweeps.count)
            return .prepared(Prepared(
                input: pipelineInput(display.payload, options: options, state: state), manifestPayload: manifestPayload,
                displayPayload: display.payload, warnings: display.warnings, visualOrder: visualOrder, tabSnapshot: state
            ))
        case .rahe1omegaVsDevice, .rahe3omegaVsDevice:
            let plot: ThreeOmegaPlotComputation.Plot = tab == .rahe1omegaVsDevice ? .rahe1omegaVsDevice : .rahe3omegaVsDevice
            let notes = ThreeOmegaPlotComputation.comparisonNotes(plot, ingestion: ingestion, methods: methods)
            guard let payload = ThreeOmegaPlotComputation.manifestPayload(plot, ingestion: ingestion, methods: methods, renderer: renderer) else {
                return .empty(warnings: notes)
            }
            let state = tabs.preparedDisplayState(
                for: tab, sourceIdentityKey: WorkbenchChartIdentity.makeSourceIdentityKey(from: payload), policy: policy
            )
            return .prepared(Prepared(
                input: pipelineInput(payload, options: .init(), state: state), manifestPayload: payload,
                displayPayload: payload, warnings: notes, visualOrder: nil, tabSnapshot: state
            ))
        default:
            return .empty(warnings: [])
        }
    }

    // MARK: - What the saved Plot records

    /// The payload a saved figure records. The page keeps it as the tab's manifest (refreshed after every
    /// draw, so a redraw never changes what Save records); automatic plotting saves the same.
    nonisolated static func savedManifestPayload(
        _ tab: ThreeOmegaWorkbenchTab,
        ingestion: ThreeOmegaIngestionResult,
        workflowID: String,
        inputFiles: [String],
        seriesOrder: [String]?,
        titleTemplate: String,
        titleTokens: [String: String],
        displayUnits: [WorkbenchPhysicalQuantity: String],
        methods: ThreeOmegaPlotComputation.Methods
    ) -> WorkbenchPlotPayload? {
        switch tab {
        case .fieldSweep1omega, .fieldSweep3omega:
            return ThreeOmegaWorkspaceStore.fieldSweepManifestPayload(
                tab, workflowID: workflowID, device: ingestion.device, deviceMode: ingestion.deviceMode, devices: ingestion.devices,
                inputFiles: inputFiles, fieldSweeps: ingestion.fieldSweeps, seriesOrder: seriesOrder,
                titleTemplate: titleTemplate, titleTokens: titleTokens
            )
        case .rahe1omegaVsDevice, .rahe3omegaVsDevice:
            // The drawn payload itself: the manifest and the plot cannot disagree on series or sources.
            var renderer = ThreeOmegaPlotRenderer()
            renderer.workflowID = workflowID
            renderer.titleTemplate = titleTemplate
            renderer.titleTokens = titleTokens
            renderer.displayUnits = displayUnits
            return ThreeOmegaPlotComputation.manifestPayload(
                tab == .rahe1omegaVsDevice ? .rahe1omegaVsDevice : .rahe3omegaVsDevice,
                ingestion: ingestion, methods: methods, renderer: renderer
            )
        default:
            return nil
        }
    }

    /// The Datasets behind the figure of `tab`, or nil unless every sweep is a standard Dataset and every
    /// drawn curve can be traced. A field-sweep curve is one Dataset; a comparison curve spans the Datasets
    /// that put a point on it, so those are recorded as the Plot's inputs and the curve names none.
    static func capture(
        _ tab: ThreeOmegaWorkbenchTab,
        ingestion: ThreeOmegaIngestionResult,
        manifestPayload payload: WorkbenchPlotPayload,
        libraryRootPath: String,
        rt: RTAnalysisResult?
    ) -> XYCurvesAnalysisCapture? {
        guard !libraryRootPath.isEmpty, savableTabs.contains(tab), !payload.series.isEmpty,
              ingestion.fieldSweeps.allSatisfy({ $0.standardInput != nil }) else { return nil }
        var inputs: [PlotInputRef] = []
        var samples: [String: String] = [:]
        var bindings: [XYCurvesPlotCodec.CurveBinding] = []
        var auxiliary: [PlotInputRef] = []
        if tab == .rahe1omegaVsDevice || tab == .rahe3omegaVsDevice {
            let plotted = Set((payload.semanticParams["sourceFiles"] ?? "").split(separator: "\n").map(String.init))
            var seen = Set<String>()
            for sweep in ingestion.fieldSweeps where plotted.contains(sweep.stableSourceRef) {
                guard let input = sweep.standardInput, seen.insert(input.datasetID).inserted else { continue }
                let ref = PlotInputRef(datasetID: input.datasetID, channelID: measurementFileChannelID, revision: input.revision)
                auxiliary.append(ref)
                inputs.append(ref)
                samples[input.datasetID] = input.sampleUID
            }
            guard !auxiliary.isEmpty else { return nil }
            let sampleUID = comparisonCurveSampleUID(samples)
            for series in payload.series {
                guard let identity = series.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey] else { return nil }
                bindings.append(.init(identityKey: identity, sampleUID: sampleUID, datasetID: "", channelID: measurementFileChannelID))
            }
        } else {
            var byDataset: [String: ThreeOmegaStandardInput] = [:]
            for sweep in ingestion.fieldSweeps { if let input = sweep.standardInput { byDataset[input.datasetID] = input } }
            for series in payload.series {
                guard let identity = series.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey],
                      let ref = series.sourceRef, let input = byDataset[ref] else { return nil }
                inputs.append(PlotInputRef(datasetID: input.datasetID, channelID: measurementFileChannelID, revision: input.revision))
                samples[input.datasetID] = input.sampleUID
                bindings.append(.init(identityKey: identity, sampleUID: input.sampleUID, datasetID: input.datasetID, channelID: measurementFileChannelID))
            }
        }
        if let rt = rt?.standardInput {
            let ref = PlotInputRef(datasetID: rt.datasetID, channelID: rt.channelID, revision: rt.revision)
            auxiliary.append(ref)
            inputs.append(ref)
            samples[rt.datasetID] = rt.sampleUID
        }
        return XYCurvesAnalysisCapture(
            libraryRootPath: libraryRootPath, inputs: inputs, sampleUIDsByDataset: samples, bindings: bindings, auxiliaryInputs: auxiliary
        )
    }

    /// The Sample a comparison curve is recorded under: the one Sample all plotted Datasets belong to, or none
    /// when they span several (the curve then names no Sample; every input keeps its own in `sampleUIDsByDataset`).
    static func comparisonCurveSampleUID(_ sampleUIDsByDataset: [String: String]) -> String {
        let unique = Set(sampleUIDsByDataset.values)
        return unique.count == 1 ? (unique.first ?? "") : ""
    }

    /// The method ID a saved figure of `tab` records; reopening maps it back to the tab.
    nonisolated static func methodID(_ tab: ThreeOmegaWorkbenchTab) -> String {
        switch tab {
        case .fieldSweep1omega: return "3w_field_sweep_1omega_v1"
        case .rahe1omegaVsDevice: return "3w_rahe_1omega_vs_device_v1"
        case .rahe3omegaVsDevice: return "3w_rahe_nomega_vs_device_v1"
        default: return "3w_field_sweep_nomega_v1"
        }
    }

    nonisolated static func tab(methodID: String) -> ThreeOmegaWorkbenchTab {
        savableTabs.first { Self.methodID($0) == methodID } ?? .fieldSweep3omega
    }

    /// What the figure declares besides its Datasets: harmonic, the device dimensions of every device in
    /// it (so a change makes it out of date, K10), the RT curve, the focused device and, for the
    /// comparison, its layout, method and tolerances.
    static func declaredInputs(
        _ tab: ThreeOmegaWorkbenchTab,
        harmonic: Int,
        ingestion: ThreeOmegaIngestionResult?,
        deviceTables: [String: SampleDeviceGeometry?],
        rt: RTAnalysisResult?,
        focusKey: String?,
        methods: ThreeOmegaPlotComputation.Methods
    ) -> [String: String] {
        var declared = ["harmonic": "\(harmonic)"]
        var seen = Set<String>()
        for sweep in ingestion?.fieldSweeps ?? [] {
            guard let input = sweep.standardInput, let device = input.device, seen.insert(input.sampleUID + device).inserted else { continue }
            let table = deviceTables[input.sampleUID] ?? nil
            declared[SampleDeviceGeometry.declarationKey(sampleUID: input.sampleUID, device: device)] = SampleDeviceGeometry.declaration(table, device: device)
        }
        if let rt = rt?.standardInput { declared["rt.dataset"] = rt.datasetID }
        if let focusKey { declared["focusedDevice"] = focusKey }
        if tab == .rahe1omegaVsDevice || tab == .rahe3omegaVsDevice {
            declared["comparison.view"] = methods.comparisonView.rawValue
            declared["comparison.method"] = (tab == .rahe1omegaVsDevice ? methods.rahe1omegaVsDevice : methods.rahe3omegaVsDevice).rawValue
            declared["comparison.temperatureToleranceK"] = "\(methods.comparisonSettings.temperatureToleranceK)"
            declared["comparison.currentRelativeTolerance"] = "\(methods.comparisonSettings.currentRelativeTolerance)"
            declared["comparison.frequencyRelativeTolerance"] = "\(methods.comparisonSettings.frequencyRelativeTolerance)"
        }
        return declared
    }
}
