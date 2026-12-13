import SwiftUI

/// State and callbacks of the `dualAxis` Plot section (CS-28). The section edits display
/// state only; payload construction stays with the workflow adapter.
struct DualAxisControlsModel {
    var displayState: Binding<DualAxisDisplayState>
    var globalPlotDefaults: Binding<[String: String]>
    var chartStyleOverrides: Binding<[String: String]>
    var activeLayout: DualAxisPlotLayout?
    var sourceResetToken: String
    var renderedXLabel: String
    var renderedLeftYLabel: String
    var renderedRightYLabel: String
    var axisUnits: [PlotAxisUnitModel] = []
    /// Persisted change (title template, tick counts, typography).
    var onDisplayStateChange: () -> Void
    /// Session-only change (ranges, labels, series style, axis colors).
    var onTransientChange: () -> Void
    var onResetRanges: () -> Void

    /// Builds a single-axis edit session for the double-click popover (reusing the same
    /// label/range/unit/tick semantics as `DualAxisPlotControls`).
    func axisEditSession(for target: PlotAxisHitGeometry.Target) -> WorkbenchAxisEditSession? {
        let state = displayState.wrappedValue
        let layout = activeLayout
        let override = state.axisRangeOverride
        let overrides = chartStyleOverrides.wrappedValue
        let sharedY = overrides["tickTargetY"].flatMap(Int.init) ?? 5

        func tickCount(_ key: String, fallback: Int) -> Int {
            overrides[key].flatMap(Int.init) ?? fallback
        }

        func updateTick(_ key: String, _ value: Int) {
            let clamped = max(PlotTickConfiguration.validRange.lowerBound, min(PlotTickConfiguration.validRange.upperBound, value))
            guard chartStyleOverrides.wrappedValue[key] != "\(clamped)" else { return }
            chartStyleOverrides.wrappedValue[key] = "\(clamped)"
            onDisplayStateChange()
        }

        func updateRange(_ bound: DualAxisAxisRangeBound, _ value: Double?) {
            let next = dualAxisRangeOverrideByUpdating(
                displayState.wrappedValue.axisRangeOverride,
                bound: bound,
                value: value,
                layout: activeLayout
            )
            guard next != displayState.wrappedValue.axisRangeOverride else { return }
            displayState.wrappedValue.axisRangeOverride = next
            onTransientChange()
        }

        func resetAxis(_ axis: DualAxisAxis) {
            let next = dualAxisRangeOverrideByResetting(displayState.wrappedValue.axisRangeOverride, axis: axis)
            guard next != displayState.wrappedValue.axisRangeOverride else { return }
            displayState.wrappedValue.axisRangeOverride = next
            onTransientChange()
        }

        func labelModel(
            _ role: PlotAxisRole,
            rendered: String,
            current: String,
            key path: WritableKeyPath<DualAxisDisplayState, String>
        ) -> PlotAxisLabelModel {
            PlotAxisLabelModel(role: role, rendered: rendered, override: current) { value in
                guard displayState.wrappedValue[keyPath: path] != value else { return }
                displayState.wrappedValue[keyPath: path] = value
                onTransientChange()
            }
        }

        switch target {
        case .xAxis:
            return WorkbenchAxisEditSession(
                role: .x,
                sourceResetToken: sourceResetToken,
                label: labelModel(.x, rendered: renderedXLabel, current: state.xLabelOverride, key: \.xLabelOverride),
                range: PlotAxisRangeModel(
                    role: .x, minDebugName: "dualAxisXMin", maxDebugName: "dualAxisXMax",
                    layoutMin: layout?.axisXMin, layoutMax: layout?.axisXMax,
                    overrideMin: override?.xMin, overrideMax: override?.xMax,
                    onCommitMin: { updateRange(.xMin, $0) }, onCommitMax: { updateRange(.xMax, $0) }
                ),
                unit: axisUnits.first { $0.role == .x },
                tick: PlotAxisTickModel(role: .x, count: tickCount("tickTargetX", fallback: 6)) { updateTick("tickTargetX", $0) },
                hasRangeOverride: override?.xMin != nil || override?.xMax != nil,
                onResetRange: { resetAxis(.x) }
            )
        case .leftYAxis:
            return WorkbenchAxisEditSession(
                role: .leftY,
                sourceResetToken: sourceResetToken,
                label: labelModel(.leftY, rendered: renderedLeftYLabel, current: state.leftYLabelOverride, key: \.leftYLabelOverride),
                range: PlotAxisRangeModel(
                    role: .leftY, minDebugName: "dualAxisLeftYMin", maxDebugName: "dualAxisLeftYMax",
                    layoutMin: layout?.axisLeftYMin, layoutMax: layout?.axisLeftYMax,
                    overrideMin: override?.leftYMin, overrideMax: override?.leftYMax,
                    onCommitMin: { updateRange(.leftYMin, $0) }, onCommitMax: { updateRange(.leftYMax, $0) }
                ),
                unit: axisUnits.first { $0.role == .leftY },
                tick: PlotAxisTickModel(role: .leftY, count: tickCount("tickTargetLeftY", fallback: sharedY)) { updateTick("tickTargetLeftY", $0) },
                hasRangeOverride: override?.leftYMin != nil || override?.leftYMax != nil,
                onResetRange: { resetAxis(.leftY) }
            )
        case .rightYAxis:
            return WorkbenchAxisEditSession(
                role: .rightY,
                sourceResetToken: sourceResetToken,
                label: labelModel(.rightY, rendered: renderedRightYLabel, current: state.rightYLabelOverride, key: \.rightYLabelOverride),
                range: PlotAxisRangeModel(
                    role: .rightY, minDebugName: "dualAxisRightYMin", maxDebugName: "dualAxisRightYMax",
                    layoutMin: layout?.axisRightYMin, layoutMax: layout?.axisRightYMax,
                    overrideMin: override?.rightYMin, overrideMax: override?.rightYMax,
                    onCommitMin: { updateRange(.rightYMin, $0) }, onCommitMax: { updateRange(.rightYMax, $0) }
                ),
                unit: axisUnits.first { $0.role == .rightY },
                tick: PlotAxisTickModel(role: .rightY, count: tickCount("tickTargetRightY", fallback: sharedY)) { updateTick("tickTargetRightY", $0) },
                hasRangeOverride: override?.rightYMin != nil || override?.rightYMax != nil,
                onResetRange: { resetAxis(.rightY) }
            )
        case .yAxis:
            return nil
        }
    }
}

private enum DualAxisPresets {
    static let lineWidth: [Double] = [1, 1.5, 2, 2.5, 3, 4, 5]
    static let pointRadius: [Double] = [1.5, 2, 2.5, 3, 4, 5, 6]
}

/// The single `dualAxis` Plot section (CS-11).
struct DualAxisPlotControls<Canvas: View>: View {
    let model: DualAxisControlsModel
    var includeAxes: Bool = true
    private let canvas: Canvas
    private let id = "controls.plot"

    init(
        model: DualAxisControlsModel,
        includeAxes: Bool = true,
        @ViewBuilder canvas: () -> Canvas = { EmptyView() }
    ) {
        self.model = model
        self.includeAxes = includeAxes
        self.canvas = canvas()
    }

    private var state: DualAxisDisplayState { model.displayState.wrappedValue }

    var body: some View {
        if includeAxes {
            inlineBody
        } else {
            popoverBody
        }
    }

    private var inlineBody: some View {
        WorkbenchControlFlow(justified: true) {
            PlotAxesControls(model: axesModel, idPrefix: id)
            axisColorsGroup
            PlotTypographyControls(
                globalPlotDefaults: model.globalPlotDefaults,
                roles: [.axis, .ticks, .legend],
                onStyleChange: model.onDisplayStateChange,
                idPrefix: id
            )
            seriesGroup.workbenchFlowFill()
        }
    }

    private var popoverBody: some View {
        VStack(alignment: .leading, spacing: WorkbenchControlMetrics.lineSpacing) {
            axisColorsGroup
            seriesGroup
            Divider()
            PlotTypographyControls(
                globalPlotDefaults: model.globalPlotDefaults,
                roles: [.axis, .ticks, .legend],
                onStyleChange: model.onDisplayStateChange,
                idPrefix: id
            )
            if Canvas.self != EmptyView.self {
                Divider()
                canvas
            }
        }
    }

    // MARK: Shared Axes (X, L-Y, R-Y)

    private var axesModel: PlotAxesModel {
        let layout = model.activeLayout
        let override = state.axisRangeOverride
        return PlotAxesModel(
            sourceResetToken: model.sourceResetToken,
            labels: [
                labelModel(.x, rendered: model.renderedXLabel, current: state.xLabelOverride, key: \.xLabelOverride),
                labelModel(.leftY, rendered: model.renderedLeftYLabel, current: state.leftYLabelOverride, key: \.leftYLabelOverride),
                labelModel(.rightY, rendered: model.renderedRightYLabel, current: state.rightYLabelOverride, key: \.rightYLabelOverride),
            ],
            units: model.axisUnits,
            ranges: [
                rangeModel(.x, "dualAxisXMin", "dualAxisXMax", .xMin, .xMax,
                           layout?.axisXMin, layout?.axisXMax, override?.xMin, override?.xMax),
                rangeModel(.leftY, "dualAxisLeftYMin", "dualAxisLeftYMax", .leftYMin, .leftYMax,
                           layout?.axisLeftYMin, layout?.axisLeftYMax, override?.leftYMin, override?.leftYMax),
                rangeModel(.rightY, "dualAxisRightYMin", "dualAxisRightYMax", .rightYMin, .rightYMax,
                           layout?.axisRightYMin, layout?.axisRightYMax, override?.rightYMin, override?.rightYMax),
            ],
            hasRangeOverride: override != nil,
            onResetRanges: model.onResetRanges,
            ticks: [
                PlotAxisTickModel(role: .x, count: tickCount("tickTargetX", fallback: 6)) { updateTick("tickTargetX", $0) },
                PlotAxisTickModel(role: .leftY, count: tickCount("tickTargetLeftY", fallback: sharedY)) { updateTick("tickTargetLeftY", $0) },
                PlotAxisTickModel(role: .rightY, count: tickCount("tickTargetRightY", fallback: sharedY)) { updateTick("tickTargetRightY", $0) },
            ])
    }

    private func labelModel(
        _ role: PlotAxisRole, rendered: String, current: String,
        key path: WritableKeyPath<DualAxisDisplayState, String>
    ) -> PlotAxisLabelModel {
        PlotAxisLabelModel(role: role, rendered: rendered, override: current) { value in
            guard model.displayState.wrappedValue[keyPath: path] != value else { return }
            model.displayState.wrappedValue[keyPath: path] = value
            model.onTransientChange()
        }
    }

    private func rangeModel(
        _ role: PlotAxisRole, _ minName: String, _ maxName: String,
        _ lower: DualAxisAxisRangeBound, _ upper: DualAxisAxisRangeBound,
        _ layoutMin: Double?, _ layoutMax: Double?, _ overrideMin: Double?, _ overrideMax: Double?
    ) -> PlotAxisRangeModel {
        PlotAxisRangeModel(
            role: role, minDebugName: minName, maxDebugName: maxName,
            layoutMin: layoutMin, layoutMax: layoutMax, overrideMin: overrideMin, overrideMax: overrideMax,
            onCommitMin: { updateRange(lower, $0) }, onCommitMax: { updateRange(upper, $0) })
    }

    private func updateRange(_ bound: DualAxisAxisRangeBound, _ value: Double?) {
        let next = dualAxisRangeOverrideByUpdating(state.axisRangeOverride, bound: bound, value: value, layout: model.activeLayout)
        guard next != state.axisRangeOverride else { return }
        model.displayState.wrappedValue.axisRangeOverride = next
        model.onTransientChange()
    }

    // MARK: Axis colour policy (Plot-Specific)

    private var overrides: [String: String] { model.chartStyleOverrides.wrappedValue }
    private var sharedY: Int { overrides["tickTargetY"].flatMap(Int.init) ?? 5 }

    private func tickCount(_ key: String, fallback: Int) -> Int {
        overrides[key].flatMap(Int.init) ?? fallback
    }

    private var axisColorsGroup: some View {
        WorkbenchControlGroup(id: "\(id).axisColors") {
            WorkbenchControlRow(id: "\(id).axisColors.row", label: "Axis colors") {
                Picker("", selection: Binding(
                    get: { state.axisColorPolicy },
                    set: { model.displayState.wrappedValue.axisColorPolicy = $0; model.onTransientChange() }
                )) {
                    Text("Template paired").tag(DualAxisAxisColorPolicy.templatePaired)
                    Text("Monochrome").tag(DualAxisAxisColorPolicy.monochrome)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(minWidth: 120, idealWidth: 140, maxWidth: 156, alignment: .leading)
                .workbenchControl(.menu)
            }
        }
    }

    private func updateTick(_ key: String, _ value: Int) {
        let clamped = max(PlotTickConfiguration.validRange.lowerBound, min(PlotTickConfiguration.validRange.upperBound, value))
        guard model.chartStyleOverrides.wrappedValue[key] != "\(clamped)" else { return }
        model.chartStyleOverrides.wrappedValue[key] = "\(clamped)"
        model.onDisplayStateChange()
    }

    // MARK: Left / Right series appearance

    private var styleDefaults: WorkbenchChartStyle {
        WorkbenchChartStyle.from(styleParams: model.globalPlotDefaults.wrappedValue.merging(overrides) { _, new in new })
    }

    private var seriesGroup: some View {
        WorkbenchControlGroup(id: "\(id).seriesAppearance") {
            // Left and Right are structurally identical rows: shared column edges (Repeated-row alignment).
            WorkbenchAlignedRows(columns: 5) {
                seriesCells("left", "Left", \.leftSeriesStyle)
                seriesCells("right", "Right", \.rightSeriesStyle)
            }
        }
    }

    @ViewBuilder
    private func seriesCells(_ key: String, _ label: String, _ path: WritableKeyPath<DualAxisDisplayState, DualAxisSeriesVisualStyle>) -> some View {
        let rowID = "\(id).seriesAppearance.\(key)"
        Text(label)
            .workbenchTextRole(.label, id: rowID)
            .fixedSize()
            .workbenchProbed("\(rowID).label")
        menu("Line", state[keyPath: path].linePattern, [("Solid", DualAxisLinePattern.solid), ("Dashed", .dashed)], row: (rowID, label)) {
            model.displayState.wrappedValue[keyPath: path].linePattern = $0; model.onTransientChange()
        }
        preset("W", DualAxisPresets.lineWidth, state[keyPath: path].lineWidth, styleDefaults.lineWidth ?? 2, row: (rowID, label)) {
            model.displayState.wrappedValue[keyPath: path].lineWidth = $0; model.onTransientChange()
        }
        menu("Marker", state[keyPath: path].markerShape, [("Circle", DualAxisMarkerShape.circle), ("Square", .square)], row: (rowID, label)) {
            model.displayState.wrappedValue[keyPath: path].markerShape = $0; model.onTransientChange()
        }
        preset("Size", DualAxisPresets.pointRadius, state[keyPath: path].pointRadius, styleDefaults.pointRadius ?? 2.5, row: (rowID, label)) {
            model.displayState.wrappedValue[keyPath: path].pointRadius = $0; model.onTransientChange()
        }
        menu("Fill", state[keyPath: path].markerFill, [("Filled", DualAxisMarkerFill.filled), ("Open", .open)], row: (rowID, label)) {
            model.displayState.wrappedValue[keyPath: path].markerFill = $0; model.onTransientChange()
        }
    }

    private func menu<V: Hashable>(_ label: String, _ current: V, _ options: [(String, V)], row: (id: String, label: String), set: @escaping (V) -> Void) -> some View {
        PlotLabeledMenu(
            label: label, selection: Binding(get: { current }, set: set),
            options: options.map { .init(label: $0.0, value: $0.1) },
            width: (WorkbenchInputWidth.seriesChoiceMenu - 8, WorkbenchInputWidth.seriesChoiceMenu, WorkbenchInputWidth.seriesChoiceMenu),
            probeID: "\(row.id).\(label.lowercased())", accessibilityContext: row.label)
    }

    private func preset(_ label: String, _ presets: [Double], _ current: Double?, _ defaultValue: Double, row: (id: String, label: String), commit: @escaping (Double?) -> Void) -> some View {
        func nearest(_ v: Double) -> Double { presets.min(by: { abs($0 - v) < abs($1 - v) }) ?? v }
        return PlotLabeledMenu(
            label: label,
            selection: Binding<Double>(
                get: { nearest(current ?? defaultValue) },
                set: { commit($0 == nearest(defaultValue) ? nil : $0) }),
            options: presets.map { .init(label: $0.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", $0) : String(format: "%.1f", $0), value: $0) },
            width: (WorkbenchInputWidth.compact, WorkbenchInputWidth.seriesPresetMenu, WorkbenchInputWidth.seriesPresetMenu),
            probeID: "\(row.id).\(label.lowercased())", accessibilityContext: row.label)
    }
}
