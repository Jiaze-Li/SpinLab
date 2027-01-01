import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #586: the 3ω batch screening tells a Library it cannot read apart from an empty one. A missing or unreadable
/// Library folder and a catalog that cannot be listed are a load failure the section shows with a retry; an
/// empty Library and no configured Library stay quiet; after recovery the rows come back. Synthetic data only.
@Suite("3ω batch screening load failures", .rulesGlobalState)
@MainActor
struct ThreeOmegaBatchOverviewLoaderTests {
    let plots = ThreeOmegaBatchPlotRunTests()
    var base: ThreeOmegaAutoPlotTests { plots.base }

    func settings(_ path: String?) -> LibrarySettings {
        var settings = LibrarySettings.default
        settings.rootPath = path
        return settings
    }

    func load(_ path: String?) async -> ThreeOmegaBatchOverview.Snapshot {
        await ThreeOmegaBatchOverviewLoader.load(settings: settings(path), recentImportSourceIDs: [], requestedScope: nil)
    }

    @Test("No configured Library and an empty Library show nothing and report no failure")
    func quietWhenEmpty() async throws {
        let unconfigured = await load(nil)
        #expect(unconfigured.loadFailure == nil && !unconfigured.isShown)

        let f = try base.makeFixture(); defer { base.cleanup(f) }
        let empty = await load(f.root.path)
        #expect(empty.loadFailure == nil, "\(empty)")
        #expect(empty.rows.isEmpty && !empty.isShown)
    }

    @Test("A retired Library reports a failure instead of an empty batch")
    func retiredLayoutFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appending(path: "batches"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshot = await load(root.path)
        #expect(snapshot.loadFailure?.isEmpty == false)
        #expect(snapshot.isShown && snapshot.rows.isEmpty)
    }

    @Test("A missing or unreadable Library folder is a load failure, not an empty list")
    func folderFailures() async throws {
        let missing = FileManager.default.temporaryDirectory.appending(path: "t586missing_\(UUID().uuidString)")
        let gone = await load(missing.path)
        #expect(gone.loadFailure?.isEmpty == false, "\(gone)")
        #expect(gone.isShown && gone.rows.isEmpty)

        let f = try base.makeFixture(); defer { base.cleanup(f) }
        _ = try plots.add(f, device: "0deg")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: f.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.root.path) }
        let locked = ThreeOmegaBatchOverviewLoader(service: f.service)
            .snapshot(rootURL: f.root, recentImportSourceIDs: [], requestedScope: nil)
        #expect(locked.loadFailure?.isEmpty == false, "\(locked)")
        #expect(locked.isShown && locked.rows.isEmpty)
    }

    @Test("A catalog that cannot be listed is a load failure; after recovery a retry shows the rows")
    func catalogFailureAndRecovery() async throws {
        let f = try base.makeFixture(); defer { base.cleanup(f) }
        _ = try plots.add(f, device: "0deg")
        _ = try plots.add(f, device: "30deg")
        let healthy = await load(f.root.path)
        #expect(healthy.loadFailure == nil && !healthy.rows.isEmpty && healthy.isShown, "\(healthy)")

        let db = f.root.appending(path: "_spinlab/library.sqlite")
        let aside = f.root.appending(path: "_spinlab/aside-586.sqlite")
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(at: f.root.appending(path: "_spinlab/library.sqlite" + suffix))
        }
        try FileManager.default.moveItem(at: db, to: aside)
        let broken = await load(f.root.path)
        #expect(broken.loadFailure?.isEmpty == false, "\(broken)")
        #expect(broken.isShown && broken.rows.isEmpty)

        try FileManager.default.moveItem(at: aside, to: db)
        let recovered = await load(f.root.path)
        #expect(recovered.loadFailure == nil, "\(recovered)")
        #expect(recovered.rows == healthy.rows)
    }

    @Test("The screening keeps showing its load failure when the measurement list fails too, and recovers on retry")
    func runtimeShowsFailureAndRecovers() async throws {
        let failing = LockedFlag()
        let failure = ThreeOmegaBatchOverview.Snapshot(activeScope: .merged, scopeChoices: [], rows: [], loadFailure: "cannot be opened")
        let runtime = WorkbenchSampleWorkTrackerRuntime(
            hitsProvider: {
                if failing.value { throw AppError.validation("simulated failure") }
                return []
            },
            workflowColumnsProvider: { [] },
            linkedDatasetIDs: { [] },
            overviewProvider: { _, _ in
                failing.value ? failure : ThreeOmegaBatchOverview.Snapshot(activeScope: .merged, scopeChoices: [], rows: [])
            }
        )
        failing.value = true
        runtime.refresh(userInitiated: true)
        await runtime.refreshTask?.value
        #expect(runtime.lastErrorMessage != nil)
        #expect(runtime.threeOmegaOverview.loadFailure == "cannot be opened" && runtime.threeOmegaOverview.isShown)

        failing.value = false
        runtime.refresh(userInitiated: true)
        await runtime.refreshTask?.value
        #expect(runtime.lastErrorMessage == nil)
        #expect(runtime.threeOmegaOverview.loadFailure == nil)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
}
