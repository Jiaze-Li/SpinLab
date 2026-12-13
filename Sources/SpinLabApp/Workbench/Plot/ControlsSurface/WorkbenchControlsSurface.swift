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

    /// Builds an inline popover edit session for the double-clicked axis target when the
    /// active Plot Mode exposes editable range or unit controls for that axis.
    func axisEditSession(for target: WorkbenchPlotLayout.AxisHitTarget) -> WorkbenchAxisEditSession? {
        switch self {
        case .cartesianXY(let model):
            let role: PlotAxisRole = target == .xAxis ? .x : .y
            let layout = model.activeLayout
            let override = model.axisRangeOverride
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
            return WorkbenchAxisEditSession(
                role: role,
                sourceResetToken: model.sourceResetToken,
                range: range,
                unit: unit,
                hasRangeOverride: override != nil,
                onResetRanges: model.onResetRanges
            )
        case .dualAxis, .heatmap:
            return nil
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
                plotSection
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
                        VStack(alignment: .leading, spacing: WorkbenchControlMetrics.lineSpacing) {
                            WorkbenchCommonControls(model: descriptor.common)
                            Divider()
                            plotSection
                        }
                        .padding(AppSpacing.lg)
                        .coordinateSpace(name: WorkbenchControlMetrics.coordinateSpaceName)
                    }
                    .frame(minWidth: 420, idealWidth: 520)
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
    private var plotSection: some View {
        switch descriptor.plot {
        case .cartesianXY(let model): CartesianXYPlotControls(model: model)
        case .dualAxis(let model): DualAxisPlotControls(model: model)
        case .heatmap(let model): HeatmapPlotControls(model: model)
        }
    }
}
