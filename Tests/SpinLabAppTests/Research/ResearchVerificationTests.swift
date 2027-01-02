import Foundation
import Testing
@testable import SpinLabApp

struct ResearchVerificationTests {
    @Test func onlyConfirmedPhoneOriginReadsToken() throws {
        final class Store: PhoneAccessTokenProviding {
            var reads = 0
            func token() -> PhoneAccessToken? {
                reads += 1
                return PhoneAccessToken(clientId: "synthetic-id", clientSecret: "synthetic-secret")
            }
        }
        let store = Store()
        let origin = URLSessionPhoneOperationTransport.defaultSiteURL.absoluteString
        for site in [origin + ".example.org", origin + ":8443", origin + "@example.org", origin + "/path",
                     origin.replacingOccurrences(of: "https:", with: "http:")] {
            #expect(try ResearchTopicPublisher.accessInput(site: site, confirmed: true, store: store) == nil)
        }
        #expect(try ResearchTopicPublisher.accessInput(site: origin, confirmed: false, store: store) == nil)
        #expect(store.reads == 0)
        let data = try #require(try ResearchTopicPublisher.accessInput(site: origin + "/", confirmed: true, store: store))
        let input = try JSONDecoder().decode([String: String].self, from: data)
        #expect(input == ["id": "synthetic-id", "secret": "synthetic-secret", "site": origin])
    }

    @Test func verifyOnlyNeverNeedsRemoteAndRetriesAfterAccessRestored() throws {
        let site = try ResearchTopicSyncTests.LocalSite()
        defer { site.cleanup() }
        try site.authorize()
        let draft = try site.writeDraft(site.f.week1())
        let sent = try site.submit(draftURL: draft)
        let topic = try #require(sent.result.topicID)
        let update = try #require(sent.result.updateID)
        let store = ResearchTopicSyncStore(directory: site.publishDirectory)
        let first = try #require(try store.record(for: topic))
        #expect(first.syncState == .pageReadable, "\(first.lastError ?? "no reason recorded")")
        // Any attempt to use git or redeploy would now fail.
        try FileManager.default.moveItem(at: site.remote, to: site.root.appending(path: "offline.git"))
        func verify(_ id: String) throws -> ResearchPublishResult {
            let args = ["SpinLab", "--inbox-agent", "topics", "publish", "--topic", topic, "--verify-only", id,
                        "--library", site.f.root.path]
            let output = try InboxAgentCommandLine.run(command: "topics", arguments: args, environment: site.environment())
            return try JSONDecoder().decode(ResearchPublishResult.self, from: Data(try #require(output.output).utf8))
        }
        #expect(try verify("wrong_update").state == "refused")
        let file = site.siteDir.appending(path: "research/\(topic)/updates/\(update)/update.json")
        let original = try Data(contentsOf: file)
        try Data("<html>Sign in</html>".utf8).write(to: file)
        let denied = try verify(update)
        #expect(denied.accessDenied == true)
        #expect(denied.syncState == .pushed)
        #expect(try store.pendingTopics(for: first.libraryID).isEmpty)
        try original.write(to: file)
        let restored = try verify(update)
        #expect(restored.changed == false)
        #expect(restored.syncState == .pageReadable, "\(restored.reason ?? "no reason given")")
        #expect(try store.record(for: topic)?.pageReadableVerified == true)
        try site.clearAuthorization()
        #expect(try verify(update).state == "localOnly")
    }
}
