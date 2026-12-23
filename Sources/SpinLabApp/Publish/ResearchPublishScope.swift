import Foundation
import SpinLabCore

/// The researcher's explicit, separate authorization to publish research topics to one private site (#666 part F, #710):
/// which remote and branch of the web repository, which site address, who may read it, and which topics of which
/// Library. It lives in SpinLab's own data folder (or the isolated config folder), never in a Library or web repository,
/// and nothing widens it by itself: agents may only leave a pending request (`topics publish-scope set`), and only a
/// person confirming it inside SpinLab's Publish page sets `confirmedByPerson = true`. An authorization recorded before
/// this field existed (`confirmedByPerson == nil`) counts as not confirmed.
struct ResearchPublishScope: Codable, Equatable, Sendable {
    static let schemaName = "spinlab.research-publish-scope/v1"
    var schema = ResearchPublishScope.schemaName
    var libraryID: String
    var remote: String
    var branch: String
    var site: String
    var audience: String
    /// true: every topic of this Library; false: only `topicIDs`.
    var allTopics: Bool
    var topicIDs: [String]
    var authorizedAt: String
    /// Must be `true` for any publish to proceed. Optional so pre-#724 records decode as unconfirmed (`nil`).
    var confirmedByPerson: Bool? = nil

    var isConfirmedByPerson: Bool { confirmedByPerson == true }

    func covers(topicID: String) -> Bool { allTopics || topicIDs.contains(topicID) }

    var target: ResearchSyncTarget { ResearchSyncTarget(remote: remote, branch: branch, site: site) }
}

/// Where a topic was sent and checked. A verification holds for this target only, not for one authorized later (#742).
struct ResearchSyncTarget: Codable, Equatable, Sendable {
    var remote: String
    var branch: String
    var site: String
}

/// A waiting request created by `topics publish-scope set`. Nothing is sent until a person confirms it
/// in SpinLab's Publish page (or, in isolated launches only, via `topics publish-scope confirm-isolated`).
struct ResearchPublishScopeRequest: Codable, Equatable, Identifiable, Sendable {
    static let schemaName = "spinlab.research-publish-scope-request/v1"
    var schema = ResearchPublishScopeRequest.schemaName
    var libraryID: String
    var remote: String
    var branch: String
    var site: String
    var audience: String
    var allTopics: Bool
    var topicIDs: [String]
    var requestedAt: String

    var id: String {
        "\(requestedAt)|\(libraryID)|\(remote)|\(branch)|\(site)|\(audience)|\(allTopics ? "*" : topicIDs.joined(separator: ","))"
    }

    func asConfirmedScope(at stamp: String) -> ResearchPublishScope {
        ResearchPublishScope(
            libraryID: libraryID,
            remote: remote,
            branch: branch,
            site: site,
            audience: audience,
            allTopics: allTopics,
            topicIDs: topicIDs,
            authorizedAt: stamp,
            confirmedByPerson: true
        )
    }
}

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

/// Plain checks of the words an authorization is made of. A value that cannot be told safe is refused.
enum ResearchPublishScopeRules {
    /// A remote git URL or path. No option-like text, no sign-in part in an http(s) address (credentials stay in git's own helper).
    static func remoteProblem(_ remote: String) -> String? {
        if remote.isEmpty || remote.hasPrefix("-") || remote.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return "--remote must be one git remote address without spaces."
        }
        if remote.range(of: "^https?://[^/]*@", options: [.regularExpression, .caseInsensitive]) != nil {
            return "--remote may not contain a user name, password or token; let git's own credential helper hold it."
        }
        return nil
    }

    static func branchProblem(_ branch: String) -> String? {
        if branch.range(of: "^[A-Za-z0-9][A-Za-z0-9._/-]*$", options: .regularExpression) == nil || branch.contains("..") {
            return "--branch must be a plain branch name."
        }
        return nil
    }

    static func isLoopback(_ url: URL) -> Bool { ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "") }

    /// https, or http for a local test site only; no credentials; a host.
    static func siteProblem(_ site: String) -> String? {
        guard let url = URL(string: site), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            return "--site must be a site address such as https://example.com/ (no sign-in details, query or fragment)."
        }
        if scheme == "https" || (scheme == "http" && isLoopback(url)) { return nil }
        return "--site must start with https:// (http:// is accepted only for a local test site)."
    }

    /// The local folder a remote names, when it names one (a path or file://); nil for a network address.
    static func localRemoteURL(_ remote: String) -> URL? {
        if remote.hasPrefix("/") { return URL(fileURLWithPath: remote) }
        if remote.hasPrefix("file://"), let url = URL(string: remote) { return URL(fileURLWithPath: url.path) }
        return nil
    }

    /// An isolated launch can use a repository, remote and site of its own folders only.
    static func isolationProblem(
        remote: String, site: String, webRepo: URL?, isolation: IsolatedLaunch.Configuration?
    ) -> String? {
        guard let isolation else { return nil }
        guard let local = localRemoteURL(remote), isolation.authorizes(local) else {
            return "Isolated test mode: the remote must be a repository inside the isolated folders."
        }
        if let webRepo, !isolation.authorizes(webRepo) { return "Isolated test mode: the web repository must be inside the isolated folders." }
        if let url = URL(string: site), !isLoopback(url) { return "Isolated test mode: the site must be a local test site." }
        return nil
    }
}
