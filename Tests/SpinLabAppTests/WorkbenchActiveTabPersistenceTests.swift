import Foundation
import XCTest
@testable import SpinLabApp

/// The Workbench remembers each multi-tab workflow's active tab across a restart. Every case
/// drives the production path: capture through `InteractionSnapshotCoordinator`, the debounced
/// store, a JSON round trip standing in for the disk, then `restoreAll` into fresh stores.
@MainActor
final class WorkbenchActiveTabPersistenceTests: XCTestCase {

    /// Keeps the snapshot as encoded bytes, so only what survives serialization comes back.
    private final class DiskStandIn: SpinLabPersistence {
        var data: Data?
        var saveCount = 0

        init(snapshot: SpinLabInteractionSnapshot? = nil) {
            data = snapshot.flatMap { try? JSONEncoder().encode($0) }
        }

        var stored: SpinLabInteractionSnapshot {
            data.flatMap { try? JSONDecoder().decode(SpinLabInteractionSnapshot.self, from: $0) }
                ?? SpinLabInteractionSnapshot()
        }

        func loadPendingImports() -> [SpinLabDomain.PendingImport] { [] }
        func savePendingImports(_ imports: [SpinLabDomain.PendingImport]) {}
        func loadArchivedRecords() -> [SpinLabDomain.ArchivedRecord] { [] }
        func saveArchivedRecords(_ records: [SpinLabDomain.ArchivedRecord]) {}
        func loadProjects() -> [SpinLabDomain.Project] { [] }
        func saveProjects(_ projects: [SpinLabDomain.Project]) {}
        func loadInteractionSnapshot() -> SpinLabInteractionSnapshot { stored }
        func saveInteractionSnapshot(_ snapshot: SpinLabInteractionSnapshot) {
            saveCount += 1
            data = try? JSONEncoder().encode(snapshot)
        }
    }

    /// One app run: fresh stores restored from `disk`, ready to capture.
    private struct Session {
        let coordinator: InteractionSnapshotCoordinator
        let inbox: InboxFeatureStore
        let library: LibraryFeatureStore
        let workbench: WorkbenchFeatureStore

        @MainActor
        func saveNow() {
            coordinator.captureAll(
                selectedArea: .workbench,
                inboxStore: inbox,
                libraryStore: library,
                workbenchStore: workbench,
                source: "test"
            )
            coordinator.flushNow(source: "test")
        }
    }

    private func launch(_ disk: DiskStandIn) -> Session {
        let stub = LocalPersistenceStub(archivedRecords: [], projects: [])
        let session = Session(
            coordinator: InteractionSnapshotCoordinator(
                interactionMemory: InteractionMemoryStore(persistence: disk)
            ),
            inbox: InboxFeatureStore(
                inboxRepository: InboxRepository(persistence: stub),
                routingCapabilities: .live,
                ruleRuntime: DefaultRuleRuntimeCapability()
            ),
            library: LibraryFeatureStore(),
            workbench: WorkbenchFeatureStore(libraryRepository: LibraryRepository(persistence: stub))
        )
        session.coordinator.restoreAll(
            selectedAreaSetter: { _ in },
            inboxStore: session.inbox,
            libraryStore: session.library,
            workbenchStore: session.workbench
        )
        session.coordinator.markReady()
        return session
    }

    func testNonDefaultTabsSurviveRestartIndependentlyPerWorkflow() {
        let disk = DiskStandIn()
        let first = launch(disk)
        first.workbench.ivWorkspace.tabs.activeTab = .resistance
        first.workbench.threeOmegaWorkspace.tabs.activeTab = .scaling
        first.workbench.xyRotationWorkspace.tabs.activeTab = .rxyVsPhi
        first.saveNow()

        let second = launch(disk)
        XCTAssertEqual(second.workbench.ivWorkspace.tabs.activeTab, .resistance)
        XCTAssertEqual(second.workbench.threeOmegaWorkspace.tabs.activeTab, .scaling)
        XCTAssertEqual(second.workbench.xyRotationWorkspace.tabs.activeTab, .rxyVsPhi)

        // Changing one workflow leaves the others as they were.
        second.workbench.ivWorkspace.tabs.activeTab = .voltage
        second.saveNow()
        let third = launch(disk)
        XCTAssertEqual(third.workbench.ivWorkspace.tabs.activeTab, .voltage)
        XCTAssertEqual(third.workbench.threeOmegaWorkspace.tabs.activeTab, .scaling)
        XCTAssertEqual(third.workbench.xyRotationWorkspace.tabs.activeTab, .rxyVsPhi)
    }

    func testRapidSwitchesKeepOnlyTheLastSelection() {
        let disk = DiskStandIn()
        let first = launch(disk)
        for tab in ThreeOmegaWorkbenchTab.visibleTabs + [.hcVsT] {
            first.workbench.threeOmegaWorkspace.tabs.activeTab = tab
            first.coordinator.captureAll(
                selectedArea: .workbench,
                inboxStore: first.inbox,
                libraryStore: first.library,
                workbenchStore: first.workbench,
                source: "rapidSwitch"
            )
        }
        XCTAssertEqual(disk.saveCount, 0, "switches are debounced, not written one by one")
        first.coordinator.flushNow(source: "test")

        XCTAssertEqual(disk.saveCount, 1)
        XCTAssertEqual(launch(disk).workbench.threeOmegaWorkspace.tabs.activeTab, .hcVsT)
    }

    func testRestoringDoesNotWriteBack() {
        let disk = DiskStandIn()
        let first = launch(disk)
        first.workbench.ivWorkspace.tabs.activeTab = .resistance
        first.saveNow()
        let writes = disk.saveCount

        let second = launch(disk)
        second.saveNow()

        XCTAssertEqual(disk.saveCount, writes)
    }

    // MARK: - Compatibility

    func testLegacyXYFieldRestoresAndIsReplacedByTheNewRepresentation() {
        var legacy = SpinLabInteractionSnapshot()
        legacy.xyRotationActiveTab = XYRotationWorkbenchTab.rxyVsPhi.rawValue
        let disk = DiskStandIn(snapshot: legacy)

        let session = launch(disk)
        XCTAssertEqual(session.workbench.xyRotationWorkspace.tabs.activeTab, .rxyVsPhi)
        session.saveNow()

        XCTAssertNil(disk.stored.xyRotationActiveTab)
        XCTAssertEqual(disk.stored.workbenchActiveTabs?[WorkflowKey.xyRotation.rawValue], "rxyVsPhi")
    }

    func testNewRepresentationWinsOverTheLegacyXYField() {
        var both = SpinLabInteractionSnapshot()
        both.xyRotationActiveTab = XYRotationWorkbenchTab.rxyVsPhi.rawValue
        both.workbenchActiveTabs = [WorkflowKey.xyRotation.rawValue: XYRotationWorkbenchTab.rxxVsPhi.rawValue]

        let session = launch(DiskStandIn(snapshot: both))

        XCTAssertEqual(session.workbench.xyRotationWorkspace.tabs.activeTab, .rxxVsPhi)
    }

    func testMissingOrUnknownIDsFallBackToTheDefaultTab() {
        var unknown = SpinLabInteractionSnapshot()
        unknown.workbenchActiveTabs = [
            WorkflowKey.iv.rawValue: "removedTab",
            WorkflowKey.threeOmega.rawValue: ""
        ]

        for disk in [DiskStandIn(), DiskStandIn(snapshot: unknown)] {
            let workbench = launch(disk).workbench
            XCTAssertEqual(workbench.ivWorkspace.tabs.activeTab, .voltage)
            XCTAssertEqual(workbench.threeOmegaWorkspace.tabs.activeTab, .fieldSweep1omega)
            XCTAssertEqual(workbench.xyRotationWorkspace.tabs.activeTab, .rxxVsPhi)
        }
    }

    func testHiddenLegacyThreeOmegaTabRestoresAsCombinedRAHE() {
        var legacy = SpinLabInteractionSnapshot()
        legacy.workbenchActiveTabs = [WorkflowKey.threeOmega.rawValue: "rahe3omegaVsT"]

        let session = launch(DiskStandIn(snapshot: legacy))

        XCTAssertEqual(session.workbench.threeOmegaWorkspace.tabs.activeTab, .rahe)
    }
}
