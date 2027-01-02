import Foundation
import Testing
@testable import SpinLabApp

/// Detail's layer list reads Growth from disk; every Growth commit must bump `growthRevision`
/// so it re-reads (found in GUI acceptance: Add Layer/Edit left Detail stale until reselection).
@Suite("Growth commit refreshes Detail (phase B)", .serialized, .rulesGlobalState)
@MainActor
struct GrowthDetailRefreshTests {
    @Test("create, append and edit each bump growthRevision")
    func commitsBumpRevision() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_GrowthRefresh_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let settingsURL = root.deletingLastPathComponent().appending(path: root.lastPathComponent + "-library_settings.json")
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: settingsURL) }
        try LibraryStore().initializeV2Library(at: root)
        let state = SpinLabAppState(environment: .live(), rulesBookSettings: RulesBookSettings(),
                                    librarySettingsStore: LibrarySettingsStore(settingsURL: settingsURL))
        state.updateLibraryRoot(to: root)
        let rules = GrowthRules.builtin
        let uid = SampleIdentityRule.makeRandomUID()
        let before = state.library.growthRevision
        let created = state.createNativeSamplesWithGrowth(
            drafts: [CreateNativeSampleDraft(batchId: "PN700", substrateDescription: "STO(001)", sampleUID: uid)],
            growth: FirstGrowthRequest(operationID: "r-1", growthTypeID: "pld", fields: [GrowthRawField("material", "SRO")]), rules: rules)
        guard case .success = created else { Issue.record("\(created)"); return }
        #expect(state.library.growthRevision == before + 1)

        let tail = try LibraryStore().growth.loadGrowthRecord(batchID: "PN700", rootURL: root).growths.last?.id
        let appended = state.appendGrowth(GrowthAppendSubmission(operationID: "r-2", batchID: "PN700", growthTypeID: "pld",
            fields: [GrowthRawField("material", "LSMO")], sampleUIDs: [uid], origin: .interactive, orderCheck: .observedTail(tail)), rules: rules)
        guard case let .success(receipt) = appended else { Issue.record("\(appended)"); return }
        #expect(state.library.growthRevision == before + 2)

        let record = try LibraryStore().growth.loadGrowthRecord(batchID: "PN700", rootURL: root)
        let growth = try #require(record.growths.first { $0.id == receipt.growth.id })
        let edited = state.editGrowth(GrowthEditSubmission(operationID: "r-3", batchID: "PN700", growthID: growth.id,
            basedOnFingerprint: growth.fingerprint, growthTypeID: "pld", fields: [GrowthRawField("material", "SRO")],
            sampleUIDs: [uid], confirmedParticipantChange: false, origin: .interactive), rules: rules)
        guard case .success = edited else { Issue.record("\(edited)"); return }
        #expect(state.library.growthRevision == before + 3)
    }
}
