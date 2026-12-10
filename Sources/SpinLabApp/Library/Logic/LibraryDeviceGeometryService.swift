import Foundation
import SpinLabCore

// MARK: - Task 11 P5a — the only writer of a Sample's `deviceGeometry`
//
// Same shape as `LibraryResultService`: one process-wide lock, the single-writer lease, the Sample read
// from its own `sample.json`, the caller's expected value checked, and only that one field changed.

enum LibraryDeviceGeometryError: LocalizedError, Equatable {
    case sampleUnreadable(String)
    case sampleInTrash
    case invalid(String)
    case stale

    var errorDescription: String? {
        switch self {
        case let .sampleUnreadable(reason): return "The Sample cannot be read: \(reason)"
        case .sampleInTrash: return "The Sample is in the Trash."
        case let .invalid(reason): return "The device table is not valid: \(reason)."
        case .stale: return "The device table changed since it was opened."
        }
    }
}

struct LibraryDeviceGeometryService {
    let libraryStore: LibraryStore

    private static let writeSerialisation = NSLock()

    /// Replaces the table with `newValue` (`nil` or empty clears it) if the disk still holds `expected`.
    @discardableResult
    func set(
        _ newValue: SampleDeviceGeometry?, expected: SampleDeviceGeometry?, sample: LibrarySample, rootURL: URL
    ) throws -> LibrarySample {
        if let problem = newValue?.problem { throw LibraryDeviceGeometryError.invalid(problem) }
        for value in [newValue?.defaults.lxxUm, newValue?.defaults.lxyUm, newValue?.defaults.thicknessNm]
            + (newValue?.devices.flatMap { [$0.lxxUm, $0.lxyUm, $0.thicknessNm] } ?? []) {
            if let value, !(value.isFinite && value > 0) { throw LibraryDeviceGeometryError.invalid("a dimension must be a positive number") }
        }
        Self.writeSerialisation.lock()
        defer { Self.writeSerialisation.unlock() }
        let sampleURL = libraryStore.drawerRootURL(for: sample, rootURL: rootURL)
        let sampleJSONURL = sampleURL.appending(path: "sample.json")
        try LibraryWriteLease.shared.ensureWritable(sampleJSONURL)
        var disk: LibrarySample
        do {
            disk = try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: try Data(contentsOf: sampleJSONURL))
        } catch {
            throw LibraryDeviceGeometryError.sampleUnreadable(error.localizedDescription)
        }
        guard disk.id == sample.id else { throw LibraryDeviceGeometryError.sampleUnreadable("sample id mismatch") }
        guard disk.deletedAt == nil else { throw LibraryDeviceGeometryError.sampleInTrash }
        guard disk.deviceGeometry == expected else { throw LibraryDeviceGeometryError.stale }
        disk.deviceGeometry = (newValue?.isEmpty == false) ? newValue : nil
        try libraryStore.writeJSONChecked(disk, to: sampleJSONURL)
        libraryStore.invalidateNodeCache(at: sampleURL)
        libraryStore.invalidateNodeCache(at: sampleURL.deletingLastPathComponent())
        return disk
    }

    /// Atomically reads `sample.json`, appends any missing `keys` with empty dimensions (so Sample
    /// defaults apply), and writes back under `writeSerialisation`. Returns the canonical names added.
    func addMissingDevicesIfNeeded(
        _ keys: [SampleDeviceKey],
        sampleUID: String,
        rootURL: URL
    ) throws -> [String] {
        guard !keys.isEmpty else { return [] }
        Self.writeSerialisation.lock()
        defer { Self.writeSerialisation.unlock() }
        let sampleURL = libraryStore.v2SampleDirectoryURL(rootURL, sampleUID: sampleUID)
        let sampleJSONURL = sampleURL.appending(path: "sample.json")
        try LibraryWriteLease.shared.ensureWritable(sampleJSONURL)
        var disk: LibrarySample
        do {
            disk = try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: try Data(contentsOf: sampleJSONURL))
        } catch {
            throw LibraryDeviceGeometryError.sampleUnreadable(error.localizedDescription)
        }
        guard disk.deletedAt == nil else { throw LibraryDeviceGeometryError.sampleInTrash }
        var table = disk.deviceGeometry ?? SampleDeviceGeometry()
        var added: [String] = []
        for key in keys where table.row(for: key) == nil {
            table.devices.append(SampleDeviceGeometry.Device(angleDeg: key.angleDeg, number: key.number))
            added.append(key.canonical)
        }
        guard !added.isEmpty else { return [] }
        if let problem = table.problem { throw LibraryDeviceGeometryError.invalid(problem) }
        disk.deviceGeometry = table
        try libraryStore.writeJSONChecked(disk, to: sampleJSONURL)
        libraryStore.invalidateNodeCache(at: sampleURL)
        libraryStore.invalidateNodeCache(at: sampleURL.deletingLastPathComponent())
        return added
    }

    /// The Sample's table as saved on disk (`nil` = it has none). Unreadable or missing files are reported, never read as "none".
    static func read(sampleUID: String, rootURL: URL, libraryStore: LibraryStore) throws -> SampleDeviceGeometry? {
        let url = libraryStore.v2SampleDirectoryURL(rootURL, sampleUID: sampleUID).appending(path: "sample.json")
        do {
            return try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: try Data(contentsOf: url)).deviceGeometry
        } catch {
            throw LibraryDeviceGeometryError.sampleUnreadable(error.localizedDescription)
        }
    }
}
