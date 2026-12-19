import Foundation

extension InboxAgentMeasurementScanner.ScannedFile {
    /// The plan's entry for this file: its bytes are hashed when it is on this Mac, so a later run can check that it
    /// still has the planned bytes. The agent CLI's preview and the Inbox page's discard plan both use this.
    var plannedEntry: InboxAgentPreview.FileEntry {
        var entry = InboxAgentPreview.FileEntry(path: relativePath, role: role, bytes: bytes, state: state.rawValue, sha256: nil, discard: discard)
        guard state == .local else { return entry }
        do {
            entry.sha256 = AssetHashing.sha256Hex(try Data(contentsOf: url, options: .mappedIfSafe))
        } catch {
            entry.state = InboxAgentFileProbe.State.unreadable.rawValue
        }
        return entry
    }
}

extension InboxAgentMeasurementScanner.Scan {
    /// Every file the scan marked for discarding (#638): the files of empty measurements and the stray logs.
    var discardedFiles: [InboxAgentMeasurementScanner.ScannedFile] {
        (measurements.flatMap(\.files) + otherFiles).filter { $0.discard != nil }
    }
}
