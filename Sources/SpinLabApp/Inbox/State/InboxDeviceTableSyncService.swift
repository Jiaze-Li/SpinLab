import Foundation
import SpinLabCore

/// Auto-adds newly observed devices to a Sample's `deviceGeometry` table on V2 import (#407).
struct InboxDeviceTableSyncService {
    func autoAddNewDevicesIfNeeded(
        deviceNames: [String],
        sampleUID: String,
        libraryStore: LibraryStore,
        libraryRootURL: URL
    ) -> [String] {
        var uniqueKeys: [SampleDeviceKey] = []
        for raw in deviceNames {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let key = SampleDeviceKey(conditionText: trimmed),
                  !uniqueKeys.contains(key) else {
                continue
            }
            uniqueKeys.append(key)
        }
        guard !uniqueKeys.isEmpty else { return [] }

        let sampleJSONURL = libraryStore.v2SampleDirectoryURL(libraryRootURL, sampleUID: sampleUID)
            .appending(path: "sample.json")
        guard let sample = libraryStore.decodeSample(from: sampleJSONURL) else {
            return []
        }
        let currentTable = sample.deviceGeometry
        var updatedTable = currentTable ?? SampleDeviceGeometry()
        var added: [String] = []
        for key in uniqueKeys where updatedTable.row(for: key) == nil {
            updatedTable.devices.append(SampleDeviceGeometry.Device(angleDeg: key.angleDeg, number: key.number))
            added.append(key.canonical)
        }
        guard !added.isEmpty else { return [] }
        do {
            try LibraryDeviceGeometryService(libraryStore: libraryStore).set(
                updatedTable,
                expected: currentTable,
                sample: sample,
                rootURL: libraryRootURL
            )
            return added
        } catch {
            AppLogger.shared.warning(.import, "Auto-add device to Sample \(sampleUID) failed: \(error.localizedDescription)")
            return []
        }
    }
}

/// Formats the user-visible Inbox apply summary including newly added devices (#407).
enum InboxApplySummaryFormatter {
    static func summary(appliedCount: Int, skippedCount: Int, failedCount: Int = 0, addedDevices: [String]) -> String {
        var parts = ["Applied \(appliedCount)"]
        if skippedCount > 0 { parts.append("skipped \(skippedCount)") }
        if failedCount > 0 { parts.append("failed \(failedCount)") }
        parts.append(contentsOf: addedDevices.map { "new device \($0)" })
        return parts.joined(separator: " · ")
    }

    static func partialErrorDetail(appliedCount: Int, skippedCount: Int, failedCount: Int, addedDevices: [String]) -> String {
        let notes = addedDevices.map { "new device \($0)" }.joined(separator: " ")
        return "Applied \(appliedCount), skipped \(skippedCount) existing, failed \(failedCount).\(notes.isEmpty ? "" : " " + notes)"
    }
}
