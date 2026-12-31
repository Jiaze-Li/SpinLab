// Guard normal quit and acknowledge an installed update only when the desktop can exit safely.
import AppKit
import SpinLabCore
import SpinLabDomain

struct QuitProtection {
    enum Decision { case allow, confirm, deferQuit }
    var sample = false
    var rules = false
    var analysis = false
    var editing = false
    var busy = false

    var decision: Decision {
        if busy { return .deferQuit }
        return sample || rules || analysis || editing ? .confirm : .allow
    }

    @MainActor
    static func current(_ state: SpinLabAppState, app: NSApplication) -> Self {
        let library = state.library
        let workspaces = WorkflowKey.allCases.compactMap { state.workbench.workspace(for: $0.rawValue) }
        let busy = state.inbox.importProgressState.isRunning || state.applyProgressState.isRunning
            || library.librarySampleEditIsSaving || library.libraryBackup.isRunning || library.isApplyingRecompute || library.isComputingRecomputePreview
            || library.conditionConversionGate.isRunning || state.phonePickupInFlight || state.publish.isRunning
            || state.publish.hasPendingWholeLibraryAutoPublish || state.publish.pendingScopeRequest != nil
            || workspaces.contains { $0.isAnalyzing }
        if busy { return Self(busy: true) }

        // Some drafts (notes, captions and import routing) belong to views, not to an edit store.
        var editing = app.windows.contains {
            $0.isDocumentEdited || $0.attachedSheet != nil || $0.firstResponder is NSTextView
        }
        if case .sampleWorkspace = library.currentRoute, state.selectedArea == .library { editing = true }
        if state.selectedArea == .inbox, !state.inbox.pendingImports.isEmpty { editing = true }
        return Self(
            sample: library.librarySampleEditIsDirty,
            rules: !state.rulesPanel.dirtySections.isEmpty,
            analysis: workspaces.contains { $0.packSupported ? $0.hasUnsavedAnalysis : $0.hasAnalysisResult },
            editing: editing
        )
    }
}

struct RestartTicket: Codable, Equatable {
    let pid: Int32
    let version: String
    let commit: String
    let expires: TimeInterval

    static func read(_ url: URL, pid: Int32, now: TimeInterval, running: String,
                     installed: String, commit: String) -> Self? {
        guard let data = try? Data(contentsOf: url),
              let ticket = try? JSONDecoder().decode(Self.self, from: data),
              ticket.pid == pid, ticket.expires > now, ticket.expires <= now + 180,
              ticket.version == installed, ticket.commit == commit,
              installed.compare(running, options: .numeric) == .orderedDescending else { return nil }
        return ticket
    }
}

@MainActor
final class UpdateRestart {
    private weak var state: SpinLabAppState?
    private var monitor: Task<Void, Never>?
    private var pending: RestartTicket?
    private var deciding = false
    private let folder = URL.applicationSupportDirectory.appending(path: "SpinLabUpdater")
    private var request: URL { folder.appending(path: "restart.json") }

    func attach(_ state: SpinLabAppState) {
        self.state = state
        guard monitor == nil, IsolatedLaunch.active == nil,
              Bundle.main.bundleURL.path == "/Applications/SpinLab.app" else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self else { return }
                self.checkUpdate()
            }
        }
    }

    private func ticket() -> RestartTicket? {
        guard FileManager.default.fileExists(atPath: request.path),
              let data = try? Data(contentsOf: Bundle.main.bundleURL.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let installed = info["CFBundleShortVersionString"] as? String,
              let commit = info["SpinLabSourceCommit"] as? String else { return nil }
        return RestartTicket.read(request, pid: ProcessInfo.processInfo.processIdentifier,
                                  now: Date().timeIntervalSince1970, running: AppVersion.current,
                                  installed: installed, commit: commit)
    }

    // Only the installer can relaunch. A normal quit never consumes a ticket.
    private func checkUpdate() {
        guard !deciding, pending == nil, let ticket = ticket(), state != nil,
              NSApp.modalWindow == nil, !NSApp.windows.contains(where: { $0.attachedSheet != nil }) else { return }
        pending = ticket
        NSApp.terminate(nil)
        pending = nil
    }

    static func confirmation(restarting: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = restarting ? "Restart SpinLab to finish updating?" : "Quit SpinLab?"
        alert.informativeText = "Open editors or analyses may contain unsaved changes. Keep SpinLab open to save your work first."
        alert.addButton(withTitle: "Keep Open").keyEquivalent = "\r"
        alert.addButton(withTitle: restarting ? "Discard and Restart" : "Discard and Quit").hasDestructiveAction = true
        return alert
    }

    func shouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard !deciding else { return .terminateCancel }
        guard let state else { return pending == nil ? .terminateNow : .terminateCancel }
        deciding = true
        defer { deciding = false }
        switch QuitProtection.current(state, app: app).decision {
        case .deferQuit:
            if pending == nil {
                state.presentAlert(title: "SpinLab is busy", message: "Wait for the current operation to finish before quitting.")
            }
            return .terminateCancel
        case .confirm:
            guard Self.confirmation(restarting: pending != nil).runModal() == .alertSecondButtonReturn else {
                if let pending, pending == ticket() { try? FileManager.default.removeItem(at: request) }
                return .terminateCancel
            }
            guard !QuitProtection.current(state, app: app).busy else { return .terminateCancel }
        case .allow: break
        }
        if let pending {
            // The installer may have stopped waiting while the confirmation was open.
            guard pending == ticket() else { return .terminateCancel }
            do { try FileManager.default.moveItem(at: request, to: folder.appending(path: "accepted.json")) }
            catch { return .terminateCancel }
        }
        return .terminateNow
    }
}
