import Foundation
import SpinLabCore

/// Reads and appends Sample and Batch change-history JSON logs inside a Library.
struct LibraryChangeLogStore {
    let store: LibraryStore

    /// The Sample's history, newest first. A history that cannot be read is an error, never an empty one.
    func sampleChangeLog(for sample: LibrarySample, rootURL: URL) throws -> [LibrarySampleChangeLogEntry] {
        let sampleURL = store.drawerRootURL(for: sample, rootURL: rootURL)
        return try readChangeLog(at: sampleChangeLogURL(sampleURL: sampleURL)).sorted { $0.changedAt > $1.changedAt }
    }

    /// Adds a saved change to the Sample's history and to its Batch's. The Sample is already stored, so a history
    /// that cannot be written does not undo the save: the failure is logged and returned for the user (`nil`: none).
    /// A history that cannot be read is left as it is.
    func recordSampleChange(from previous: LibrarySample, to updated: LibrarySample, source: String, sampleURL: URL, rootURL: URL) -> String? {
        let changes = sampleChangeItems(old: previous, new: updated)
        guard !changes.isEmpty else { return nil }
        let entry = LibrarySampleChangeLogEntry(
            id: UUID(), sampleId: updated.id, batchId: updated.batchId, changedAt: .now, source: source, changes: changes
        )
        var failures: [String] = []
        for (name, url) in [
            ("Sample history", sampleChangeLogURL(sampleURL: sampleURL)),
            ("Batch history", batchEditLogURL(batchURL: store.resolvedBatchDirectoryURL(rootURL, batchID: updated.batchId)))
        ] {
            do {
                try store.writeJSONChecked(try readChangeLog(at: url) + [entry], to: url)
            } catch {
                store.logger.error(.library, "Failed to record a saved change", metadata: ["path": url.path, "reason": error.localizedDescription])
                failures.append("\(name): \(error.localizedDescription)")
            }
        }
        return failures.isEmpty ? nil : "The Sample is saved, but this change could not be added to its history. " + failures.joined(separator: " ")
    }

    private func readChangeLog(at url: URL) throws -> [LibrarySampleChangeLogEntry] {
        guard store.fileManager.fileExists(atPath: url.path) else { return [] }
        let decoder = LibraryJSON.decoder()
        return try decoder.decode([LibrarySampleChangeLogEntry].self, from: Data(contentsOf: url))
    }

    func sampleChangeLogURL(sampleURL: URL) -> URL {
        sampleURL.appending(path: "sample_change_log.json")
    }

    func batchEditLogURL(batchURL: URL) -> URL {
        batchURL.appending(path: "edit_log.json")
    }

    func sampleChangeItems(old: LibrarySample, new: LibrarySample) -> [LibrarySampleChangeLogItem] {
        var items: [LibrarySampleChangeLogItem] = []

        addChange("displayName", old: old.displayName, new: new.displayName, into: &items)
        addChange("substrateRaw", old: old.substrateRaw, new: new.substrateRaw, into: &items)
        addChange("substrateDisplay", old: old.substrateDisplay, new: new.substrateDisplay, into: &items)
        addChange("substrateTags", old: old.substrateTags.joined(separator: ", "), new: new.substrateTags.joined(separator: ", "), into: &items)
        addChange("substrateTokens", old: old.substrateTokens.joined(separator: ", "), new: new.substrateTokens.joined(separator: ", "), into: &items)

        let metadataKeys = Set(old.metadata.keys).union(new.metadata.keys).sorted()
        for key in metadataKeys {
            addChange("metadata.\(key)", old: old.metadata[key], new: new.metadata[key], into: &items)
        }

        let numericKeys = Set(old.numericDisplay.keys).union(new.numericDisplay.keys).sorted()
        for key in numericKeys {
            addChange("numeric.\(key)", old: old.numericDisplay[key], new: new.numericDisplay[key], into: &items)
        }

        return items
    }

    func addChange(
        _ key: String,
        old oldValue: String?,
        new newValue: String?,
        into items: inout [LibrarySampleChangeLogItem]
    ) {
        let normalizedOld = normalizedLogValue(oldValue)
        let normalizedNew = normalizedLogValue(newValue)
        guard normalizedOld != normalizedNew else {
            return
        }
        items.append(
            LibrarySampleChangeLogItem(
                key: key,
                oldValue: normalizedOld,
                newValue: normalizedNew
            )
        )
    }

    func normalizedLogValue(_ value: String?) -> String? {
        guard let value else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
