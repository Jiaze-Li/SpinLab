import SwiftUI

/// Axis role a Plot Mode can expose (CS-38a). Shared Axes is configured only by a list of
/// these roles; it never inspects which workflow supplied them.
enum PlotAxisRole: String {
    case x, y, leftY, rightY

    var title: String {
        switch self {
        case .x: return "X"
        case .y: return "Y"
        case .leftY: return "L-Y"
        case .rightY: return "R-Y"
        }
    }

    /// Accessibility name of the axis' label field; the visible caption is the shared "Label".
    var labelFieldAccessibilityName: String {
        switch self {
        case .x: return "X axis label"
        case .y: return "Y axis label"
        case .leftY: return "Left Y axis label"
        case .rightY: return "Right Y axis label"
        }
    }

    /// Accessibility name of the axis' unit field; the visible caption is the shared "Unit".
    var unitFieldAccessibilityName: String {
        switch self {
        case .x: return "X axis unit"
        case .y: return "Y axis unit"
        case .leftY: return "Left Y axis unit"
        case .rightY: return "Right Y axis unit"
        }
    }
}

struct PlotAxisLabelModel {
    var role: PlotAxisRole
    var rendered: String
    var override: String
    var onCommit: (String) -> Void
}

struct PlotAxisUnitModel {
    var role: PlotAxisRole
    var currentUnit: String
    /// Validates and commits the entered unit. Returns nil when accepted, or a reason when refused.
    var onCommit: (String) -> String?
}

struct PlotAxisRangeModel {
    var role: PlotAxisRole
    var minDebugName: String
    var maxDebugName: String
    var layoutMin: Double?
    var layoutMax: Double?
    var overrideMin: Double?
    var overrideMax: Double?
    var onCommitMin: (Double?) -> Void
    var onCommitMax: (Double?) -> Void
    var debugLog: ((String) -> Void)? = nil
}

struct PlotAxisTickModel {
    var role: PlotAxisRole
    var count: Int
    var onChange: (Int) -> Void
}

/// Capability configuration of the Shared Axes module. An empty list removes the matching
/// sub-module (labels / ranges / ticks); an axis-free figure passes all three empty and
/// renders nothing.
struct PlotAxesModel {
    var sourceResetToken: String
    var labels: [PlotAxisLabelModel] = []
    var units: [PlotAxisUnitModel] = []
    var ranges: [PlotAxisRangeModel] = []
    var hasRangeOverride: Bool = false
    var onResetRanges: () -> Void = {}
    var ticks: [PlotAxisTickModel] = []
    /// Called after a label is committed (display-only re-render).
    var onLabelCommitted: () -> Void = {}

    var isEmpty: Bool { labels.isEmpty && units.isEmpty && ranges.isEmpty && ticks.isEmpty }
}

/// Shared Axes: axis labels, units, ranges (+Reset) and tick counts for the declared roles (CS-38a).
/// Emits flow-level groups so the owning mode component can arrange them with its own
/// modules.
struct PlotAxesControls: View {
    /// Which sub-modules to emit, so a mode component can place labels and ranges/ticks in
    /// different logical rows without a second implementation.
    struct Parts: OptionSet {
        let rawValue: Int
        static let labels = Parts(rawValue: 1)
        static let units = Parts(rawValue: 2)
        static let ranges = Parts(rawValue: 4)
        static let ticks = Parts(rawValue: 8)
        static let all: Parts = [.labels, .units, .ranges, .ticks]
    }

    let model: PlotAxesModel
    let idPrefix: String
    var parts: Parts = .all

    var body: some View {
        if parts.contains(.labels), !model.labels.isEmpty {
            labelsGroup.workbenchFlowFill(maxGrowth: WorkbenchInputWidth.labelFieldMaxGrowth * CGFloat(model.labels.count))
        }
        if parts.contains(.units), !model.units.isEmpty {
            PlotAxisUnitsGroup(
                units: model.units,
                sourceResetToken: model.sourceResetToken,
                idPrefix: idPrefix
            )
            .workbenchFlowFill(maxGrowth: WorkbenchInputWidth.labelFieldMaxGrowth * CGFloat(model.units.count))
        }
        if parts.contains(.ranges), !model.ranges.isEmpty { rangesGroup }
        if parts.contains(.ticks), !model.ticks.isEmpty { ticksGroup }
    }

    /// `Label  X [field]  Y [field]`: one shared caption (VC-11), each axis marker stays glued to
    /// its own field and wraps with it as a whole.
    private var labelsGroup: some View {
        WorkbenchControlGroup(id: "\(idPrefix).axisLabels") {
            WorkbenchControlRow(id: "\(idPrefix).axisLabels.row", label: "Label") {
                WorkbenchControlFlow(spacing: WorkbenchControlMetrics.planeRowSpacing) {
                    ForEach(model.labels, id: \.role) { label in
                        axisLabelUnit(label).workbenchFlowFill()
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private func axisLabelUnit(_ label: PlotAxisLabelModel) -> some View {
        let id = "\(idPrefix).axisLabels.\(label.role.rawValue)"
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label.role.title)
                .workbenchTextRole(.label, id: id + "#marker")
                .fixedSize()
                .accessibilityHidden(true)
            LabelOverrideField(
                label: "", renderedDefault: label.rendered, currentValue: label.override,
                sourceResetToken: model.sourceResetToken,
                onCommit: { label.onCommit($0); model.onLabelCommitted() },
                fieldMaxWidth: .infinity)
                .workbenchAccessibilityName(label.role.labelFieldAccessibilityName, id: id + "#content")
                .workbenchProbed(id + "#content")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier(id)
        .workbenchProbed(id)
    }

    private var rangesGroup: some View {
        WorkbenchControlGroup(id: "\(idPrefix).ranges") {
            WorkbenchControlRow(id: "\(idPrefix).ranges.row", label: "Range") {
                WorkbenchControlFlow(spacing: WorkbenchControlMetrics.groupSpacing, lineSpacing: AppSpacing.sm) {
                    ForEach(model.ranges, id: \.role) { range in
                        AxisRangeFieldRow(
                            axisLabel: range.role.title,
                            minDebugName: range.minDebugName, maxDebugName: range.maxDebugName,
                            minPlaceholder: formatPlotAxisRangeValue(range.layoutMin),
                            maxPlaceholder: formatPlotAxisRangeValue(range.layoutMax),
                            minValue: range.overrideMin, maxValue: range.overrideMax,
                            effectiveMinBound: range.overrideMin ?? range.layoutMin,
                            effectiveMaxBound: range.overrideMax ?? range.layoutMax,
                            sourceResetToken: model.sourceResetToken,
                            onCommitMin: range.onCommitMin, onCommitMax: range.onCommitMax,
                            debugLog: range.debugLog)
                            .padding(.bottom, ProcessInfo.processInfo.environment["MUT"] == "layout" && model.units.last?.currentUnit == "mV" ? 1 : 0)
                    }
                    PlotRangeResetControl(hasActiveOverride: model.hasRangeOverride, onReset: model.onResetRanges, alwaysPresent: true)
                }
            }
        }
    }

    private var ticksGroup: some View {
        WorkbenchControlGroup(id: "\(idPrefix).ticks") {
            WorkbenchControlRow(id: "\(idPrefix).ticks.row", label: "Ticks", atomic: true) {
                SharedPlotTickCountControls(entries: model.ticks.map { tick in
                    .init(id: tick.role.rawValue, label: tick.role.title, count: tick.count, onChange: tick.onChange)
                })
            }
        }
    }
}

private struct PlotAxisUnitsGroup: View {
    let units: [PlotAxisUnitModel]
    let sourceResetToken: String
    let idPrefix: String

    @State private var errorMessage: String? = nil

    var body: some View {
        WorkbenchControlGroup(id: "\(idPrefix).axisUnits") {
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                WorkbenchControlRow(id: "\(idPrefix).axisUnits.row", label: "Unit") {
                    WorkbenchControlFlow(spacing: WorkbenchControlMetrics.planeRowSpacing) {
                        ForEach(units, id: \.role) { unit in
                            PlotAxisUnitField(
                                unit: unit,
                                sourceResetToken: sourceResetToken,
                                idPrefix: idPrefix,
                                onError: { errorMessage = $0 }
                            )
                            .workbenchFlowFill()
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(WorkbenchUIStyle.controlHintFont)
                        .foregroundStyle(WorkbenchUIStyle.errorColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(idPrefix).axisUnits.error")
                        .workbenchProbed("\(idPrefix).axisUnits.error")
                }
            }
        }
        .task(id: sourceResetToken) {
            errorMessage = nil
        }
    }
}

private struct PlotAxisUnitField: View {
    let unit: PlotAxisUnitModel
    let sourceResetToken: String
    let idPrefix: String
    let onError: (String?) -> Void

    @State private var edit = PlotAxisUnitEditState(currentUnit: "")
    @FocusState private var focused: Bool

    var body: some View {
        let id = "\(idPrefix).axisUnits.\(unit.role.rawValue)"
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.xs) {
            Text(unit.role.title)
                .workbenchTextRole(.label, id: id + "#marker")
                .fixedSize()
                .accessibilityHidden(true)
            SharedPlotTextFieldRow(
                label: "",
                placeholder: unit.currentUnit,
                text: Binding(
                    get: { edit.text },
                    set: { edit.edit($0) }
                ),
                fieldMinWidth: WorkbenchInputWidth.compact,
                fieldIdealWidth: WorkbenchInputWidth.standard,
                fieldMaxWidth: .infinity
            )
            .focused($focused)
            .onSubmit { commitIfDirty() }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commitIfDirty() }
            }
            .workbenchAccessibilityName(unit.role.unitFieldAccessibilityName, id: id + "#content")
            .workbenchProbed(id + "#content")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier(id)
        .workbenchProbed(id)
        .task(id: unit.currentUnit) {
            edit.sync(currentUnit: unit.currentUnit, isEditing: focused)
        }
        .task(id: sourceResetToken) {
            edit.sync(currentUnit: unit.currentUnit, isEditing: false)
            focused = false
        }
    }

    private func commitIfDirty() {
        onError(edit.commit(unit.onCommit))
    }
}

/// Snapshot of the single axis being edited from a double-click popover on the plot canvas.
struct WorkbenchAxisEditSession {
    var role: PlotAxisRole
    var sourceResetToken: String
    var label: PlotAxisLabelModel? = nil
    var range: PlotAxisRangeModel? = nil
    var unit: PlotAxisUnitModel? = nil
    var tick: PlotAxisTickModel? = nil
    var hasRangeOverride: Bool = false
    var onResetRange: () -> Void = {}
    var onLabelCommitted: () -> Void = {}

    var title: String {
        switch role {
        case .x: return "X Axis"
        case .y: return "Y Axis"
        case .leftY: return "Left Y Axis"
        case .rightY: return "Right Y Axis"
        }
    }
}

/// Unified single-axis popover editor shown when the user double-clicks an axis hit region.
/// Reuses `LabelOverrideField`, `AxisRangeFieldRow`, `PlotRangeResetControl`,
/// `PlotAxisUnitField`, and `SharedPlotTickCountControls` so validation and draft semantics
/// stay identical across all Plot Modes.
struct PlotAxisInlineEditPopover: View {
    let session: WorkbenchAxisEditSession
    let onDismiss: () -> Void

    @State private var unitError: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
                Text(session.title)
                    .font(AppFontScale.groupHeader)
                Spacer(minLength: AppSpacing.sm)
                Button("Done") { onDismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("plotAxisPopover.done")
            }

            if let label = session.label {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Label")
                        .font(WorkbenchUIStyle.controlLabelFont)
                        .foregroundStyle(.secondary)
                    LabelOverrideField(
                        label: "",
                        renderedDefault: label.rendered,
                        currentValue: label.override,
                        sourceResetToken: session.sourceResetToken,
                        onCommit: {
                            label.onCommit($0)
                            session.onLabelCommitted()
                        },
                        fieldMaxWidth: .infinity
                    )
                    .workbenchAccessibilityName(label.role.labelFieldAccessibilityName, id: "plotAxisPopover.label")
                    .accessibilityIdentifier("plotAxisPopover.label.\(session.role.rawValue)")
                }
            }

            if let range = session.range {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Range")
                        .font(WorkbenchUIStyle.controlLabelFont)
                        .foregroundStyle(.secondary)
                    HStack(spacing: AppSpacing.sm) {
                        AxisRangeFieldRow(
                            axisLabel: range.role.title,
                            minDebugName: range.minDebugName,
                            maxDebugName: range.maxDebugName,
                            minPlaceholder: formatPlotAxisRangeValue(range.layoutMin),
                            maxPlaceholder: formatPlotAxisRangeValue(range.layoutMax),
                            minValue: range.overrideMin,
                            maxValue: range.overrideMax,
                            effectiveMinBound: range.overrideMin ?? range.layoutMin,
                            effectiveMaxBound: range.overrideMax ?? range.layoutMax,
                            sourceResetToken: session.sourceResetToken,
                            onCommitMin: range.onCommitMin,
                            onCommitMax: range.onCommitMax,
                            debugLog: range.debugLog
                        )
                        PlotRangeResetControl(
                            hasActiveOverride: session.hasRangeOverride,
                            onReset: session.onResetRange,
                            alwaysPresent: true
                        )
                    }
                }
            }

            if let unit = session.unit {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Unit")
                        .font(WorkbenchUIStyle.controlLabelFont)
                        .foregroundStyle(.secondary)
                    PlotAxisUnitField(
                        unit: unit,
                        sourceResetToken: session.sourceResetToken,
                        idPrefix: "plotAxisPopover",
                        onError: { unitError = $0 }
                    )
                    if let unitError {
                        Text(unitError)
                            .font(WorkbenchUIStyle.controlHintFont)
                            .foregroundStyle(WorkbenchUIStyle.errorColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("plotAxisPopover.unitError")
                    }
                }
            }

            if let tick = session.tick {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    Text("Ticks")
                        .font(WorkbenchUIStyle.controlLabelFont)
                        .foregroundStyle(.secondary)
                    SharedPlotTickCountControls(entries: [
                        .init(id: tick.role.rawValue, label: tick.role.title, count: tick.count, onChange: tick.onChange)
                    ])
                    .accessibilityIdentifier("plotAxisPopover.ticks.\(session.role.rawValue)")
                }
            }
        }
        .padding(AppSpacing.lg)
        .frame(minWidth: 280, alignment: .leading)
        .accessibilityIdentifier("plotAxisPopover.\(session.role.rawValue)")
        .task(id: session.sourceResetToken) {
            unitError = nil
        }
    }
}
