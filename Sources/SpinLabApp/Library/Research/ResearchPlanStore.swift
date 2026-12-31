import CryptoKit
import Foundation
import SpinLabCore

/// One plan per Library. Each confirmed edit is one immutable Markdown file.
/// The directory listing is the index. A read never initializes a plan or publishes it.
struct ResearchPlanStore {
    struct Snapshot: Codable, Equatable {
        let revision: Int
        let markdown: String
    }

    enum Outcome { case saved, stale, invalid }

    let rootURL: URL
    private var directory: URL { rootURL.appending(path: "records/research-plan", directoryHint: .isDirectory) }

    func read(revision: Int? = nil) throws -> Snapshot {
        guard ResearchTopicStore.isInside(directory, of: rootURL) else {
            throw ResearchStoreError.damaged("Research Plan folder leaves the Library")
        }
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .filter { $0.pathExtension == "md" }
        } catch CocoaError.fileReadNoSuchFile { return Snapshot(revision: 0, markdown: "") }
        guard !files.isEmpty else { return Snapshot(revision: 0, markdown: "") }
        let index = revision ?? files.count
        guard index > 0, index <= files.count else { return Snapshot(revision: 0, markdown: "") }
        let matches = files.filter { $0.lastPathComponent.hasPrefix("\(index)-") }
        guard matches.count == 1, let url = matches.first, ResearchTopicStore.isInside(url, of: directory),
              try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]).isRegularFile == true,
              try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw ResearchStoreError.damaged("missing or ambiguous Research Plan revision \(index)")
        }
        let data = try Data(contentsOf: url)
        guard url.lastPathComponent == filename(index, data), let markdown = String(data: data, encoding: .utf8) else {
            throw ResearchStoreError.damaged("Research Plan revision \(index) changed outside SpinLab")
        }
        return Snapshot(revision: index, markdown: markdown)
    }

    /// Called under the same Library lease as other intake operations.
    func append(_ markdown: String, basedOn base: Int, lease: LibraryWriteLease) throws -> Outcome {
        guard base >= 0, base < 1_000_000_000, markdown.utf8.count <= 12 * 1024,
              !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .invalid }
        ResearchAssetLock.lock()
        defer { ResearchAssetLock.unlock() }
        guard lease.holdsWritableLease(for: rootURL), LibraryLayoutRouter.isSupported(rootPath: rootURL.path) else {
            throw AppError.validation("Research Plan needs the writable V2 Library.")
        }
        let current = try read()
        if base < current.revision {
            // A crash may leave a complete file before the operation journal was committed.
            let stored = try read(revision: base + 1)
            return stored.markdown.utf8.elementsEqual(markdown.utf8) ? .saved : .stale
        }
        guard base == current.revision else { return .stale }
        let data = Data(markdown.utf8)
        let url = directory.appending(path: filename(base + 1, data))
        try AtomicFileWriter().write(data, to: url)
        return .saved
    }

    private func filename(_ index: Int, _ data: Data) -> String {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "\(index)-\(digest).md"
    }
}
