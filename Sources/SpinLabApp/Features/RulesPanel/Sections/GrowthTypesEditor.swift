import SwiftUI

/// Growth Type configuration of the Rules Book (version 2 files). It only *references* Tag IDs from the
/// Tag Dictionary: which Tags a type uses, their order, which are required, confirmed defaults, and the
/// user's extra header aliases. It can never define or change a Tag's meaning or unit.
struct GrowthTypesEditor: View {
    var increment: GrowthRulesIncrement
    var saveErrors: [RulesPanelFieldError]
    var onChange: (GrowthRulesIncrement) -> Void

    private var typeIDs: [String] {
        let builtin = GrowthRules.builtinTypes.map(\.id)
        return builtin + increment.types.map(\.id).filter { !builtin.contains($0) }
    }

    private func effective(_ id: String) -> GrowthTypeConfig? {
        increment.types.first { $0.id == id } ?? GrowthRules.builtinTypes.first { $0.id == id }
    }

    private func update(_ config: GrowthTypeConfig) {
        var next = increment
        if let index = next.types.firstIndex(where: { $0.id == config.id }) { next.types[index] = config } else { next.types.append(config) }
        onChange(next)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            if !saveErrors.filter({ $0.field == "growthRules" }).isEmpty {
                ForEach(saveErrors.filter { $0.field == "growthRules" }.map(\.message), id: \.self) { message in
                    Text(message).font(AppFontScale.groupHeader).foregroundStyle(.red)
                }
            }
            ForEach(typeIDs, id: \.self) { id in
                if let config = effective(id) { typeBox(config) }
            }
            HStack {
                Button("Add Growth Type") {
                    var n = 1
                    while typeIDs.contains("custom\(n)") { n += 1 }
                    update(GrowthTypeConfig(id: "custom\(n)", label: "Custom \(n)", tagIDs: [GrowthTagDictionary.growthDateTagID, "material"], requiredTagIDs: ["material"]))
                }
                .buttonStyle(.bordered).controlSize(.small)
                Spacer()
            }
            aliasesBox
        }
    }

    // MARK: Type

    private func typeBox(_ config: GrowthTypeConfig) -> some View {
        let isBuiltin = GrowthRules.builtinTypes.contains { $0.id == config.id }
        let isOverridden = increment.types.contains { $0.id == config.id }
        return GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                HStack(spacing: AppSpacing.sm) {
                    TextField("Name", text: Binding(get: { config.label }, set: { var c = config; c.label = $0; update(c) }))
                        .textFieldStyle(.roundedBorder)
                    if isBuiltin && isOverridden {
                        Button("Reset to built-in") { var n = increment; n.types.removeAll { $0.id == config.id }; onChange(n) }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                    if !isBuiltin {
                        Button(role: .destructive) { var n = increment; n.types.removeAll { $0.id == config.id }; onChange(n) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("Remove Growth Type")
                    }
                }
                ForEach(Array(config.tagIDs.enumerated()), id: \.element) { index, tagID in tagRow(config, index: index, tagID: tagID) }
                Menu("Add Tag") {
                    ForEach(GrowthTagDictionary.tags.filter { !config.tagIDs.contains($0.id) }, id: \.id) { tag in
                        Button(tag.label) { var c = config; c.tagIDs.append(tag.id); update(c) }
                    }
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(config.label).font(AppFontScale.groupHeader)
                Text(isBuiltin ? "Built-in type (\(config.id))" : "Custom type (\(config.id))").font(AppFontScale.minimumReadable).foregroundStyle(.secondary)
            }
        }
    }

    private func tagRow(_ config: GrowthTypeConfig, index: Int, tagID: String) -> some View {
        let tag = GrowthTagDictionary.tag(tagID)
        return HStack(spacing: AppSpacing.sm) {
            Text(tag?.canonicalUnit.map { "\(tag?.label ?? tagID) (\($0))" } ?? tag?.label ?? tagID)
                .frame(minWidth: 200, alignment: .leading)
            Toggle("Required", isOn: Binding(
                get: { config.requiredTagIDs.contains(tagID) },
                set: { (on: Bool) in var c = config; c.requiredTagIDs.removeAll { $0 == tagID }; if on { c.requiredTagIDs.append(tagID) }; update(c) }))
                .toggleStyle(.checkbox)
            if let tag, tag.id != GrowthTagDictionary.growthDateTagID {
                TextField("Default", text: Binding(
                    get: { config.defaults[tagID].map(Self.text) ?? "" },
                    set: { (value: String) in var c = config; c.defaults[tagID] = value.isEmpty ? nil : Self.parse(value, kind: tag.kind); update(c) }))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 120)
            }
            Spacer()
            Button { move(config, index, -1) } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless).disabled(index == 0).accessibilityLabel("Move up")
            Button { move(config, index, 1) } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless).disabled(index == config.tagIDs.count - 1).accessibilityLabel("Move down")
            Button(role: .destructive) {
                var c = config; c.tagIDs.remove(at: index); c.requiredTagIDs.removeAll { $0 == tagID }; c.defaults[tagID] = nil; update(c)
            } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).accessibilityLabel("Remove Tag")
        }
    }

    private func move(_ config: GrowthTypeConfig, _ index: Int, _ delta: Int) {
        var c = config
        c.tagIDs.swapAt(index, index + delta)
        update(c)
    }

    // MARK: Aliases

    private var aliasesBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                HStack { Spacer(); Button("Add") { var n = increment; n.aliases.append(.init(header: "", target: "growthTemperature")); onChange(n) }.buttonStyle(.bordered).controlSize(.small) }
                ForEach(increment.aliases.indices, id: \.self) { i in
                    HStack(spacing: AppSpacing.sm) {
                        TextField("Header", text: Binding(get: { increment.aliases[i].header }, set: { var n = increment; n.aliases[i].header = $0; onChange(n) }))
                            .textFieldStyle(.roundedBorder)
                        Picker("Type", selection: Binding(get: { increment.aliases[i].growthType ?? "" }, set: { var n = increment; n.aliases[i].growthType = $0.isEmpty ? nil : $0; onChange(n) })) {
                            Text("All types").tag("")
                            ForEach(typeIDs, id: \.self) { Text(effective($0)?.label ?? $0).tag($0) }
                        }.labelsHidden().frame(maxWidth: 140)
                        Picker("Tag", selection: Binding(get: { increment.aliases[i].target }, set: { var n = increment; n.aliases[i].target = $0; onChange(n) })) {
                            ForEach(GrowthTagDictionary.tags, id: \.id) { Text($0.label).tag($0.id) }
                            Text("Energy (composite)").tag(GrowthAliasTarget.energyCompositeToken)
                            Text("Pulses (composite)").tag(GrowthAliasTarget.pulseCompositeToken)
                        }.labelsHidden().frame(maxWidth: 180)
                        Button(role: .destructive) { var n = increment; n.aliases.remove(at: i); onChange(n) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).accessibilityLabel("Remove alias")
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text("Extra Header Aliases").font(AppFontScale.groupHeader)
                Text("Added to the built-in aliases; a header can map to one Tag only").font(AppFontScale.minimumReadable).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Default value text

    static func text(_ value: GrowthValue) -> String {
        switch value {
        case .text(let t): return t
        case .double(let d): return d.rounded() == d ? String(Int(d)) : String(d)
        case .integer(let i): return String(i)
        case .boolean(let b): return b ? "yes" : "no"
        case .unknown: return ""
        }
    }

    /// An unparseable default is stored as text so the save check rejects it visibly instead of dropping it.
    static func parse(_ text: String, kind: GrowthValueKind) -> GrowthValue {
        let t = text.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .double: return Double(t).map(GrowthValue.double) ?? .text(t)
        case .integer: return Int(t).map(GrowthValue.integer) ?? .text(t)
        case .boolean: return ["yes", "true"].contains(t.lowercased()) ? .boolean(true) : ["no", "false"].contains(t.lowercased()) ? .boolean(false) : .text(t)
        case .text, .date: return .text(t)
        }
    }
}
