import Foundation
import SpinLabCore

/// Auto-adds newly observed devices to a Sample's `deviceGeometry` table on V2 import (#407).
struct InboxDeviceTableSyncService {
    func autoAddNewDevicesIfNeeded(
        deviceNames: [String],
        sampleUID: String,
        libraryStore: LibraryStore,
        libraryRootURL: URL
    ) -> (added: [String], warning: String?) {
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
        guard !uniqueKeys.isEmpty else { return ([], nil) }

        do {
            let added = try LibraryDeviceGeometryService(libraryStore: libraryStore).addMissingDevicesIfNeeded(
                uniqueKeys,
                sampleUID: sampleUID,
                rootURL: libraryRootURL
            )
            return (added, nil)
        } catch {
            let msg = "Could not add device (\(uniqueKeys.map(\.canonical).joined(separator: ", "))) to Sample \(sampleUID) device table: \(error.localizedDescription)"
            AppLogger.shared.warning(.import, msg)
            return ([], msg)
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
