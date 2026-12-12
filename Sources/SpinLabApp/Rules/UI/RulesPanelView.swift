import AppKit
import SwiftUI

struct RulesPanelView: View {
    @AppContext private var appState: any RulesAppContext

    @State private var isPresentingCloseAlert = false
    @State private var pendingCloseWindow: NSWindow?

    private var store: RulesManagementStore { appState.rulesPanel }

    var body: some View {
        Group {
            switch store.rulesBookState {
            case .notConfigured:
                notConfiguredView
            case .incompleteBook(let missing):
                incompleteBookView(missing: missing)
            case .ready:
                rulesEditorView
            }
        }
        .background(
            RulesWindowCloseInterceptor(
                hasUnsavedChanges: { !store.dirtySections.isEmpty },
                onAttach: {
                    Task { @MainActor in
                        appState.setRulesWindowOpen(true)
                    }
                },
                onAttemptClose: { window in
                    pendingCloseWindow = window
                    isPresentingCloseAlert = true
                },
                onWillClose: {
                    Task { @MainActor in
                        appState.setRulesWindowOpen(false)
                    }
                }
            )
        )
    }

    // MARK: - Not Configured

    private var notConfiguredView: some View {
        VStack(spacing: AppSpacing.lg) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("No Rules Book Selected")
                .font(.headline)
            Text("Select a folder that contains your rules files (import_filters.json, etc.).")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if let problem = store.rulesBookLoadProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.orange)
            }
            Button("Select Rules Book Folder…") {
                selectRulesBookFolder()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(AppSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Incomplete Book

    private func incompleteBookView(missing: [String]) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Rules Book Incomplete")
                    .font(.headline)
            }
            Text("The configured Rules Book folder is missing the following files:")
                .foregroundStyle(.secondary)
            ForEach(missing, id: \.self) { name in
                Text("• \(name)")
                    .font(.system(.body, design: .monospaced))
            }
            Divider()
            Button("Select a Different Folder…") {
                selectRulesBookFolder()
            }
        }
        .padding(AppSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Rules Editor

    private var rulesEditorView: some View {
        NavigationSplitView {
            List(selection: sectionSelection) {
                ForEach(RulesPanelSection.allCases) { section in
                    sidebarRow(for: section)
                        .tag(section)
                }
            }
            .navigationTitle("Rules")
        } detail: {
            detailView(for: store.currentSection)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(AppSpacing.xl)
        }
        .alert("You have unsaved rules changes.", isPresented: $isPresentingCloseAlert) {
            Button("Discard Changes", role: .destructive) {
                discardAllDirtySections()
                closePendingWindow()
            }
            Button("Cancel", role: .cancel) {
                pendingCloseWindow = nil
            }
            Button("Save All") {
                saveAllDirtySectionsAndCloseIfSuccessful()
            }
        } message: {
            Text("Save all sections before closing this window?")
        }
        .onAppear {
            store.present()
        }
    }

    private var sectionSelection: Binding<RulesPanelSection?> {
        Binding(
            get: { store.currentSection },
            set: { newValue in
                guard let newValue else { return }
                store.selectSection(newValue)
            }
        )
    }

    @ViewBuilder
    private func sidebarRow(for section: RulesPanelSection) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Text(section.displayName)
            if store.dirtySections.contains(section) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func detailView(for section: RulesPanelSection) -> some View {
        switch section {
        case .importFilters:
            ImportFiltersSection()
        case .filenameTokenization:
            FilenameTokenizationSection()
        case .sampleIdentification:
            SampleIdentificationSection()
        case .workflow:
            WorkflowSection()
        case .units:
            UnitsSection()
        case .libraryRegistry:
            LibraryRegistrySection()
        }
    }

    // MARK: - Folder picker

    private func selectRulesBookFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Select the folder that contains your SpinLab rules files."
        panel.prompt = "Select"
        if panel.runModal() == .OK, let url = panel.url {
            appState.configureRulesBook(at: url)
        }
    }

    // MARK: - Save / Discard helpers

    private func discardAllDirtySections() {
        let previous = store.currentSection
        for section in RulesPanelSection.allCases where store.dirtySections.contains(section) {
            store.selectSection(section)
            store.discardCurrent()
        }
        store.selectSection(previous)
    }

    private func saveAllDirtySectionsAndCloseIfSuccessful() {
        let previous = store.currentSection
        for section in RulesPanelSection.allCases where store.dirtySections.contains(section) {
            store.selectSection(section)
            let outcome = store.saveCurrent()
            switch outcome {
            case .saved:
                continue
            case .validationFailed, .externalConflict, .ioError:
                pendingCloseWindow = nil
                return
            }
        }
        store.selectSection(previous)
        closePendingWindow()
    }

    private func closePendingWindow() {
        pendingCloseWindow?.close()
        pendingCloseWindow = nil
    }
}

private struct RulesWindowCloseInterceptor: NSViewRepresentable {
    let hasUnsavedChanges: () -> Bool
    let onAttach: () -> Void
    let onAttemptClose: (NSWindow) -> Void
    let onWillClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            hasUnsavedChanges: hasUnsavedChanges,
            onAttach: onAttach,
            onAttemptClose: onAttemptClose,
            onWillClose: onWillClose
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        Task { @MainActor in
            if let window = view.window {
                context.coordinator.attachIfNeeded(to: window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        Task { @MainActor in
            if let window = nsView.window {
                context.coordinator.attachIfNeeded(to: window)
            }
        }
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        private let hasUnsavedChanges: () -> Bool
        private let onAttach: () -> Void
        private let onAttemptClose: (NSWindow) -> Void
        private let onWillClose: () -> Void
        private weak var installedWindow: NSWindow?
        private var isWindowOpen = false

        init(
            hasUnsavedChanges: @escaping () -> Bool,
            onAttach: @escaping () -> Void,
            onAttemptClose: @escaping (NSWindow) -> Void,
            onWillClose: @escaping () -> Void
        ) {
            self.hasUnsavedChanges = hasUnsavedChanges
            self.onAttach = onAttach
            self.onAttemptClose = onAttemptClose
            self.onWillClose = onWillClose
        }

        func attachIfNeeded(to window: NSWindow) {
            if installedWindow !== window {
                window.delegate = self
                installedWindow = window
            }
            if !isWindowOpen {
                isWindowOpen = true
                onAttach()
            }
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if hasUnsavedChanges() {
                onAttemptClose(sender)
                return false
            }
            return true
        }

        func windowWillClose(_ notification: Notification) {
            isWindowOpen = false
            installedWindow = nil
            onWillClose()
        }
    }
}
