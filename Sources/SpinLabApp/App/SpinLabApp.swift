import SwiftUI
import SpinLabCore

@main
struct SpinLabApp: App {
    @NSApplicationDelegateAdaptor(SpinLabAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @State private var appState: SpinLabAppState

    init() {
        // First thing at launch, before any live service exists: resolve isolated
        // test mode. A bad or incomplete isolated configuration terminates here,
        // before any production data is read or written.
        // The headless tools below run after it too, so an isolated rehearsal of them reads the
        // isolated settings and Rules Book, never the real ones.
        let launchArguments = CommandLine.arguments
        if case let .failure(refusal) = IsolatedLaunch.bootstrap(
            arguments: launchArguments,
            environment: ProcessInfo.processInfo.environment
        ) {
            fputs("SpinLab refused to start in isolated test mode: \(refusal)\n", stderr)
            exit(IsolatedLaunch.refusalExitCode)
        }
        switch LaunchArgumentGate.decide(arguments: launchArguments) {
        case .startApp: break
        case .printVersion:
            print(AppVersion.current)
            exit(0)
        case let .run(tool, arguments): exit(tool.launch(arguments))
        case let .refuse(word):
            fputs("SpinLab does not accept \(word) here and did nothing.\n", stderr)
            exit(LaunchArgumentGate.refusalExitCode)
        }
        let bundle = WorkflowRegistry.shared.defaultBundle()
        let rulesBookSettings = RulesBookSettings()
        // Must run before AppEnvironment.live(): that factory constructs rule-dependent
        // production objects (registry indexing, substrate rule lookups) that must derive
        // from the configured Rule Book, not an unconfigured/fallback RuleLoader.
        rulesBookSettings.prepareAndConfigureRuleLoader()
        let environment = AppEnvironment.live()
        let state = SpinLabAppState(
            workflowBundle: bundle,
            environment: environment,
            rulesBookSettings: rulesBookSettings
        )
        _appState = State(initialValue: state)
        if launchArguments.contains(IsolatedLaunch.selfTestArgument) {
            IsolatedLaunch.runSelfTestAndExit(appState: state)
        }
        let seededDrop = InboxSeededDrop.folders()
        if !seededDrop.isEmpty { state.importFiles(from: seededDrop) }
        // Only here, so no test, preview or isolated launch ever backs up by itself.
        if IsolatedLaunch.active == nil {
            Task {
                await state.library.libraryBackup.keepDaily(
                    lastBackup: {
                        LibraryBackupEntry.lastBackup(settings: state.library.librarySettings, confirmed: state.library.libraryBackup.confirmation)
                    },
                    backUp: {
                        // Asked anew at every look, so a Library or Backup Path chosen later is backed up within the hour. Without a
                        // Backup Path, or a V2 Library that is open for writing, there is nothing to try and nothing to warn about.
                        guard state.library.librarySettings.backupPath != nil, state.v2LibraryRootURL != nil, !state.library.isLibraryReadOnly
                        else { return nil }
                        return state.syncLibraryBackup()
                    },
                    onOverdue: { state.presentAlert(title: "The Library has no recent backup", message: $0) }
                )
            }
        }
    }

    var body: some Scene {
        WindowGroup(id: MainWindowReopenPolicy.mainWindowID) {
            RootSplitView()
                .environment(appState)
                .environment(\.appContext, appState)
                .frame(minWidth: WorkspaceLayoutDefaults.standard.minimumTotalWindowWidth, minHeight: 520)
                .onAppear {
                    appDelegate.updates.attach(appState)
                    let open = openWindow
                    MainWindowReopener.shared.install { open(id: MainWindowReopenPolicy.mainWindowID) }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase != .active {
                        appState.flushInteractionSnapshotNow(source: "scenePhaseInactive")
                    }
                }
                // Quit does not change scenePhase, so a still-debounced save must be written here.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    appState.flushInteractionSnapshotNow(source: "appWillTerminate")
                }
        }
        .windowStyle(.titleBar)

        Window("Rules", id: "spin-rules") {
            RulesPanelView()
                .environment(appState)
                .environment(\.appContext, appState)
        }

        Window("Recompute Preview", id: "recompute-preview") {
            RecomputePreviewPanel(library: appState.library)
        }
        .defaultSize(width: 900, height: 600)
    }

}
