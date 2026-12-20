import AppKit
import SwiftUI
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@MainActor
@Suite("Publish page offline rendering", .serialized, .rulesGlobalState)
struct PublishPageViewTests {
    private func renderSize<V: View>(_ view: V) -> CGSize {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 900)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    private func makeState(snapshot: PublishResearchSnapshot, outcome: PublishOutcome = .idle) -> SpinLabAppState {
        var env = AppEnvironment.live()
        env.webLibraryPublisher = PublishFeatureStoreTests.GatedPublisher(exitCode: 0, lines: [])
        let state = SpinLabAppState(environment: env)
        state.publish.validatePathsOnDisk = false
        state.publish.applyResearchSnapshot(snapshot)
        if case .failed(_, let summary) = outcome {
            state.publish.begin(trigger: .manual, libraryRootPath: "/synthetic/lib", webRepoPath: "/synthetic/web")
            state.publish.fail(launchSummary: summary)
        }
        return state
    }

    @Test("PublishPrimaryView renders cleanly across all 5 main states")
    func rendersFiveStates() {
        let confirmedScope = ResearchPublishScope(
            libraryID: "lib-synth",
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
            libraryID: "lib-synth",
            remote: "/synthetic/remote.git",
            branch: "main",
            site: "https://example.com/",
            audience: "Research group only",
            allTopics: false,
            topicIDs: ["top_demo"],
            requestedAt: "2026-12-20T07:10:00Z"
        )
        let syncedRow = PublishResearchTopicRow(
            id: "top_demo",
            title: "Angular response study",
            latestUpdateID: "upd_1",
            syncState: .onlineDataMatches,
            pageReadableVerified: false,
            holdReason: nil,
            statusReason: nil,
            lastAttemptAt: "2026-12-20T07:05:00Z",
            syncedAt: "2026-12-20T07:05:00Z",
            topicLink: "https://example.com/topics.html?topic=top_demo",
            updateLink: "https://example.com/topics.html?topic=top_demo&update=upd_1",
            heldUpdates: [],
            hasUnrecordedDecision: false
        )
        let failedRow = PublishResearchTopicRow(
            id: "top_fail",
            title: "Control sample study",
            latestUpdateID: "upd_2",
            syncState: .syncPending,
            pageReadableVerified: false,
            holdReason: nil,
            statusReason: "Remote repository is offline.",
            lastAttemptAt: "2026-12-20T07:15:00Z",
            syncedAt: nil,
            topicLink: nil,
            updateLink: nil,
            heldUpdates: [],
            hasUnrecordedDecision: false
        )
        let heldRow = PublishResearchTopicRow(
            id: "top_held",
            title: "Local draft topic",
            latestUpdateID: "upd_3",
            syncState: .savedHere,
            pageReadableVerified: false,
            holdReason: .decisionUnrecorded,
            statusReason: "Saved in this Library without any sync record.",
            lastAttemptAt: nil,
            syncedAt: nil,
            topicLink: nil,
            updateLink: nil,
            heldUpdates: [PublishHeldUpdateItem(id: "upd_3", summary: "Preliminary check", reason: "Saved here without a recorded sync decision.")],
            hasUnrecordedDecision: true
        )

        let states: [SpinLabAppState] = [
            // 1. nothing set
            makeState(snapshot: .init()),
            // 2. request waiting
            makeState(snapshot: .init(pendingRequest: pendingRequest)),
            // 3. authorized and synced
            makeState(snapshot: .init(scope: confirmedScope, rows: [syncedRow])),
            // 4. failed
            makeState(snapshot: .init(scope: confirmedScope, rows: [failedRow]), outcome: .failed(stage: .launch, summary: "Remote offline")),
            // 5. held back / unseen without sync record
            makeState(snapshot: .init(scope: confirmedScope, rows: [heldRow])),
        ]

        for state in states {
            let size = renderSize(PublishPrimaryView().environment(\.appContext, state))
            #expect(size.width > 0 && size.height > 0)
        }

        let confirmSize = renderSize(ConfirmScopeRequestSheet(
            request: pendingRequest,
            topicRows: [syncedRow],
            onCancel: {},
            onConfirm: {}
        ))
        #expect(confirmSize.width > 0 && confirmSize.height > 0)

        let releaseSize = renderSize(ReleaseHeldUpdatesSheet(
            topic: heldRow,
            scope: confirmedScope,
            onCancel: {},
            onRelease: {}
        ))
        #expect(releaseSize.width > 0 && releaseSize.height > 0)
    }
}
