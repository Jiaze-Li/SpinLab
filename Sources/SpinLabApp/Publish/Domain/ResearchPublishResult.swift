import Foundation

/// What `topics publish` prints (#666 part F). `state` tells the stages apart:
/// `localOnly` (nothing left this machine: no authorization, or it does not match), `savedLocally` (the Library has the
/// topic; sending is unfinished: offline, rejected, interrupted), `pushed` (the remote has the commit; the site is not
/// confirmed), `pageVerified` (the site serves this update, compared by content digest), `refused` (a check failed).
struct ResearchPublishResult: Codable, Equatable, Sendable {
    static let schemaName = "spinlab.research-publish/v1"
    var schema = ResearchPublishResult.schemaName
    var state: String
    var topicID: String?
    var updateID: String?
    var topicLink: String?
    var updateLink: String?
    var changed: Bool?
    var commit: String?
    var reason: String?
    var problems: [String] = []
    /// What this Mac lacks when running the same command again will not help (the publish helper, a system tool).
    var missing: String?
    var accessDenied: Bool? = nil
    /// Unified sync state (#710) and page-readability status (#711: `"readable"`, `"notReadable"`, `"notVerified"`).
    var syncState: ResearchSyncState? = nil
    var pageReadable: String? = nil
    /// Files changed by this publish commit (topic files + any upgraded research page files).
    var changedFiles: [String]? = nil
    /// Standalone research web page upgrade summary (#711).
    var pageUpgrade: PageUpgrade? = nil
    /// Where verification ran (#711): local rendering, isolated site, and real phone (not verified).
    var checkedWhere: CheckedWhere? = nil
    /// Structured reason when `state == "localOnly"`, so callers do not match words in `reason`.
    var holdReason: ResearchSyncHoldReason? = nil

    struct PageUpgrade: Codable, Equatable, Sendable {
        var state: String
        var localVersion: Int?
        var siteVersion: Int?
        var changedFiles: [String]? = nil
        var reason: String?
    }

    struct CheckedWhere: Codable, Equatable, Sendable {
        var localRendering: String
        var isolatedSite: String
        var realPhone: String
    }

    /// Exit code rule (backward-compatible with old callers):
    /// 0: online `update.json` matches SHA-256 (`pageVerified`); check `pageReadable` / `syncState` for rendered readability.
    /// 1: pushed to remote, online data not yet confirmed (`pushed`).
    /// 3: `localOnly`, `savedLocally`, or `refused`.
    var exitCode: Int32 { state == "pageVerified" ? 0 : state == "pushed" ? 1 : 3 }
}
