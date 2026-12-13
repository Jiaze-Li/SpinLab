import SwiftUI

/// Series-panel inputs of the Cartesian XY section.
struct CartesianXYSeriesControls {
    var payload: WorkbenchPlotPayload?
    var controlModel: SeriesControlModel?
    var currentOrder: [String]?
    var hiddenKeys: [String]
    var labelOverrides: [String: String]
    var canReorder: Bool
    var onOrderCommit: ([String]) -> Void
    var onVisibilityChange: (String, Bool) -> Void
    var onRenameLabel: (String, String) -> Void
}

/// All state and callbacks the `cartesianXY` Plot section needs (CS-28). Required callbacks
/// are non-optional so a workflow cannot remove a standard control by passing nil (CS-12).
struct CartesianXYControlsModel {
    var capabilities: CartesianXYCapabilities = []
    var pointTags: Binding<Bool> = .constant(false)
    /// The single Gap input.
    var minGapFraction: Binding<Double>
    var showGrid: Binding<Bool>
    var seriesRenderMode: Binding<SeriesRenderMode>
    var globalPlotDefaults: Binding<[String: String]>
    var chartStyleOverrides: Binding<[String: String]>
    var series: CartesianXYSeriesControls
    var xLabelOverride: String
    var yLabelOverride: String
    var renderedXLabel: String
    var renderedYLabel: String
    var sourceResetToken: String
    var onXLabelOverride: (String) -> Void
    var onYLabelOverride: (String) -> Void
    var axisUnits: [PlotAxisUnitModel] = []
    var activeLayout: WorkbenchPlotLayout?
    var axisRangeOverride: AxisRangeOverride?
    var onAxisBoundUpdate: (AxisRangeBound, Double?) -> Void
    var onResetRanges: () -> Void
    var onResetAxisRange: (PlotTickAxis) -> Void = { _ in }
    var tickOverride: PlotTickOverride?
    var onTickCountUpdate: (PlotTickAxis, Int) -> Void
    /// Persisted style change (re-render + snapshot flush).
    var onChange: () -> Void
    /// Session-only change (re-render only).
    var onTransientChange: () -> Void
}

/// The single `cartesianXY` Plot section (CS-11).
struct CartesianXYPlotControls<Canvas: View>: View {
    let model: CartesianXYControlsModel
    var includeAxes: Bool = true
    private let canvas: Canvas
    private let id = "controls.plot"

    init(
        model: CartesianXYControlsModel,
        includeAxes: Bool = true,
        @ViewBuilder canvas: () -> Canvas = { EmptyView() }
    ) {
        self.model = model
        self.includeAxes = includeAxes
        self.canvas = canvas()
    }

    private var resolvedXTickCount: Int {
        model.tickOverride?.x ?? model.chartStyleOverridesValue["tickTargetX"].flatMap(Int.init) ?? 6
    }
    private var resolvedYTickCount: Int {
        model.tickOverride?.y ?? model.chartStyleOverridesValue["tickTargetY"].flatMap(Int.init) ?? 5
    }

    /// Inline mode renders the three logical rows of CS-38c; popover mode (`includeAxes: false`)
    /// separates Appearance, Fonts, Canvas/Display toggles, and Series into clean compact groups.
    var body: some View {
        if includeAxes {
            inlineBody
        } else {
            popoverBody
        }
    }

    private var inlineBody: some View {
        VStack(alignment: .leading, spacing: WorkbenchControlMetrics.lineSpacing) {
            WorkbenchControlFlow(spacing: WorkbenchControlMetrics.planeRowSpacing, justified: true) {
                curveGroup
                PlotAxesControls(model: axesModel, idPrefix: id, parts: .labels)
            }
            if !axesModel.units.isEmpty {
                WorkbenchControlFlow(spacing: WorkbenchControlMetrics.planeRowSpacing, justified: true) {
                    PlotAxesControls(model: axesModel, idPrefix: id, parts: .units)
                }
            }
            WorkbenchControlFlow(spacing: WorkbenchControlMetrics.planeRowSpacing, justified: true) {
                PlotAxesControls(model: axesModel, idPrefix: id, parts: [.ranges, .ticks])
            }
            WorkbenchControlFlow(spacing: WorkbenchControlMetrics.planeRowSpacing, justified: true) {
                PlotTypographyControls(
                    globalPlotDefaults: model.globalPlotDefaults,
                    roles: [.axis, .ticks, .legend, .point],
                    onStyleChange: model.onChange,
                    idPrefix: id
                )
                spacingGroup
                gridGroup
                if model.capabilities.contains(.pointTags) { pointTagsGroup }
            }
            if model.series.payload != nil { seriesGroup }
        }
    }

    private var popoverBody: some View {
        VStack(alignment: .leading, spacing: WorkbenchControlMetrics.lineSpacing) {
            curveGroup
            Divider()
            PlotTypographyControls(
                globalPlotDefaults: model.globalPlotDefaults,
                roles: [.axis, .ticks, .legend, .point],
                onStyleChange: model.onChange,
                idPrefix: id
            )
            Divider()
            WorkbenchControlFlow(spacing: WorkbenchControlMetrics.groupSpacing, lineSpacing: AppSpacing.sm) {
                if Canvas.self != EmptyView.self { canvas }
                gridGroup
                if model.capabilities.contains(.pointTags) { pointTagsGroup }
                spacingGroup
            }
            if model.series.payload != nil {
                Divider()
                seriesGroup
            }
        }
    }

    private var gridGroup: some View {
        WorkbenchControlGroup(id: "\(id).grid") {
            WorkbenchCheckbox(title: "Grid", isOn: model.showGrid)
                .onChange(of: model.showGrid.wrappedValue) { _, _ in model.onChange() }
        }
    }

    private var pointTagsGroup: some View {
        WorkbenchControlGroup(id: "\(id).pointTags") {
            WorkbenchCheckbox(title: "Point Tags", isOn: model.pointTags)
        }
    }

    private var spacingGroup: some View {
        WorkbenchControlGroup(id: "\(id).spacing") {
            WorkbenchPlotSpacingInlineControls(
                gap: model.minGapFraction,
                onGapSubmit: model.onChange
            )
        }
    }

    /// Shared Curve Appearance (CS-38b): Draw · Line · Scatter on one logical row.
    private var curveGroup: some View {
        WorkbenchControlGroup(id: "\(id).curve") {
            WorkbenchControlRow(id: "\(id).curve.row", label: "Draw") {
                WorkbenchControlFlow(spacing: WorkbenchControlMetrics.planeRowSpacing, lineSpacing: AppSpacing.sm, justified: includeAxes) {
                    Picker("", selection: Binding<SeriesRenderMode>(
                        get: { model.seriesRenderMode.wrappedValue },
                        set: { model.seriesRenderMode.wrappedValue = $0; model.onChange() }
                    )) {
                        Text("Line").tag(SeriesRenderMode.line)
                        Text("Scatter").tag(SeriesRenderMode.scatter)
                        Text("Line+Scatter").tag(SeriesRenderMode.lineAndScatter)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: WorkbenchInputWidth.drawMenu)
                    .workbenchControl(.menu)
                    WorkbenchSeriesAppearanceControls(
                        globalPlotDefaults: model.globalPlotDefaults,
                        onStyleChange: model.onChange)
                }
            }
        }
        .workbenchFlowFill(includeAxes, maxGrowth: includeAxes ? WorkbenchControlMetrics.justifyMaxExtraGap * 2 : nil)
    }

    /// Shared Axes configuration for the X / Y roles (CS-38a).
    private var axesModel: PlotAxesModel {
        let override = model.axisRangeOverride
        let layout = model.activeLayout
        return PlotAxesModel(
            sourceResetToken: model.sourceResetToken,
            labels: [
                PlotAxisLabelModel(role: .x, rendered: model.renderedXLabel, override: model.xLabelOverride, onCommit: model.onXLabelOverride),
                PlotAxisLabelModel(role: .y, rendered: model.renderedYLabel, override: model.yLabelOverride, onCommit: model.onYLabelOverride),
            ],
            units: model.axisUnits,
            ranges: [
                PlotAxisRangeModel(
                    role: .x, minDebugName: "xMin", maxDebugName: "xMax",
                    layoutMin: layout?.axisXMin, layoutMax: layout?.axisXMax,
                    overrideMin: override?.xMin, overrideMax: override?.xMax,
                    onCommitMin: { model.onAxisBoundUpdate(.xMin, $0) },
                    onCommitMax: { model.onAxisBoundUpdate(.xMax, $0) },
                    debugLog: { AxisRangeDebug.log($0) }),
                PlotAxisRangeModel(
                    role: .y, minDebugName: "yMin", maxDebugName: "yMax",
                    layoutMin: layout?.axisYMin, layoutMax: layout?.axisYMax,
                    overrideMin: override?.yMin, overrideMax: override?.yMax,
                    onCommitMin: { model.onAxisBoundUpdate(.yMin, $0) },
                    onCommitMax: { model.onAxisBoundUpdate(.yMax, $0) },
                    debugLog: { AxisRangeDebug.log($0) }),
            ],
            hasRangeOverride: override != nil,
            onResetRanges: model.onResetRanges,
            ticks: [
                PlotAxisTickModel(role: .x, count: resolvedXTickCount) { model.onTickCountUpdate(.x, PlotTickConfiguration.clamp($0)) },
                PlotAxisTickModel(role: .y, count: resolvedYTickCount) { model.onTickCountUpdate(.y, PlotTickConfiguration.clamp($0)) },
            ],
            onLabelCommitted: model.onTransientChange)
    }

    private var seriesGroup: some View {
        WorkbenchControlGroup(id: "\(id).series") {
            WorkbenchSeriesOrderPanel(
                seriesControlModel: model.series.controlModel,
                payload: model.series.payload,
                currentSeriesOrder: model.series.currentOrder,
                hiddenSeriesKeys: model.series.hiddenKeys,
                isVisible: true,
                onCommit: { order in
                    model.series.onOrderCommit(order)
                    model.onTransientChange()
                },
                allowsReordering: model.series.canReorder,
                seriesLabelOverrides: model.series.labelOverrides,
                onVisibilityChange: { key, visible in
                    model.series.onVisibilityChange(key, visible)
                    model.onTransientChange()
                },
                onRenameLabel: { key, label in
                    model.series.onRenameLabel(key, label)
                    model.onTransientChange()
                }
            )
        }
    }
}

private extension CartesianXYControlsModel {
    var chartStyleOverridesValue: [String: String] { chartStyleOverrides.wrappedValue }
}
