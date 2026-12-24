import SwiftUI

struct LibraryRegistrySection: View {
    @AppContext private var appState: any RulesAppContext

    @State private var draft: LibraryRegistryFileDraft?

    private var store: RulesManagementStore { appState.rulesPanel }

    var body: some View {
        RulesSectionShell(
            section: .libraryRegistry,
            isDraftAvailable: draft != nil,
            versionLabel: draft.map { "Schema version \($0.version)" },
            onSync: syncFromStore
        ) { $saveErrors in
            if let d = draft {
                scrollContent(d, saveErrors: $saveErrors)
            }
        }
    }

    // MARK: - Scroll content

    @ViewBuilder
    private func scrollContent(_ d: LibraryRegistryFileDraft, saveErrors: Binding<[RulesPanelFieldError]>) -> some View {
        optionListEditor(
            title: "Lab Options",
            subtitle: "Labs offered when creating a new sample (desktop and phone)",
            field: "registry.labOptions",
            items: d.registry.labOptions,
            saveErrors: saveErrors.wrappedValue,
            onChange: { v in patch(d) { $0.registry.labOptions = v } }
        )

        optionListEditor(
            title: "Growth Material Options",
            subtitle: "Growth materials offered when creating a new sample (desktop and phone)",
            field: "registry.growthMaterialOptions",
            items: d.registry.growthMaterialOptions,
            saveErrors: saveErrors.wrappedValue,
            onChange: { v in patch(d) { $0.registry.growthMaterialOptions = v } }
        )

        if d.version >= GrowthRules.minimumRulesFileVersion {
            GrowthTypesEditor(
                increment: d.growthRules ?? GrowthRulesIncrement(),
                saveErrors: saveErrors.wrappedValue,
                onChange: { v in patch(d) { $0.growthRules = v } }
            )
        }
    }

    // MARK: - Option list editor ([String])

    @ViewBuilder
    private func optionListEditor(
        title: String,
        subtitle: String,
        field: String,
        items: [String],
        saveErrors: [RulesPanelFieldError],
        onChange: @escaping ([String]) -> Void
    ) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: AppSpacing.sm) {
                HStack {
                    Spacer()
                    Button("Add") { onChange(items + [""]) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                ForEach(items.indices, id: \.self) { idx in
                    HStack(spacing: AppSpacing.sm) {
                        TextField("option", text: Binding(
                            get: { items[idx] },
                            set: { v in var u = items; u[idx] = v; onChange(u) }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        Button(role: .destructive) {
                            var u = items; u.remove(at: idx); onChange(u)
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove")
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(AppFontScale.groupHeader)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
        .errorHighlight(saveErrors.hasGroup(field))
    }

    // MARK: - Patch helper

    private func patch(_ d: LibraryRegistryFileDraft, _ update: (inout LibraryRegistryFileDraft) -> Void) {
        var updated = d
        update(&updated)
        draft = updated
        store.updateLibraryRegistry(updated)
    }

    // MARK: - Sync

    private func syncFromStore() {
        if let current = store.libraryRegistryDraft { draft = current }
    }
}
