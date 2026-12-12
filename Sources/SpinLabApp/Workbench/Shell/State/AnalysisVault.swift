import Foundation
import Observation
import SpinLabCore
import SpinLabDomain

/// In-memory vault for saved analysis packs, with optional disk persistence.
/// Owned by WorkbenchFeatureStore.
///
/// Persistence layout: `<libraryRoot>/_spinlab/analysis_packs/<workflowID>/<packID>.json`
@MainActor
@Observable
final class AnalysisVault {

    private(set) var packs: [AnalysisPack.ID: AnalysisPack] = [:]

    /// Why some saved analyses are missing from the list, when the last load could not read them; nil when all were read.
    private(set) var loadProblem: String?

    /// Root directory for pack files. Set via `configurePersistence(libraryRootPath:)`.
    @ObservationIgnored private var persistenceBaseURL: URL?

    /// The library root path that was used to configure persistence, if any.
    @ObservationIgnored private(set) var libraryRootPath: String?

    @ObservationIgnored private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    @ObservationIgnored private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: - Persistence configuration

    /// Sets the library root and loads all packs from disk.
    /// Safe to call multiple times — skips reload if root hasn't changed.
    func configurePersistence(libraryRootPath: String) {
        let baseURL = URL(fileURLWithPath: libraryRootPath)
            .appendingPathComponent("_spinlab/analysis_packs", isDirectory: true)
        guard baseURL != persistenceBaseURL else { return }
        self.libraryRootPath = libraryRootPath
        persistenceBaseURL = baseURL
        packs = [:]
        loadProblem = nil
        _loadAllFromDisk()
    }

    // MARK: - CRUD

    func add(_ pack: AnalysisPack) {
        packs[pack.id] = pack
        _writeToDisk(pack)
    }

    func remove(id: AnalysisPack.ID) {
        guard let pack = packs.removeValue(forKey: id) else { return }
        _deleteFromDisk(pack)
    }

    func update(_ pack: AnalysisPack) {
        guard packs[pack.id] != nil else { return }
        packs[pack.id] = pack
        _writeToDisk(pack)
    }

    func get(id: AnalysisPack.ID) -> AnalysisPack? {
        packs[id]
    }

    /// Finds a pack by source fingerprint within a workflow.
    func pack(forWorkflow wfID: String, fingerprint: String) -> AnalysisPack? {
        packs.values.first { $0.workflowID == wfID && $0.sourceFingerprint == fingerprint }
    }

    /// Returns packs for a given workflow, sorted by label.
    func packs(forWorkflow wfID: String) -> [AnalysisPack] {
        packs.values
            .filter { $0.workflowID == wfID }
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    // MARK: - Disk I/O (private)

    private func _fileURL(for pack: AnalysisPack) -> URL? {
        persistenceBaseURL?
            .appendingPathComponent(pack.workflowID, isDirectory: true)
            .appendingPathComponent("\(pack.id.uuidString).json")
    }

    private func _writeToDisk(_ pack: AnalysisPack) {
        guard let url = _fileURL(for: pack) else { return }
        // Read-only (another SpinLab owns the Library): the pack stays in memory for this session
        // only and is deliberately not persisted; the read-only banner already tells the user.
        guard LibraryWriteLease.shared.allowsWrite(to: url) else {
            print("[SpinLab][AnalysisVault] Read-only Library: pack \(pack.id) kept in memory only")
            return
        }
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try Self.encoder.encode(pack)
            try data.write(to: url, options: .atomic)
        } catch {
            AppLogger.shared.error(.library, "AnalysisVault: saved analysis could not be written",
                                   metadata: ["pack": pack.id.uuidString, "reason": error.localizedDescription])
        }
    }

    private func _deleteFromDisk(_ pack: AnalysisPack) {
        guard let url = _fileURL(for: pack), LibraryWriteLease.shared.allowsWrite(to: url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func _loadAllFromDisk() {
        guard let baseURL = persistenceBaseURL else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: baseURL.path) else {
            packs = [:]
            return
        }

        // Scan <baseURL>/<workflowID>/<packID>.json
        var loaded: [AnalysisPack.ID: AnalysisPack] = [:]
        var unreadable: [String] = []
        do {
            let workflowDirs = try fm.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            for wfDir in workflowDirs where wfDir.hasDirectoryPath {
                let files: [URL]
                do {
                    files = try fm.contentsOfDirectory(at: wfDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                } catch {
                    // failure-handled: named in loadProblem, which the Load popover shows
                    unreadable.append("\(wfDir.lastPathComponent)/")
                    continue
                }
                for file in files where file.pathExtension == "json" {
                    do {
                        let pack = try Self.decoder.decode(AnalysisPack.self, from: Data(contentsOf: file))
                        loaded[pack.id] = pack
                    } catch {
                        // failure-handled: named in loadProblem, which the Load popover shows
                        unreadable.append("\(wfDir.lastPathComponent)/\(file.lastPathComponent)")
                    }
                }
            }
        } catch {
            // failure-handled: shown in the Load popover and logged
            loadProblem = "Saved analyses could not be read: \(error.localizedDescription)"
            AppLogger.shared.error(.library, "AnalysisVault: saved analyses folder could not be listed",
                                   metadata: ["path": baseURL.path, "reason": error.localizedDescription])
            return
        }
        packs = loaded
        loadProblem = Self.unreadableSummary(unreadable.sorted())
        if let loadProblem {
            AppLogger.shared.error(.library, "AnalysisVault: some saved analyses could not be read", metadata: ["files": loadProblem])
        }
    }

    static func unreadableSummary(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        let shown = names.prefix(3).joined(separator: ", ")
        let more = names.count > 3 ? " and \(names.count - 3) more" : ""
        return "\(names.count) saved analysis file(s) could not be read and are not listed: \(shown)\(more)."
    }
}
