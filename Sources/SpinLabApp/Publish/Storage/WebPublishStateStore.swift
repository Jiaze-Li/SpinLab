import Foundation
import SpinLabCore

/// Reads and writes the one record of the whole-site publish (`web_publish_state.json` in SpinLab's own data
/// folder), shared by the open app and the background run.
struct WebPublishStateStore: Sendable {
    var url: URL = AppInternalPaths().appSupportDirectoryURL.appending(path: "web_publish_state.json")

    /// The record of this Library and Web Repository; an empty one when there is none, or when it cannot be read
    /// (the next publish then writes it again).
    func load(libraryRoot: URL, webRepo: URL) -> WebPublishState {
        let empty = WebPublishState(libraryRoot: libraryRoot.path, webRepo: webRepo.path)
        guard FileManager.default.fileExists(atPath: url.path) else { return empty }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let state = try decoder.decode(WebPublishState.self, from: Data(contentsOf: url))
            return state.schema == empty.schema && state.libraryRoot == empty.libraryRoot && state.webRepo == empty.webRepo ? state : empty
        } catch {
            AppLogger.shared.warning(.library, "Web publish record not readable", metadata: ["error": error.localizedDescription])
            return empty
        }
    }

    func save(_ state: WebPublishState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(state).write(to: url, options: .atomic)
    }
}
