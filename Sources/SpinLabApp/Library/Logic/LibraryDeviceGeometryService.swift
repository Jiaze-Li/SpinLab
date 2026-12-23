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
        let sampleURL = libraryStore.drawerRootURL(for: sample, rootURL: rootURL)
        do {
            return try libraryStore.sampleRecords.change(in: sampleURL) { disk in
                guard disk.id == sample.id else { throw LibraryDeviceGeometryError.sampleUnreadable("sample id mismatch") }
                guard disk.deletedAt == nil else { throw LibraryDeviceGeometryError.sampleInTrash }
                guard disk.deviceGeometry == expected else { throw LibraryDeviceGeometryError.stale }
                disk.deviceGeometry = (newValue?.isEmpty == false) ? newValue : nil
            }
        } catch let error as SampleRecordError {
            throw LibraryDeviceGeometryError.sampleUnreadable(error.localizedDescription)
        }
    }

    /// Atomically reads `sample.json`, appends any missing `keys` with empty dimensions (so Sample
    /// defaults apply), and writes back under the record lock. Returns the canonical names added.
    func addMissingDevicesIfNeeded(
        _ keys: [SampleDeviceKey],
        sampleUID: String,
        rootURL: URL
    ) throws -> [String] {
        guard !keys.isEmpty else { return [] }
        var added: [String] = []
        let sampleURL = libraryStore.v2SampleDirectoryURL(rootURL, sampleUID: sampleUID)
        do {
            try libraryStore.sampleRecords.change(in: sampleURL) { disk in
                guard disk.deletedAt == nil else { throw LibraryDeviceGeometryError.sampleInTrash }
                var table = disk.deviceGeometry ?? SampleDeviceGeometry()
                for key in keys where table.row(for: key) == nil {
                    table.devices.append(SampleDeviceGeometry.Device(angleDeg: key.angleDeg, number: key.number))
                    added.append(key.canonical)
                }
                guard !added.isEmpty else { return }
                if let problem = table.problem { throw LibraryDeviceGeometryError.invalid(problem) }
                disk.deviceGeometry = table
            }
        } catch let error as SampleRecordError {
            throw LibraryDeviceGeometryError.sampleUnreadable(error.localizedDescription)
        }
        return added
    }

    /// The Sample's table as saved on disk (`nil` = it has none). Unreadable or missing files are reported, never read as "none".
    static func read(sampleUID: String, rootURL: URL, libraryStore: LibraryStore) throws -> SampleDeviceGeometry? {
        do {
            return try libraryStore.sampleRecords.read(in: libraryStore.v2SampleDirectoryURL(rootURL, sampleUID: sampleUID)).deviceGeometry
        } catch {
            throw LibraryDeviceGeometryError.sampleUnreadable(error.localizedDescription)
        }
    }
}
