import Foundation
import SpinLabDomain
import SpinLabCore

// MARK: - Automatic plotting: one preset file and one commit gate per workflow
//
// Every workflow that plots automatically (AFM, 3ω) keeps its applied preset in
// `_spinlab/<workflow>_auto_plot_preset.json`. The Library only knows the part every preset shares
// (`AutoPlotPresetContent`): switched on or off, and a version ID minted on every Apply or switch.
// The rest of a preset is the workflow's own and is decoded only by the workflow that owns it.

/// What every workflow's automatic-plot preset has. The science and display values are the workflow's own.
protocol AutoPlotPresetContent: Codable, Equatable, Sendable {
    /// The workflow this preset belongs to (`afm`, `3w`); it names the preset file and the gate.
    static var workflowID: String { get }
    static var currentSchemaVersion: Int { get }
    var schemaVersion: Int { get set }
    var enabled: Bool { get set }
    /// A random UUID regenerated on every Apply or enabled change; the only configuration identity.
    var presetVersionID: String { get set }
    /// Why this preset cannot be switched on, or nil when it can.
    var enableBlocker: String? { get }
}

extension AutoPlotPresetContent {
    static func newVersionID() -> String { UUID().uuidString.lowercased() }
}

enum AutoPlotPresetLoad<Preset: AutoPlotPresetContent>: Equatable, Sendable {
    /// No preset file: automation is off.
    case absent
    case loaded(Preset)
    /// Corrupt or unknown version: treated as off (fail-closed), never repaired.
    case unreadable(String)

    var effective: Preset? {
        if case let .loaded(preset) = self { return preset }
        return nil
    }
}

/// The shared part of any preset file, readable without knowing which workflow wrote it.
private struct AutoPlotPresetHeader: Decodable {
    let enabled: Bool
    let presetVersionID: String
}

/// Process-wide, per-Library and per-workflow view of the applied preset used by the commit guard. It is
/// only ever changed while `LibraryAssetService.commitLock` is held and is re-seeded from the preset file
/// whenever the Library is opened anew (new write-lease session).
final class AutoPlotGate: @unchecked Sendable {
    struct Snapshot: Equatable {
        var sessionID: String
        var enabled: Bool
        var presetVersionID: String
    }

    static let shared = AutoPlotGate()
    private let lock = NSLock()
    private var snapshots: [String: Snapshot] = [:]

    private static func key(_ rootPath: String, _ workflowID: String) -> String { "\(rootPath)|\(workflowID)" }

    func snapshot(rootPath: String, workflowID: String = AFMAutoPlotPreset.workflowID) -> Snapshot? {
        lock.lock(); defer { lock.unlock() }
        return snapshots[Self.key(rootPath, workflowID)]
    }

    func set(_ snapshot: Snapshot?, rootPath: String, workflowID: String) {
        lock.lock(); defer { lock.unlock() }
        snapshots[Self.key(rootPath, workflowID)] = snapshot
    }
}

/// Reads, applies and switches each workflow's automatic-plot preset and keeps its commit gate. It works on
/// the Library through `service` (its lease, file manager and commit lock); reach it as `service.autoPlotPresets`.
struct AutoPlotPresetStore {
    let service: LibraryAssetService
    private var fileManager: FileManager { service.fileManager }
    private var writeLease: LibraryWriteLease { service.writeLease }
    private func requireV2(_ rootURL: URL) throws { try service.requireV2(rootURL) }

    func autoPlotPresetURL(rootURL: URL, workflowID: String = AFMAutoPlotPreset.workflowID) -> URL {
        rootURL.appending(path: LibraryAssetService.autoPlotPresetRelativePath(workflowID: workflowID), directoryHint: .notDirectory)
    }

    func readAutoPlotPresetFile<P: AutoPlotPresetContent>(_ type: P.Type, rootURL: URL) -> AutoPlotPresetLoad<P> {
        let url = autoPlotPresetURL(rootURL: rootURL, workflowID: P.workflowID)
        guard fileManager.fileExists(atPath: url.path) else { return .absent }
        let preset: P
        do {
            let data = try Data(contentsOf: url)
            do { preset = try JSONDecoder().decode(P.self, from: data) } catch { return .unreadable("the preset file is damaged") }
        } catch {
            return .unreadable("the preset file cannot be read")
        }
        guard preset.schemaVersion == P.currentSchemaVersion else {
            return .unreadable("the preset file has an unknown version \(preset.schemaVersion)")
        }
        return .loaded(preset)
    }

    /// Must hold `commitLock`. Seeds the workflow's gate from one read of its file when this open of the
    /// Library has not been seen yet. Only the shared header is read, so any layer can ask.
    @discardableResult
    private func seedGateIfNeeded(rootURL: URL, workflowID: String) -> AutoPlotGate.Snapshot {
        let rootPath = LibraryWriteLease.canonicalPath(of: rootURL)
        let session = writeLease.sessionID ?? "no-session"
        if let current = AutoPlotGate.shared.snapshot(rootPath: rootPath, workflowID: workflowID), current.sessionID == session {
            return current
        }
        let url = autoPlotPresetURL(rootURL: rootURL, workflowID: workflowID)
        var header: AutoPlotPresetHeader?
        if fileManager.fileExists(atPath: url.path) {
            do {
                header = try JSONDecoder().decode(AutoPlotPresetHeader.self, from: Data(contentsOf: url))
            } catch {
                // failure-handled: an unreadable preset leaves this workflow's automation off (fail closed).
                AppLogger.shared.warning(.library, "auto-plot preset unreadable; automation stays off", metadata: [
                    "workflow": workflowID, "error": error.localizedDescription,
                ])
            }
        }
        let seeded = AutoPlotGate.Snapshot(
            sessionID: session, enabled: header?.enabled ?? false, presetVersionID: header?.presetVersionID ?? ""
        )
        AutoPlotGate.shared.set(seeded, rootPath: rootPath, workflowID: workflowID)
        return seeded
    }

    /// The applied preset as automation sees it now (one atomic read under the commit lock).
    func currentAutoPlotPreset<P: AutoPlotPresetContent>(_ type: P.Type, rootURL: URL) throws -> (load: AutoPlotPresetLoad<P>, sessionID: String) {
        try requireV2(rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        let snapshot = seedGateIfNeeded(rootURL: rootURL, workflowID: P.workflowID)
        return (readAutoPlotPresetFile(P.self, rootURL: rootURL), snapshot.sessionID)
    }

    /// The intent to remember with an import of `workflowID`, or nil when that workflow's automation is off.
    /// Reads only the shared header, so the Inbox and the coordinator need not know the workflow's preset.
    func currentAutoPlotIntent(workflowID: String, rootURL: URL) -> AutoPlotIntent? {
        guard (try? requireV2(rootURL)) != nil else { return nil }
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        let snapshot = seedGateIfNeeded(rootURL: rootURL, workflowID: workflowID)
        guard snapshot.enabled, !snapshot.presetVersionID.isEmpty else { return nil }
        let normalized = WorkflowKey.normalized(workflowID)
        return AutoPlotIntent(
            presetVersionID: snapshot.presetVersionID,
            workflowID: normalized == AFMAutoPlotPreset.workflowID ? nil : normalized
        )
    }

    /// Applies new preset content (always a new `presetVersionID`). Gate first, then file; a failed
    /// write restores the gate. Returns the preset as stored.
    @discardableResult
    func applyAutoPlotPreset<P: AutoPlotPresetContent>(_ preset: P, rootURL: URL) throws -> P {
        try requireV2(rootURL)
        try requireAutoPlotWritable(rootURL)
        if preset.enabled, let blocker = preset.enableBlocker { throw LibraryAssetError.invalidPayload(blocker) }
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        var stored = preset
        stored.schemaVersion = P.currentSchemaVersion
        stored.presetVersionID = P.newVersionID()
        try replaceAutoPlotPreset(stored, rootURL: rootURL)
        return stored
    }

    /// Switches one workflow's automation on or off, keeping the applied values. A new version ID is minted.
    @discardableResult
    func setAutoPlotEnabled<P: AutoPlotPresetContent>(_ enabled: Bool, for type: P.Type, rootURL: URL) throws -> P {
        try requireV2(rootURL)
        try requireAutoPlotWritable(rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        seedGateIfNeeded(rootURL: rootURL, workflowID: P.workflowID)
        let load = readAutoPlotPresetFile(P.self, rootURL: rootURL)
        guard case var .loaded(preset) = load else {
            if case let .unreadable(reason) = load { throw LibraryAssetError.invalidPayload("preset unusable: \(reason)") }
            throw LibraryAssetError.invalidPayload("Apply a preset before switching automation on")
        }
        if enabled, let blocker = preset.enableBlocker { throw LibraryAssetError.invalidPayload(blocker) }
        preset.enabled = enabled
        preset.presetVersionID = P.newVersionID()
        try replaceAutoPlotPreset(preset, rootURL: rootURL)
        return preset
    }

    /// Must hold `commitLock`.
    private func replaceAutoPlotPreset<P: AutoPlotPresetContent>(_ preset: P, rootURL: URL) throws {
        seedGateIfNeeded(rootURL: rootURL, workflowID: P.workflowID)
        let rootPath = LibraryWriteLease.canonicalPath(of: rootURL)
        let session = writeLease.sessionID ?? "no-session"
        let previous = AutoPlotGate.shared.snapshot(rootPath: rootPath, workflowID: P.workflowID)
        AutoPlotGate.shared.set(
            .init(sessionID: session, enabled: preset.enabled, presetVersionID: preset.presetVersionID),
            rootPath: rootPath, workflowID: P.workflowID
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try AtomicFileWriter(fileManager: fileManager).write(
                try encoder.encode(preset), to: autoPlotPresetURL(rootURL: rootURL, workflowID: P.workflowID)
            )
        } catch {
            AutoPlotGate.shared.set(previous, rootPath: rootPath, workflowID: P.workflowID)
            throw error
        }
    }

    /// Task context and the exact preset it belongs to, from one read under the commit lock. Nil when
    /// automation is off (or the preset is unreadable). The preset's version always equals the context's.
    func beginAutoPlotRun<P: AutoPlotPresetContent>(_ type: P.Type, rootURL: URL) throws -> (context: AutoPlotTaskContext, preset: P)? {
        try requireV2(rootURL)
        LibraryAssetService.commitLock.lock()
        defer { LibraryAssetService.commitLock.unlock() }
        let snapshot = seedGateIfNeeded(rootURL: rootURL, workflowID: P.workflowID)
        guard snapshot.enabled, let preset = readAutoPlotPresetFile(P.self, rootURL: rootURL).effective, preset.enabled,
              preset.presetVersionID == snapshot.presetVersionID else { return nil }
        let context = AutoPlotTaskContext(
            rootPath: LibraryWriteLease.canonicalPath(of: rootURL), sessionID: snapshot.sessionID,
            presetVersionID: preset.presetVersionID, workflowID: P.workflowID
        )
        return (context, preset)
    }

    /// Cheap, IO-free check used both as a fast-fail and inside the commit transaction.
    func autoPlotGuard(_ context: AutoPlotTaskContext) -> () throws -> Void {
        { [writeLease] in
            guard writeLease.sessionID == context.sessionID else {
                throw LibraryAssetError.autoPlotCancelled("the Library was closed or switched")
            }
            guard let snapshot = AutoPlotGate.shared.snapshot(rootPath: context.rootPath, workflowID: context.workflowID),
                  snapshot.sessionID == context.sessionID else {
                throw LibraryAssetError.autoPlotCancelled("the Library session changed")
            }
            guard snapshot.enabled else { throw LibraryAssetError.autoPlotCancelled("automatic plotting was turned off") }
            guard snapshot.presetVersionID == context.presetVersionID else {
                throw LibraryAssetError.autoPlotCancelled("the preset was changed")
            }
        }
    }

    /// Preset writes need this instance to hold the write lease, not only to avoid a read-only mark.
    func requireAutoPlotWritable(_ rootURL: URL) throws {
        try service.requireWritable(rootURL)
        guard writeLease.holdsWritableLease(for: rootURL) else {
            throw LibraryAssetError.libraryContextChanged("this SpinLab does not hold the write lease for the Library")
        }
    }
}

// MARK: - What the Library shows of a workflow's preset it does not know

/// A workflow's applied preset as the Library sheet shows it: on or off, and what it draws in plain words.
struct AutoPlotPresetOverview: Equatable, Sendable {
    var enabled: Bool
    var summaryLines: [String]
}

/// Values taken from a Workbench page, shown and applied only when the user asks. `encoded` is the
/// workflow's own preset; only the workflow decodes it.
struct AutoPlotPresetDraft: Equatable, Sendable {
    let summaryLines: [String]
    let encoded: Data
}
