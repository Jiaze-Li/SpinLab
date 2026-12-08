import Foundation
import XCTest
@testable import SpinLabApp
@testable import SpinLabDomain

/// The Workbench remembers each multi-tab workflow's active tab across a restart. Every case
/// drives the production path: capture through `InteractionSnapshotCoordinator`, the debounced
/// store, a JSON round trip standing in for the disk, then `restoreAll` into fresh stores.
@MainActor
final class WorkbenchActiveTabPersistenceTests: XCTestCase {

    func testNonDefaultTabsSurviveRestartIndependentlyPerWorkflow() {
        let disk = WorkbenchSnapshotDiskStandIn()
        let first = launchWorkbenchSession(disk)
        first.workbench.ivWorkspace.tabs.activeTab = .resistance
        first.workbench.threeOmegaWorkspace.tabs.activeTab = .scaling
        first.workbench.xyRotationWorkspace.tabs.activeTab = .rxyVsPhi
        first.saveNow()

        let second = launchWorkbenchSession(disk)
        XCTAssertEqual(second.workbench.ivWorkspace.tabs.activeTab, .resistance)
        XCTAssertEqual(second.workbench.threeOmegaWorkspace.tabs.activeTab, .scaling)
        XCTAssertEqual(second.workbench.xyRotationWorkspace.tabs.activeTab, .rxyVsPhi)

        // Changing one workflow leaves the others as they were.
        second.workbench.ivWorkspace.tabs.activeTab = .voltage
        second.saveNow()
        let third = launchWorkbenchSession(disk)
        XCTAssertEqual(third.workbench.ivWorkspace.tabs.activeTab, .voltage)
        XCTAssertEqual(third.workbench.threeOmegaWorkspace.tabs.activeTab, .scaling)
        XCTAssertEqual(third.workbench.xyRotationWorkspace.tabs.activeTab, .rxyVsPhi)
    }

    func testRapidSwitchesKeepOnlyTheLastSelection() {
        let disk = WorkbenchSnapshotDiskStandIn()
        let first = launchWorkbenchSession(disk)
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
        XCTAssertEqual(launchWorkbenchSession(disk).workbench.threeOmegaWorkspace.tabs.activeTab, .hcVsT)
    }

    func testRestoringDoesNotWriteBack() {
        let disk = WorkbenchSnapshotDiskStandIn()
        let first = launchWorkbenchSession(disk)
        first.workbench.ivWorkspace.tabs.activeTab = .resistance
        first.saveNow()
        let writes = disk.saveCount

        let second = launchWorkbenchSession(disk)
        second.saveNow()

        XCTAssertEqual(disk.saveCount, writes)
    }

    // MARK: - Compatibility

    func testLegacyXYFieldRestoresAndIsReplacedByTheNewRepresentation() {
        var legacy = SpinLabInteractionSnapshot()
        legacy.xyRotationActiveTab = XYRotationWorkbenchTab.rxyVsPhi.rawValue
        let disk = WorkbenchSnapshotDiskStandIn(snapshot: legacy)

        let session = launchWorkbenchSession(disk)
        XCTAssertEqual(session.workbench.xyRotationWorkspace.tabs.activeTab, .rxyVsPhi)
        session.saveNow()

        XCTAssertNil(disk.stored.xyRotationActiveTab)
        XCTAssertEqual(disk.stored.workbenchActiveTabs?[WorkflowKey.xyRotation.rawValue], "rxyVsPhi")
    }

    func testNewRepresentationWinsOverTheLegacyXYField() {
        var both = SpinLabInteractionSnapshot()
        both.xyRotationActiveTab = XYRotationWorkbenchTab.rxyVsPhi.rawValue
        both.workbenchActiveTabs = [WorkflowKey.xyRotation.rawValue: XYRotationWorkbenchTab.rxxVsPhi.rawValue]

        let session = launchWorkbenchSession(WorkbenchSnapshotDiskStandIn(snapshot: both))

        XCTAssertEqual(session.workbench.xyRotationWorkspace.tabs.activeTab, .rxxVsPhi)
    }

    func testMissingOrUnknownIDsFallBackToTheDefaultTab() {
        var unknown = SpinLabInteractionSnapshot()
        unknown.workbenchActiveTabs = [
            WorkflowKey.iv.rawValue: "removedTab",
            WorkflowKey.threeOmega.rawValue: ""
        ]

        for disk in [WorkbenchSnapshotDiskStandIn(), WorkbenchSnapshotDiskStandIn(snapshot: unknown)] {
            let workbench = launchWorkbenchSession(disk).workbench
            XCTAssertEqual(workbench.ivWorkspace.tabs.activeTab, .voltage)
            XCTAssertEqual(workbench.threeOmegaWorkspace.tabs.activeTab, .fieldSweep1omega)
            XCTAssertEqual(workbench.xyRotationWorkspace.tabs.activeTab, .rxxVsPhi)
        }
    }

    func testHiddenLegacyThreeOmegaTabRestoresAsCombinedRAHE() {
        var legacy = SpinLabInteractionSnapshot()
        legacy.workbenchActiveTabs = [WorkflowKey.threeOmega.rawValue: "rahe3omegaVsT"]

        let session = launchWorkbenchSession(WorkbenchSnapshotDiskStandIn(snapshot: legacy))

        XCTAssertEqual(session.workbench.threeOmegaWorkspace.tabs.activeTab, .rahe)
    }
}
