import SwiftUI

// Lives in App because it builds the whole app state the Library views read.
#if DEBUG
struct LibraryPrimaryView_Previews: PreviewProvider {
    static var previews: some View {
        let registry = WorkflowRegistry.shared
        let bundle = registry.defaultBundle()
        let appState = SpinLabAppState(
            workflowBundle: bundle,
            persistence: LocalJSONPersistence(),
            libraryArchiveScan: LibraryArchiveScanService(
                rootURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("spinlab-library-preview", isDirectory: true)
            )
        )
        let state = LibraryWorkspaceState()

        return HStack(spacing: 0) {
            LibrarySampleWorkspacePrimaryView(state: state)
            LibraryDetailView(state: state)
        }
            .environment(appState)
            .environment(\.appContext, appState)
            .frame(width: 1200, height: 760)
    }
}
#endif
