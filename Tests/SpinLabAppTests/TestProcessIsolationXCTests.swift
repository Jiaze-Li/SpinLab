import Foundation
import XCTest
@testable import SpinLabApp
@testable import SpinLabCore

/// Regression tests for issue #409 inside the XCTest (`xctest`) runner:
/// default `AppInternalPaths`, `LibrarySettingsStore`, `LibraryFeatureStore`,
/// and `SpinLabAppState` must never resolve to real Application Support or
/// open a user Library during XCTest execution.
@MainActor
final class TestProcessIsolationXCTests: XCTestCase {

    func testXCTestProcessIsDetectedAndInternalPathsStayInTestFolder() {
        XCTAssertTrue(AppInternalPaths.isRunningTests())

        let internalPaths = AppInternalPaths()
        XCTAssertEqual(internalPaths.appSupportDirectoryURL.lastPathComponent, TestStorageLifecycle.ownFolderName)
        XCTAssertFalse(IsolatedLaunch.isInsideProductionProtectedPath(internalPaths.appSupportDirectoryURL))

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let userData = AppInternalPaths.userDataDirectory(in: appSupport, isolation: nil)
        XCTAssertEqual(userData.lastPathComponent, TestStorageLifecycle.ownFolderName)
        XCTAssertFalse(IsolatedLaunch.isInsideProductionProtectedPath(userData))
    }

    func testDefaultLibrarySettingsStoreAndFeatureStoreNeverUseRealSettings() {
        let first = LibrarySettingsStore()
        let second = LibrarySettingsStore()

        XCTAssertNotEqual(first.settingsURL, second.settingsURL)
        XCTAssertFalse(IsolatedLaunch.isInsideProductionProtectedPath(first.settingsURL))
        XCTAssertTrue(IsolatedLaunch.isInside(
            IsolatedLaunch.canonical(first.settingsURL),
            of: IsolatedLaunch.canonical(FileManager.default.temporaryDirectory)
        ))
        XCTAssertNil(first.load().rootPath)

        let featureStore = LibraryFeatureStore()
        XCTAssertNil(featureStore.librarySettings.rootPath)
        XCTAssertEqual(featureStore.libraryWriteState, .none)
        XCTAssertFalse(IsolatedLaunch.isInsideProductionProtectedPath(featureStore.librarySettingsStore.settingsURL))
    }

    func testDefaultSpinLabAppStateNeverOpensRealLibrary() {
        let savedBookPaths = RuleLoader.currentBookPaths
        let savedInternalPaths = RuleLoader.currentInternalPaths
        defer { RuleLoader.configure(bookPaths: savedBookPaths, internalPaths: savedInternalPaths) }

        let appState = SpinLabAppState()
        XCTAssertNil(appState.library.librarySettings.rootPath)
        XCTAssertEqual(appState.library.libraryWriteState, .none)
        XCTAssertFalse(IsolatedLaunch.isInsideProductionProtectedPath(appState.library.librarySettingsStore.settingsURL))
    }
}
