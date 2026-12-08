import SwiftUI

/// Draws the fields of one `GrowthFormDefinition` (Tag Dictionary + Growth Type configuration). New Sample,
/// Add Layer and Edit all use it, so no screen keeps its own PLD field list. Values are kept as the raw
/// text the user typed; `GrowthFormDefinition.rawFields` hands them to the shared commit boundary.
struct GrowthFormFieldsView: View {
    let definition: GrowthFormDefinition
    @Binding var inputs: [String: String]
    var idPrefix: String = "GrowthForm"

    private static let pairsPerLine = 3
    private static let controlColumnWidth: CGFloat = 120

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: AppSpacing.lg, verticalSpacing: AppSpacing.md) {
            ForEach(Array(stride(from: 0, to: definition.fields.count, by: Self.pairsPerLine)), id: \.self) { start in
                GridRow {
                    ForEach(0..<Self.pairsPerLine, id: \.self) { offset in
                        let index = start + offset
                        if index < definition.fields.count {
                            let field = definition.fields[index]
                            Text(field.isRequired ? "\(field.displayLabel) *" : field.displayLabel)
                                .font(WorkbenchUIStyle.controlLabelFont)
                                .gridColumnAlignment(.leading)
                                .padding(.leading, offset == 0 ? 0 : AppSpacing.lg)
                            control(for: field)
                        } else {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        }
                    }
                }
            }
        }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { inputs[key] ?? "" }, set: { inputs[key] = $0 })
    }

    @ViewBuilder
    private func control(for field: GrowthFormField) -> some View {
        let id = "\(idPrefix).\(field.tagID)"
        switch field.kind {
        case .date:
            GrowthDateField(text: binding(field.tagID))
                .accessibilityIdentifier(id)
        case .boolean:
            Picker("", selection: binding(field.tagID)) {
                Text("Unknown").tag("")
                Text("Yes").tag("yes")
                Text("No").tag("no")
            }
            .labelsHidden().fixedSize()
            .frame(minWidth: Self.controlColumnWidth, alignment: .leading)
            .accessibilityIdentifier(id)
        case .text where !field.options.isEmpty:
            let current = inputs[field.tagID] ?? ""
            Picker("", selection: binding(field.tagID)) {
                Text("None").tag("")
                // A stored value that is no longer an option stays visible and selectable.
                if !current.isEmpty && !field.options.contains(current) { Text(current).tag(current) }
                ForEach(field.options, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden().fixedSize()
            .frame(minWidth: Self.controlColumnWidth, alignment: .leading)
            .accessibilityIdentifier(id)
        case .text, .double, .integer:
            TextField(field.defaultText.map { "Default \($0)" } ?? "", text: binding(field.tagID))
                .textFieldStyle(.roundedBorder)
                .frame(width: Self.controlColumnWidth)
                .accessibilityIdentifier(id)
        }
    }
}

/// A date that may be left unknown: "yyyy-MM-dd" text, empty means not given (never a made-up date).
struct GrowthDateField: View {
    @Binding var text: String

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Toggle("", isOn: Binding(
                get: { !text.isEmpty },
                set: { text = $0 ? Self.formatter.string(from: Date()) : "" }))
                .labelsHidden().toggleStyle(.checkbox)
            if !text.isEmpty {
                DatePicker("", selection: Binding(
                    get: { Self.formatter.date(from: text) ?? Date() },
                    set: { text = Self.formatter.string(from: $0) }), displayedComponents: .date)
                    .labelsHidden().fixedSize()
            } else {
                Text("Unknown").font(WorkbenchUIStyle.controlHintFont)
            }
        }
    }
}
