import Foundation
import SpinLabCore

enum ResearchStoreError: LocalizedError, Equatable {
    case damaged(String)
    var errorDescription: String? {
        switch self {
        case let .damaged(reason): return "Research topic records are damaged: \(reason). Nothing was changed; restore from a backup or fix the file."
        }
    }
}

/// Where a test may stop a save to prove that an interrupted save leaves no half update visible.
enum ResearchStoreFaultPoint: Equatable, Sendable { case afterStaging, afterUpdateMoved }

/// Disk layout of Research Topics inside a V2 Library:
///
///     records/research/<topicID>/topic.json
///     records/research/<topicID>/updates/<updateID>/update.json
///     records/research/<topicID>/updates/<updateID>/figures/<figureID>.png + <figureID>.json
///
/// An update is written whole into a hidden `.partial-…` folder and renamed into place, so a folder that is visible is
/// complete and is never touched again. `topic.json` lists the updates in order; it is the only file that changes after
/// creation. Readers throw on anything unreadable (K13) and never turn it into an empty list.
struct ResearchTopicStore {
    static let folderName = "research"

    let rootURL: URL
    var fileManager: FileManager = .default
    var faultHook: ((ResearchStoreFaultPoint) throws -> Void)?

    var researchURL: URL { rootURL.appending(path: "records/\(Self.folderName)", directoryHint: .isDirectory) }
    func topicURL(_ id: String) -> URL { researchURL.appending(path: id, directoryHint: .isDirectory) }
    func updateURL(topicID: String, updateID: String) -> URL {
        topicURL(topicID).appending(path: "updates/\(updateID)", directoryHint: .isDirectory)
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    // MARK: Read

    func topicIDs() throws -> [String] {
        guard fileManager.fileExists(atPath: researchURL.path) else { return [] }
        let names: [String]
        do { names = try fileManager.contentsOfDirectory(atPath: researchURL.path) } catch {
            throw ResearchStoreError.damaged("records/research cannot be read (\(error.localizedDescription))")
        }
        return names.filter { !$0.hasPrefix(".") }.sorted()
    }

    func loadTopic(_ id: String) throws -> ResearchTopic {
        let url = topicURL(id).appending(path: "topic.json")
        let topic: ResearchTopic = try decode(url, label: "records/research/\(id)/topic.json")
        guard topic.schema == ResearchContract.topicSchema, topic.id == id else {
            throw ResearchStoreError.damaged("records/research/\(id)/topic.json is not the topic \(id)")
        }
        return topic
    }

    func loadUpdate(topicID: String, updateID: String) throws -> ResearchUpdate {
        let label = "records/research/\(topicID)/updates/\(updateID)/update.json"
        let update: ResearchUpdate = try decode(updateURL(topicID: topicID, updateID: updateID).appending(path: "update.json"), label: label)
        guard update.schema == ResearchContract.updateSchema, update.id == updateID, update.topicID == topicID else {
            throw ResearchStoreError.damaged("\(label) is not the update \(updateID) of topic \(topicID)")
        }
        // A draft may leave a revision to SpinLab, a stored update may not: without it nobody can tell which data was used.
        for ref in update.evidence.flatMap(\.datasets) + update.figures.flatMap(\.datasets) where ref.revision == nil {
            throw ResearchStoreError.damaged("\(label) names Dataset \(ref.id) without its revision")
        }
        for figure in update.figures {
            for name in [figure.image, figure.data] {
                let file = updateURL(topicID: topicID, updateID: updateID).appending(path: name)
                guard Self.isInside(file, of: updateURL(topicID: topicID, updateID: updateID)), fileManager.fileExists(atPath: file.path) else {
                    throw ResearchStoreError.damaged("figure file \(name) of update \(updateID) is missing")
                }
            }
        }
        return update
    }

    /// The topic with its updates in order, every one read and checked (chain and ids).
    func load(_ topicID: String) throws -> (topic: ResearchTopic, updates: [ResearchUpdate]) {
        let topic = try loadTopic(topicID)
        var updates: [ResearchUpdate] = []
        for id in topic.updateIDs {
            let update = try loadUpdate(topicID: topicID, updateID: id)
            guard update.previousUpdateID == updates.last?.id else {
                throw ResearchStoreError.damaged("update \(id) of topic \(topicID) does not follow \(updates.last?.id ?? "the start")")
            }
            updates.append(update)
        }
        return (topic, updates)
    }

    func list() throws -> ResearchTopicList {
        var topics: [ResearchTopicSummary] = []
        for id in try topicIDs() {
            let (topic, updates) = try load(id)
            topics.append(ResearchTopicSummary(topic: topic, updates: updates))
        }
        return ResearchTopicList(topics: topics.sorted { ($0.updates.last?.createdAt ?? $0.createdAt) > ($1.updates.last?.createdAt ?? $1.createdAt) })
    }

    private func decode<T: Decodable>(_ url: URL, label: String) throws -> T {
        guard fileManager.fileExists(atPath: url.path) else { throw ResearchStoreError.damaged("\(label) is missing") }
        do { return try JSONDecoder().decode(T.self, from: Data(contentsOf: url)) } catch {
            throw ResearchStoreError.damaged("\(label) cannot be read (\(error.localizedDescription))")
        }
    }

    static func isInside(_ url: URL, of folder: URL) -> Bool {
        !url.pathComponents.contains("..") && canonicalPath(url).hasPrefix(canonicalPath(folder) + "/")
    }

    /// The path with links resolved through the part that exists. Foundation drops a `/private` prefix from a path that
    /// exists but keeps it on one that does not yet (a file about to be written), so a folder under `/private/var` and a
    /// file in it would otherwise never compare as inside.
    private static func canonicalPath(_ url: URL, fileManager: FileManager = .default) -> String {
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while !fileManager.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            tail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        return tail.reduce(existing.resolvingSymlinksInPath()) { $0.appending(path: $1) }.path
    }

    // MARK: Write (the caller holds the Library's write lease)

    /// Brings the topic to a consistent state before a save: removes hidden leftovers and lists a complete update that a
    /// crash left unlisted. Returns the files it wrote.
    /// Only folders named like an update ID are candidates; any other entry is returned as `foreign` and left alone.
    @discardableResult
    func recover(topicID: String) throws -> (written: [String], foreign: [String], relisted: [String], unchained: [String]) {
        let topic = try loadTopic(topicID)
        let updatesURL = topicURL(topicID).appending(path: "updates", directoryHint: .isDirectory)
        var written: [String] = []
        let names = try fileManager.contentsOfDirectory(atPath: updatesURL.path)
        for name in names where name.hasPrefix(".partial-") { try fileManager.removeItem(at: updatesURL.appending(path: name)) }
        var listed = topic.updateIDs
        let before = listed.count
        let visible = names.filter { !$0.hasPrefix(".") && !listed.contains($0) }
        var unlisted = visible.filter { Self.isUpdateID($0) }
        let foreign = visible.filter { !Self.isUpdateID($0) }
        while let next = try unlisted.first(where: { try loadUpdate(topicID: topicID, updateID: $0).previousUpdateID == listed.last }) {
            listed.append(next)
            unlisted.removeAll { $0 == next }
        }
        // Whatever is left was read successfully (an unreadable folder threw above) but does not continue the chain.
        if listed != topic.updateIDs {
            var repaired = topic
            repaired.updateIDs = listed
            try write(repaired, to: topicURL(topicID).appending(path: "topic.json"))
            written.append("records/research/\(topicID)/topic.json")
        }
        return (written, foreign, Array(listed.dropFirst(before)), unlisted)
    }

    static func isUpdateID(_ name: String) -> Bool { name.range(of: "^upd_[0-9a-f]{16}$", options: .regularExpression) != nil }

    /// Stores a new topic with its first update, or one more update on an existing topic. Returns the files written.
    func commit(
        update: ResearchUpdate, newTopic: ResearchTopic?, files: [String: Data]
    ) throws -> [String] {
        try LibraryWriteLease.shared.ensureWritable(researchURL)
        try fileManager.createDirectory(at: researchURL, withIntermediateDirectories: true)
        if let newTopic {
            let staging = researchURL.appending(path: ".partial-\(newTopic.id)", directoryHint: .isDirectory)
            if fileManager.fileExists(atPath: staging.path) { try fileManager.removeItem(at: staging) }
            do {
                try stage(update: update, files: files, in: staging.appending(path: "updates/\(update.id)", directoryHint: .isDirectory))
                try write(newTopic, to: staging.appending(path: "topic.json"))
                try faultHook?(.afterStaging)
                try fileManager.moveItem(at: staging, to: topicURL(newTopic.id))
            } catch {
                try discard(staging, after: error)
            }
        } else {
            var topic = try loadTopic(update.topicID)
            let updatesURL = topicURL(topic.id).appending(path: "updates", directoryHint: .isDirectory)
            let staging = updatesURL.appending(path: ".partial-\(update.id)", directoryHint: .isDirectory)
            if fileManager.fileExists(atPath: staging.path) { try fileManager.removeItem(at: staging) }
            do {
                try stage(update: update, files: files, in: staging)
                try faultHook?(.afterStaging)
                try fileManager.moveItem(at: staging, to: updateURL(topicID: topic.id, updateID: update.id))
            } catch {
                try discard(staging, after: error)
            }
            try faultHook?(.afterUpdateMoved)
            topic.updateIDs.append(update.id)
            try write(topic, to: topicURL(topic.id).appending(path: "topic.json"))
        }
        let base = "records/research/\(update.topicID)"
        return ["\(base)/topic.json", "\(base)/updates/\(update.id)/update.json"]
            + files.keys.sorted().map { "\(base)/updates/\(update.id)/\($0)" }
    }

    /// Removes a hidden staging folder after a failed write and rethrows the failure; a cleanup that fails too is said so.
    private func discard(_ staging: URL, after error: Error) throws -> Never {
        do { try fileManager.removeItem(at: staging) } catch {
            throw ResearchStoreError.damaged("a failed save left the hidden folder \(staging.lastPathComponent) and it could not be removed (\(error.localizedDescription)); it is ignored by readers")
        }
        throw error
    }

    private func stage(update: ResearchUpdate, files: [String: Data], in folder: URL) throws {
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in files {
            let url = folder.appending(path: name)
            guard Self.isInside(url, of: folder) else { throw ResearchStoreError.damaged("file name \(name) leaves the update folder") }
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try AtomicFileWriter.writeInExistingDirectory(data, to: url)
        }
        try write(update, to: folder.appending(path: "update.json"))
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try AtomicFileWriter.writeInExistingDirectory(Self.makeEncoder().encode(value), to: url)
    }
}
