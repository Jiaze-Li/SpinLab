// Exercise quit and update decisions without touching a running application.
import AppKit
import Testing
@testable import SpinLabApp

@Suite("Safe exit for an installed update", .serialized, .rulesGlobalState)
@MainActor
struct UpdateRestartTests {
    @Test func cleanExitAndExplicitConsent() {
        var state = QuitProtection()
        #expect(state.decision == .allow)
        state.sample = true
        #expect(state.decision == .confirm)
        state = QuitProtection(rules: true)
        #expect(state.decision == .confirm)
        state = QuitProtection(analysis: true)
        #expect(state.decision == .confirm)
        state = QuitProtection(editing: true)
        #expect(state.decision == .confirm)
        state.busy = true
        #expect(state.decision == .deferQuit)
    }

    @Test func realStateBlocksImportAndProtectsRules() {
        withUnconfiguredRules {
            let state = SpinLabAppState(
                persistence: LocalPersistenceStub(),
                libraryArchiveScan: LibraryArchiveScanService(
                    rootURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                )
            )
            // An editor can hold typed text before the draft binding commits it.
            state.library.librarySampleEditDraft = .init(sampleId: "A", batchId: "B", baseUpdatedAt: Date(),
                substrateTagsText: "", numericValues: [], metadataValues: [])
            #expect(!state.library.librarySampleEditIsDirty)
            #expect(QuitProtection.current(state, app: .shared).sample)
            state.rulesPanel.updateImportFilters(.init(version: 1, config: .init(
                supportedFileExtensions: [], ignoredFileExtensions: []
            )))
            #expect(QuitProtection.current(state, app: .shared).rules)
            state.applyProgressState.isRunning = true
            #expect(QuitProtection.current(state, app: .shared).decision == .deferQuit)
        }
    }

    @Test(arguments: [true, false])
    func safeDefaultAndNativeAlertLayout(restarting: Bool) throws {
        _ = NSApplication.shared
        let alert = UpdateRestart.confirmation(restarting: restarting)
        alert.layout()
        let first = try #require(alert.buttons.first)
        #expect(first.title == "Keep Open")
        #expect(first.keyEquivalent == "\r")
        #expect(alert.buttons.count == 2)
        #expect(alert.buttons[1].hasDestructiveAction)
        #expect(alert.window.frame.height <= 600)
        for button in alert.buttons {
            let rect = button.convert(button.bounds, to: nil)
            #expect(!rect.isEmpty)
            #expect(alert.window.contentRect(forFrameRect: NSRect(origin: .zero, size: alert.window.frame.size)).contains(rect))
        }
    }

    @Test func requestIsBoundToOneProcessAndInstalledRelease() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let request = directory.appendingPathComponent("request")
        let ticket = RestartTicket(pid: 41, version: "v2.0.1", commit: "new", expires: 120)
        try JSONEncoder().encode(ticket).write(to: request)
        func read(_ pid: Int32 = 41, _ time: Double = 100, _ commit: String = "new") -> RestartTicket? {
            RestartTicket.read(request, pid: pid, now: time, running: "v2.0.0", installed: "v2.0.1", commit: commit)
        }
        #expect(read() == ticket)
        #expect(read(42) == nil)
        #expect(read(41, 121) == nil)
        #expect(read(41, 100, "other") == nil)
        #expect(RestartTicket.read(request, pid: 41, now: 100, running: "v2.0.1", installed: "v2.0.1", commit: "new") == nil)
        let waiting = directory.appendingPathComponent("waiting.json")
        try FileManager.default.moveItem(at: request, to: waiting)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 280)], ofItemAtPath: waiting.path)
        // A sheet can stay open past the original expiry. Only a live updater keeps the claim fresh.
        func claimed(_ now: Double) -> RestartTicket? {
            RestartTicket.read(waiting, pid: 41, now: now, running: "v2.0.0", installed: "v2.0.1", commit: "new")
        }
        #expect(claimed(290) == ticket)
        #expect(claimed(400) == nil)
        try Data("invalid".utf8).write(to: request)
        #expect(read() == nil)
    }
}
