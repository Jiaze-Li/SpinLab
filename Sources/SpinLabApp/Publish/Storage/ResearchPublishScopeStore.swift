import Foundation
import SpinLabCore

/// Reads and writes the authorization record and the waiting request in SpinLab's own data folder.
struct ResearchPublishScopeStore {
    let directory: URL
    var fileManager: FileManager = .default

    static let folderName = "research-publish"

    static func defaultDirectory(isolation: IsolatedLaunch.Configuration? = IsolatedLaunch.active, fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
        return AppInternalPaths.userDataDirectory(in: appSupport, isolation: isolation)
            .appending(path: folderName, directoryHint: .isDirectory)
    }

    var fileURL: URL { directory.appending(path: "scope.json") }
    var requestFileURL: URL { directory.appending(path: "pending-scope-request.json") }
    /// Where the publisher keeps its private clone and lock (derived, never authoritative).
    var workDirectory: URL { directory.appending(path: "work", directoryHint: .isDirectory) }

    /// nil when no record exists; throws when one exists and cannot be read (never treated as "no record").
    func load() throws -> ResearchPublishScope? {
        guard fileManager.fileExists(atPath: fileURL.path) else { return nil }
        let scope = try JSONDecoder().decode(ResearchPublishScope.self, from: Data(contentsOf: fileURL))
        guard scope.schema == ResearchPublishScope.schemaName else { throw AppError.validation("The publish authorization is not a \(ResearchPublishScope.schemaName) record.") }
        return scope
    }

    func save(_ scope: ResearchPublishScope) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = ResearchTopicStore.makeEncoder()
        try encoder.encode(scope).write(to: fileURL, options: .atomic)
    }

    func loadPendingRequest() throws -> ResearchPublishScopeRequest? {
        guard fileManager.fileExists(atPath: requestFileURL.path) else { return nil }
        let request = try JSONDecoder().decode(ResearchPublishScopeRequest.self, from: Data(contentsOf: requestFileURL))
        guard request.schema == ResearchPublishScopeRequest.schemaName else {
            throw AppError.validation("The pending publish authorization request is not a \(ResearchPublishScopeRequest.schemaName) record.")
        }
        return request
    }

    func savePendingRequest(_ request: ResearchPublishScopeRequest) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = ResearchTopicStore.makeEncoder()
        try encoder.encode(request).write(to: requestFileURL, options: .atomic)
    }

    @discardableResult
    func clearPendingRequest() throws -> Bool {
        guard fileManager.fileExists(atPath: requestFileURL.path) else { return false }
        try fileManager.removeItem(at: requestFileURL)
        return true
    }

    /// Promotes the waiting request to a confirmed authorization and removes the request file.
    /// When `expected` is provided, confirms only if the stored waiting request still matches it exactly;
    /// otherwise throws without authorizing anything.
    func confirmPendingRequest(
        matching expected: ResearchPublishScopeRequest? = nil,
        now: () -> Date = Date.init
    ) throws -> ResearchPublishScope {
        guard let request = try loadPendingRequest() else {
            throw AppError.validation("There is no waiting publish authorization request to confirm.")
        }
        if let expected, request != expected {
            throw AppError.validation("The waiting authorization request changed while you were reviewing it. Nothing was authorized. Review the updated request and confirm again.")
        }
        let scope = request.asConfirmedScope(at: ISO8601DateFormatter().string(from: now()))
        try save(scope)
        try clearPendingRequest()
        return scope
    }

    /// Returns whether a record was removed.
    @discardableResult
    func clear() throws -> Bool {
        guard fileManager.fileExists(atPath: fileURL.path) else { return false }
        try fileManager.removeItem(at: fileURL)
        return true
    }
}
