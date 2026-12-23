import Foundation

/// Application Support paths for app-internal state (NOT user-editable rule files).
/// Rule JSON files live in the user-configured Rules Book directory (see RulesBookSettings).
package struct AppInternalPaths {
    package static let settingsName = "library_settings.json"
    package static let backupExtension = "backup"
    package static let locksName = "locks"
    package let appSupportDirectoryURL: URL

    package var ruleSetStateURL: URL {
        appSupportDirectoryURL.appendingPathComponent("rule_set_state.json")
    }

    package var rulesBookSettingsURL: URL {
        appSupportDirectoryURL.appendingPathComponent("rules_book.json")
    }

    package var migrationStateURL: URL {
        appSupportDirectoryURL.appendingPathComponent(".migration_state.json")
    }

    package var migrationFailedURL: URL {
        appSupportDirectoryURL.appendingPathComponent(".migration_failed.json")
    }

    package init(fileManager: FileManager = .default) {
        // Isolated test launch: every internal file lives in the isolated config
        // directory. No production Application Support location is consulted.
        if let isolation = IsolatedLaunch.active {
            appSupportDirectoryURL = isolation.configDirectory
            return
        }
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)

        let bundleID = Bundle.main.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isMainApp = bundleID?.caseInsensitiveCompare("com.spinlab.app") == .orderedSame
        let appFolder: String
        if AppInternalPaths.isRunningTests() {
            appSupportDirectoryURL = Self.scratchDirectory
            return
        } else if isMainApp {
            appFolder = "SpinLab"
        } else if let bundleID, !bundleID.isEmpty {
            appFolder = bundleID
        } else {
            appSupportDirectoryURL = Self.scratchDirectory
            return
        }
        appSupportDirectoryURL = base.appendingPathComponent(appFolder, isDirectory: true)
    }

    package init(appSupportDirectoryURL: URL) {
        self.appSupportDirectoryURL = appSupportDirectoryURL
    }

    /// True while this process runs the test suite (XCTest or Swift Testing).
    package static func isRunningTests() -> Bool {
        let process = ProcessInfo.processInfo
        let env = process.environment
        return env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || env["XCTestSessionIdentifier"] != nil
            || Bundle.main.bundleURL.pathExtension.caseInsensitiveCompare("xctest") == .orderedSame
            || Bundle.main.bundlePath.localizedCaseInsensitiveContains(".xctest/")
            // `swift test` with Swift Testing runs inside swiftpm-testing-helper, whose main
            // bundle is not the .xctest bundle and which sets no XCTest environment variable.
            || process.arguments.contains("--test-bundle-path")
            || process.arguments.contains("-XCTest")
            || process.processName == "swiftpm-testing-helper"
            // `swift test` runs XCTest cases in the `xctest` host, whose main bundle is the tool
            // and which may set no XCTest environment variable (#409).
            || process.processName == "xctest"
    }

    /// The per-user SpinLab data folder (`pending_imports.json`, `interaction_snapshot.json`,
    /// `logs/`, `library_settings.json`, registry, ...) for code that defaults to the real
    /// location. It is `<appSupport>/SpinLab` in the real app; while tests run it is a
    /// per-process folder instead, so a test that builds a default-configured store or logger
    /// can never read or overwrite the real user's data. Explicitly injected paths must bypass this.
    package static func userDataDirectory(
        in appSupportURL: URL,
        isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active
    ) -> URL {
        if let isolation {
            return isolation.configDirectory
        }
        if AppInternalPaths.isRunningTests() {
            return scratchDirectory
        }
        return appSupportURL.appending(path: "SpinLab", directoryHint: .isDirectory)
    }

    /// Internal files of a process that is not the app: in the temporary folder, so never next to
    /// the real user's data. A test process has a private temporary folder that is deleted when it
    /// ends (Tests/TestFilesBoundary).
    package static var scratchDirectory: URL {
        FileManager.default.temporaryDirectory.appending(
            path: "com.spinlab.tests.\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
    }
}
