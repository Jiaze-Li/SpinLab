import Foundation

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
