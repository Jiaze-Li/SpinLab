import SwiftUI

/// The Plot-Mode choice plus its state adapter. Naming the case *is* declaring the mode,
/// so a workflow cannot mount a Plot section without a valid mode (CS-1, CS-17).
enum WorkbenchControlsPlotAdapter {
    case cartesianXY(CartesianXYControlsModel)
    case dualAxis(DualAxisControlsModel)
    case heatmap(HeatmapControlsModel)

    var mode: WorkbenchPlotMode {
        switch self {
        case .cartesianXY: return .cartesianXY
        case .dualAxis: return .dualAxis
        case .heatmap: return .heatmap
        }
    }

    /// Builds a unified single-axis popover edit session for the double-clicked axis target
    /// across Cartesian XY, DualAxis, and Heatmap (when spatial axes are declared).
    func axisEditSession(for target: PlotAxisHitGeometry.Target) -> WorkbenchAxisEditSession? {
        switch self {
        case .cartesianXY(let model):
            guard target == .xAxis || target == .yAxis else { return nil }
            let role: PlotAxisRole = target == .xAxis ? .x : .y
            let layout = model.activeLayout
            let override = model.axisRangeOverride
            let tickOverrides = model.chartStyleOverrides.wrappedValue
            let label = role == .x
                ? PlotAxisLabelModel(role: .x, rendered: model.renderedXLabel, override: model.xLabelOverride, onCommit: model.onXLabelOverride)
                : PlotAxisLabelModel(role: .y, rendered: model.renderedYLabel, override: model.yLabelOverride, onCommit: model.onYLabelOverride)
            let range: PlotAxisRangeModel = role == .x
                ? PlotAxisRangeModel(
                    role: .x,
                    minDebugName: "xMin",
                    maxDebugName: "xMax",
                    layoutMin: layout?.axisXMin,
                    layoutMax: layout?.axisXMax,
                    overrideMin: override?.xMin,
                    overrideMax: override?.xMax,
                    onCommitMin: { model.onAxisBoundUpdate(.xMin, $0) },
                    onCommitMax: { model.onAxisBoundUpdate(.xMax, $0) },
                    debugLog: { AxisRangeDebug.log($0) }
                )
                : PlotAxisRangeModel(
                    role: .y,
                    minDebugName: "yMin",
                    maxDebugName: "yMax",
                    layoutMin: layout?.axisYMin,
                    layoutMax: layout?.axisYMax,
                    overrideMin: override?.yMin,
                    overrideMax: override?.yMax,
                    onCommitMin: { model.onAxisBoundUpdate(.yMin, $0) },
                    onCommitMax: { model.onAxisBoundUpdate(.yMax, $0) },
                    debugLog: { AxisRangeDebug.log($0) }
                )
            let unit = model.axisUnits.first { $0.role == role }
            let tick: PlotAxisTickModel = role == .x
                ? PlotAxisTickModel(
                    role: .x,
                    count: model.tickOverride?.x ?? tickOverrides["tickTargetX"].flatMap(Int.init) ?? 6,
                    onChange: { model.onTickCountUpdate(.x, PlotTickConfiguration.clamp($0)) }
                )
                : PlotAxisTickModel(
                    role: .y,
                    count: model.tickOverride?.y ?? tickOverrides["tickTargetY"].flatMap(Int.init) ?? 5,
                    onChange: { model.onTickCountUpdate(.y, PlotTickConfiguration.clamp($0)) }
                )
            let hasRangeOverride = role == .x
                ? (override?.xMin != nil || override?.xMax != nil)
                : (override?.yMin != nil || override?.yMax != nil)
            return WorkbenchAxisEditSession(
                role: role,
                sourceResetToken: model.sourceResetToken,
                label: label,
                range: range,
                unit: unit,
                tick: tick,
                hasRangeOverride: hasRangeOverride,
                onResetRange: { model.onResetAxisRange(role == .x ? .x : .y) },
                onLabelCommitted: model.onTransientChange
            )
        case .dualAxis(let model):
            return model.axisEditSession(for: target)
        case .heatmap(let model):
            guard !model.axes.isEmpty, target == .xAxis || target == .yAxis else { return nil }
            let role: PlotAxisRole = target == .xAxis ? .x : .y
            let label = model.axes.labels.first { $0.role == role }
            let range = model.axes.ranges.first { $0.role == role }
            let unit = model.axes.units.first { $0.role == role }
            let tick = model.axes.ticks.first { $0.role == role }
            guard label != nil || range != nil || unit != nil || tick != nil else { return nil }
            let hasRangeOverride = range.map { $0.overrideMin != nil || $0.overrideMax != nil } ?? false
            return WorkbenchAxisEditSession(
                role: role,
                sourceResetToken: model.axes.sourceResetToken,
                label: label,
                range: range,
                unit: unit,
                tick: tick,
                hasRangeOverride: hasRangeOverride,
                onResetRange: model.axes.onResetRanges,
                onLabelCommitted: model.axes.onLabelCommitted
            )
        }
    }
}

/// Everything a workflow contributes to its controls (CS-1): a Common model, a Plot
/// adapter and optional Specific content. Nothing here describes layout.
struct WorkbenchControlsDescriptor {
    var common: WorkbenchCommonControlsModel
    var plot: WorkbenchControlsPlotAdapter
    var specific: WorkbenchSpecificContent = .empty
}

/// The one view that renders a workflow's controls: Common → Plot → Specific (CS-2).
struct WorkbenchControlsSurface: View {
    let descriptor: WorkbenchControlsDescriptor
    /// When true, Common + Plot controls open inside a compact "Plot Style" popover while
    /// Workflow Specific controls remain visible inline. Defaults to false so inline mounts
    /// and contract layout tests keep rendering all three sections directly.
    var plotStyleInPopover: Bool = false

    @State private var isPlotStylePopoverPresented = false

    var body: some View {
        if plotStyleInPopover {
            popoverSurface
        } else {
            inlineSurface
        }
    }

    private var inlineSurface: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: WorkbenchControlMetrics.lineSpacing) {
                WorkbenchCommonControls(model: descriptor.common)
                Divider()
                plotSection(includeAxes: true)
                if !descriptor.specific.isEmpty {
                    Divider()
                    WorkbenchSpecificSection(content: descriptor.specific)
                }
            }
            .padding(.vertical, AppSpacing.xs)
            .coordinateSpace(name: WorkbenchControlMetrics.coordinateSpaceName)
        }
        .accessibilityIdentifier("controls.surface.\(descriptor.plot.mode.rawValue)")
    }

    private var popoverSurface: some View {
        VStack(alignment: .leading, spacing: WorkbenchControlMetrics.lineSpacing) {
            HStack(spacing: AppSpacing.sm) {
                Button {
                    isPlotStylePopoverPresented.toggle()
                } label: {
                    Label("Plot Style", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("controls.plotStyleButton")
                .popover(isPresented: $isPlotStylePopoverPresented, arrowEdge: .trailing) {
                    ScrollView(.vertical) {
                        popoverPlotSection
                            .padding(AppSpacing.lg)
                            .coordinateSpace(name: WorkbenchControlMetrics.coordinateSpaceName)
                    }
                    .frame(minWidth: 460, idealWidth: 520)
                    .accessibilityIdentifier("controls.plotStylePopover")
                }
                Spacer(minLength: AppSpacing.xs)
            }

            if !descriptor.specific.isEmpty {
                GroupBox {
                    WorkbenchSpecificSection(content: descriptor.specific)
                        .padding(.vertical, AppSpacing.xs)
                        .coordinateSpace(name: WorkbenchControlMetrics.coordinateSpaceName)
                }
            }
        }
        .accessibilityIdentifier("controls.surface.\(descriptor.plot.mode.rawValue)")
    }

    @ViewBuilder
    private var popoverPlotSection: some View {
        switch descriptor.plot {
        case .cartesianXY(let model):
            CartesianXYPlotControls(model: model, includeAxes: false) {
                WorkbenchCommonControls(model: descriptor.common)
            }
        case .dualAxis(let model):
            DualAxisPlotControls(model: model, includeAxes: false) {
                WorkbenchCommonControls(model: descriptor.common)
            }
        case .heatmap(let model):
            HeatmapPlotControls(model: model, includeAxes: false) {
                WorkbenchCommonControls(model: descriptor.common)
            }
        }
    }

    @ViewBuilder
    private func plotSection(includeAxes: Bool) -> some View {
        switch descriptor.plot {
        case .cartesianXY(let model): CartesianXYPlotControls(model: model, includeAxes: includeAxes)
        case .dualAxis(let model): DualAxisPlotControls(model: model, includeAxes: includeAxes)
        case .heatmap(let model): HeatmapPlotControls(model: model, includeAxes: includeAxes)
        }
    }
}
