import AppKit
import SwiftUI
import Testing
import Vision
@testable import SpinLabApp
@testable import SpinLabCore

@MainActor
@Suite("Publish page offline rendering", .serialized, .rulesGlobalState)
struct PublishPageViewTests {
    private static let pagesOutputDir = URL(fileURLWithPath: "/Users/jack/.claude/jobs/f5de1b2c/tmp/pr724/pages", isDirectory: true)

    private struct RenderedInspection {
        let size: CGSize
        let recognizedText: String

        func contains(_ substring: String) -> Bool {
            let normalize: (String) -> String = { $0.replacingOccurrences(of: "–", with: "-") }
            return normalize(recognizedText).localizedCaseInsensitiveContains(normalize(substring))
        }
    }

    private func renderAndInspect<V: View>(_ view: V, name: String, height: CGFloat = 980) throws -> RenderedInspection {
        let wrapped = view
            .frame(width: 760, height: height, alignment: .topLeading)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: wrapped)
        host.frame = NSRect(x: 0, y: 0, width: 760, height: height)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()

        // Write PNG for offline visual inspection (not GUI acceptance).
        try FileManager.default.createDirectory(at: Self.pagesOutputDir, withIntermediateDirectories: true)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            return RenderedInspection(size: host.fittingSize, recognizedText: "")
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            return RenderedInspection(size: host.fittingSize, recognizedText: "")
        }
        try png.write(to: Self.pagesOutputDir.appending(path: "\(name).png"), options: .atomic)

        // Read the actual rendered pixels via Vision OCR so assertions verify what is visibly drawn.
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(data: png, options: [:])
        try handler.perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return RenderedInspection(size: host.fittingSize, recognizedText: lines.joined(separator: "\n"))
    }

    private func makeState(
        libraryRootPath: String,
        publishDir: URL,
        outcome: PublishOutcome = .idle
    ) -> SpinLabAppState {
        var env = AppEnvironment.live()
        env.webLibraryPublisher = PublishFeatureStoreTests.GatedPublisher(exitCode: 0, lines: [])
        let state = SpinLabAppState(environment: env)
        state.publish.validatePathsOnDisk = false
        state.library.librarySettings.rootPath = libraryRootPath
        state.library.librarySettings.webLibraryRepoPath = "/synthetic/web-repo"
        state.publish.researchPublishDirectory = publishDir
        state.publish.refreshResearchStatus()
        if case .failed(_, let summary) = outcome {
            state.publish.begin(trigger: .manual, libraryRootPath: libraryRootPath, webRepoPath: "/synthetic/web-repo")
            state.publish.fail(launchSummary: summary)
        }
        return state
    }

    @Test("PublishPrimaryView renders cleanly with expected texts and buttons across all 5 states and sheets")
    func rendersFiveStates() throws {
        let fixture = try ResearchTopicFixture.make()
        defer { fixture.cleanup() }
        let libraryID = "lib-\(UUID().uuidString.lowercased())"
        let identity = fixture.root.appending(path: LibraryIdentityService.relativePath)
        try FileManager.default.createDirectory(at: identity.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(LibraryIdentityRecord(
            schemaVersion: 1,
            libraryId: libraryID,
            createdAt: "2026-01-01T00:00:00Z"
        )).write(to: identity)
        let service = fixture.service()
        let fig = try fixture.figureFolder(sampleUID: fixture.uids[0], datasetID: fixture.datasetIDs[0])
        let saved = try service.save(draft: fixture.week1(), figuresFolder: fig)
        let topicID = try #require(saved.topicID)
        let updateID = try #require(saved.updateID)

        let baseDir = fixture.root.appending(path: "render-states", directoryHint: .isDirectory)
        let confirmedScope = ResearchPublishScope(
            libraryID: libraryID,
            remote: "/synthetic/remote.git",
            branch: "main",
            site: "https://example.com/",
            audience: "Research group only",
            allTopics: true,
            topicIDs: [],
            authorizedAt: "2026-12-20T07:00:00Z",
            confirmedByPerson: true
        )
        let pendingRequest = ResearchPublishScopeRequest(
            libraryID: libraryID,
            remote: "/synthetic/remote.git",
            branch: "main",
            site: "https://example.com/",
            audience: "Research group only",
            allTopics: false,
            topicIDs: [topicID],
            requestedAt: "2026-12-20T07:10:00Z"
        )

        // 1. Nothing set (no authorization, no request, topic has no sync record)
        let dir1 = baseDir.appending(path: "s1-nothing", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        let s1 = makeState(libraryRootPath: fixture.root.path, publishDir: dir1)
        let r1 = try renderAndInspect(PublishPrimaryView().environment(\.appContext, s1), name: "01-nothing-set")
        #expect(r1.size.width > 0 && r1.size.height > 0)
        #expect(r1.contains("Not authorized"))
        #expect(!r1.contains("Revoke authorization"))
        #expect(!r1.contains("Review request..."))

        // 2. Request waiting
        let dir2 = baseDir.appending(path: "s2-waiting", directoryHint: .isDirectory)
        try ResearchPublishScopeStore(directory: dir2).savePendingRequest(pendingRequest)
        let s2 = makeState(libraryRootPath: fixture.root.path, publishDir: dir2)
        let r2 = try renderAndInspect(PublishPrimaryView().environment(\.appContext, s2), name: "02-request-waiting")
        #expect(r2.contains("Authorization request waiting for your confirmation"))
        #expect(r2.contains("web pages needed to show them"))
        #expect(r2.contains("Review request..."))
        #expect(r2.contains("Dismiss request"))
        #expect(!r2.contains("Revoke authorization"))

        // 3. Authorized and synced
        let dir3 = baseDir.appending(path: "s3-synced", directoryHint: .isDirectory)
        try ResearchPublishScopeStore(directory: dir3).save(confirmedScope)
        try ResearchTopicSyncStore(directory: dir3).update(topicID: topicID, libraryID: libraryID, initialUpdateID: updateID) { rec in
            rec.latestUpdateID = updateID
            rec.syncedUpdateID = updateID
            rec.eligibleUpdateIDs = [updateID]
            rec.syncState = .onlineDataMatches
            rec.pageReadableVerified = false
            rec.syncedAt = "2026-12-20T07:05:00Z"
            rec.topicLink = "https://example.com/topics.html?topic=\(topicID)"
        }
        let s3 = makeState(libraryRootPath: fixture.root.path, publishDir: dir3)
        let r3 = try renderAndInspect(PublishPrimaryView().environment(\.appContext, s3), name: "03-authorized-synced")
        #expect(r3.contains("Authorized by you"))
        #expect(r3.contains("Revoke authorization"))
        #expect(r3.contains("Online data matches"))
        #expect(r3.contains("Page readable: not verified."))
        #expect(r3.contains("Open page"))
        #expect(!r3.contains("Review request..."))
        #expect(!r3.contains("Release..."))

        // 4. Failed
        let dir4 = baseDir.appending(path: "s4-failed", directoryHint: .isDirectory)
        try ResearchPublishScopeStore(directory: dir4).save(confirmedScope)
        try ResearchTopicSyncStore(directory: dir4).update(topicID: topicID, libraryID: libraryID, initialUpdateID: updateID) { rec in
            rec.latestUpdateID = updateID
            rec.eligibleUpdateIDs = [updateID]
            rec.pendingUpdateID = updateID
            rec.syncState = .syncPending
            rec.lastError = "Remote repository is offline."
            rec.lastAttemptAt = "2026-12-20T07:15:00Z"
        }
        let s4 = makeState(libraryRootPath: fixture.root.path, publishDir: dir4, outcome: .failed(stage: .launch, summary: "Remote offline"))
        let r4 = try renderAndInspect(PublishPrimaryView().environment(\.appContext, s4), name: "04-failed")
        #expect(r4.contains("Publish failed"))
        #expect(r4.contains("Remote repository is offline."))
        #expect(r4.contains("Retry"))
        #expect(!r4.contains("Release..."))

        // 5. Held back / unseen without sync record
        let dir5 = baseDir.appending(path: "s5-held", directoryHint: .isDirectory)
        try ResearchPublishScopeStore(directory: dir5).save(confirmedScope)
        let s5 = makeState(libraryRootPath: fixture.root.path, publishDir: dir5)
        let r5 = try renderAndInspect(PublishPrimaryView().environment(\.appContext, s5), name: "05-held-back")
        #expect(r5.contains("Kept on this Mac"))
        #expect(r5.contains("Release..."))
        #expect(r5.contains("without any sync record"))

        // Sheets
        let topicRows = s3.publish.researchTopicRows
        let confirmMatch = try renderAndInspect(
            ConfirmScopeRequestSheet(
                request: pendingRequest,
                openLibraryID: libraryID,
                topicRows: topicRows,
                onCancel: {},
                onConfirm: {}
            ),
            name: "06-sheet-confirm-request",
            height: 520
        )
        #expect(confirmMatch.contains("Confirm Research Publish Authorization"))
        #expect(confirmMatch.contains("web pages needed to show them"))
        #expect(confirmMatch.contains("Confirm authorization"))
        #expect(!confirmMatch.contains("different Library"))

        let confirmMismatch = try renderAndInspect(
            ConfirmScopeRequestSheet(
                request: pendingRequest,
                openLibraryID: "lib-other",
                topicRows: topicRows,
                onCancel: {},
                onConfirm: {}
            ),
            name: "07-sheet-confirm-wrong-library",
            height: 520
        )
        #expect(confirmMismatch.contains("different Library"))

        let heldRow = try #require(s5.publish.researchTopicRows.first { $0.id == topicID })
        let releaseRender = try renderAndInspect(
            ReleaseHeldUpdatesSheet(
                topic: heldRow,
                scope: confirmedScope,
                onCancel: {},
                onRelease: {}
            ),
            name: "08-sheet-release-held",
            height: 520
        )
        #expect(releaseRender.contains("Release Held-Back Updates"))
        #expect(releaseRender.contains(fixture.week1().title))
        #expect(releaseRender.contains("Judgement:"))
        #expect(releaseRender.contains("Figures:"))
        #expect(releaseRender.contains("Release and sync"))
    }
}
