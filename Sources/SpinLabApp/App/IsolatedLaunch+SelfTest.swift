import Foundation
import SpinLabCore

// MARK: - Headless self-test

extension IsolatedLaunch {
    /// Exercises the real startup path (live services, settings, logging, snapshot,
    /// Library load) without opening any window, prints a JSON report and exits.
    /// Only reachable after a successful isolated bootstrap.
    @MainActor
    static func runSelfTestAndExit(appState: SpinLabAppState) -> Never {
        guard let isolation = active else {
            fputs("self-test requires an isolated launch\n", stderr)
            exit(refusalExitCode)
        }
        appState.loadExistingDrawers()
        appState.validateLibraryCacheOnAppear()
        appState.flushInteractionSnapshotNow(source: "isolatedSelfTest")
        AppLogger.shared.info(.system, "Isolated self-test completed")
        let samples = appState.library.libraryExistingGroups.values.flatMap { $0 }.flatMap(\.samples)
        let report: [String: Any] = [
            "configDirectory": isolation.configDirectory.path,
            "libraryRoot": isolation.libraryRoot.path,
            "settingsFile": appState.library.librarySettingsStore.settingsURL.path,
            "effectiveRootPath": appState.library.librarySettings.rootPath ?? "",
            "sampleCount": samples.count,
            "sampleDisplayNames": samples.map(\.displayName).sorted(),
            "readIssues": appState.library.libraryReadIssues
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            print(text)
        }
        fflush(stdout)
        exit(0)
    }
}
