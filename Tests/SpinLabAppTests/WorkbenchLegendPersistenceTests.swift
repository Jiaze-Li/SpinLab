import Foundation
import XCTest
@testable import SpinLabApp
@testable import SpinLabDomain

/// Legend positions persist per workflow and per tab across app restarts.
/// Drives the production path: `InteractionSnapshotCoordinator` -> JSON round trip -> `restoreAll`.
@MainActor
final class WorkbenchLegendPersistenceTests: XCTestCase {

    func testAllFiveWorkflowsAndTabsPersistLegendPointsIndependently() {
        let disk = WorkbenchSnapshotDiskStandIn()
        let first = launchWorkbenchSession(disk)

        let ahePoint = CGPoint(x: 0.12, y: 0.88)
        let ivVoltagePoint = CGPoint(x: 0.25, y: 0.75)
        let ivResistancePoint = CGPoint(x: 0.70, y: 0.30)
        let rtPoint = CGPoint(x: 0.42, y: 0.61)
        let threeOmega1wPoint = CGPoint(x: 0.18, y: 0.82)
        let threeOmega3wPoint = CGPoint(x: 0.83, y: 0.19)
        let xyRxxPoint = CGPoint(x: 0.33, y: 0.67)
        let xyRxyPoint = CGPoint(x: 0.64, y: 0.44)

        first.workbench.aheWorkspace.updateLegendPoint(ahePoint)

        first.workbench.ivWorkspace.tabs.activeTab = .voltage
        first.workbench.ivWorkspace.updateLegendPoint(ivVoltagePoint)
        first.workbench.ivWorkspace.tabs.activeTab = .resistance
        first.workbench.ivWorkspace.updateLegendPoint(ivResistancePoint)

        first.workbench.rtWorkspace.updateLegendPoint(rtPoint)

        first.workbench.threeOmegaWorkspace.tabs.activeTab = .fieldSweep1omega
        first.workbench.threeOmegaWorkspace.updateLegendPoint(threeOmega1wPoint)
        first.workbench.threeOmegaWorkspace.tabs.activeTab = .fieldSweep3omega
        first.workbench.threeOmegaWorkspace.updateLegendPoint(threeOmega3wPoint)

        first.workbench.xyRotationWorkspace.tabs.activeTab = .rxxVsPhi
        first.workbench.xyRotationWorkspace.updateLegendPoint(xyRxxPoint)
        first.workbench.xyRotationWorkspace.tabs.activeTab = .rxyVsPhi
        first.workbench.xyRotationWorkspace.updateLegendPoint(xyRxyPoint)

        first.saveNow()

        let second = launchWorkbenchSession(disk)
        XCTAssertEqual(second.workbench.aheWorkspace.tabs.state(for: .ahe).legendPoint?.cgPoint, ahePoint)
        XCTAssertEqual(second.workbench.ivWorkspace.tabs.state(for: .voltage).legendPoint?.cgPoint, ivVoltagePoint)
        XCTAssertEqual(second.workbench.ivWorkspace.tabs.state(for: .resistance).legendPoint?.cgPoint, ivResistancePoint)
        XCTAssertEqual(second.workbench.rtWorkspace.tabs.state(for: .rtCurve).legendPoint?.cgPoint, rtPoint)
        XCTAssertEqual(second.workbench.threeOmegaWorkspace.tabs.state(for: .fieldSweep1omega).legendPoint?.cgPoint, threeOmega1wPoint)
        XCTAssertEqual(second.workbench.threeOmegaWorkspace.tabs.state(for: .fieldSweep3omega).legendPoint?.cgPoint, threeOmega3wPoint)
        XCTAssertNil(second.workbench.threeOmegaWorkspace.tabs.state(for: .rahe).legendPoint)
        XCTAssertEqual(second.workbench.xyRotationWorkspace.tabs.state(for: .rxxVsPhi).legendPoint?.cgPoint, xyRxxPoint)
        XCTAssertEqual(second.workbench.xyRotationWorkspace.tabs.state(for: .rxyVsPhi).legendPoint?.cgPoint, xyRxyPoint)

        // Updating one workflow leaves the others intact.
        let updatedAHE = CGPoint(x: 0.90, y: 0.10)
        second.workbench.aheWorkspace.updateLegendPoint(updatedAHE)
        second.saveNow()

        let third = launchWorkbenchSession(disk)
        XCTAssertEqual(third.workbench.aheWorkspace.tabs.state(for: .ahe).legendPoint?.cgPoint, updatedAHE)
        XCTAssertEqual(third.workbench.ivWorkspace.tabs.state(for: .voltage).legendPoint?.cgPoint, ivVoltagePoint)
        XCTAssertEqual(third.workbench.rtWorkspace.tabs.state(for: .rtCurve).legendPoint?.cgPoint, rtPoint)
        XCTAssertEqual(third.workbench.threeOmegaWorkspace.tabs.state(for: .fieldSweep1omega).legendPoint?.cgPoint, threeOmega1wPoint)
        XCTAssertEqual(third.workbench.xyRotationWorkspace.tabs.state(for: .rxxVsPhi).legendPoint?.cgPoint, xyRxxPoint)
    }

    func testLegacyThreeOmegaAndXYFieldsRestoreAndUpgradeOnSave() {
        var legacy = SpinLabInteractionSnapshot()
        legacy.threeOmegaPlotLegendPoints = ["fieldSweep1omega": [0.22, 0.78]]
        legacy.xyRotationPlotLegendPoints = ["rxyVsPhi": [0.61, 0.39]]
        let disk = WorkbenchSnapshotDiskStandIn(snapshot: legacy)

        let session = launchWorkbenchSession(disk)
        XCTAssertEqual(
            session.workbench.threeOmegaWorkspace.tabs.state(for: .fieldSweep1omega).legendPoint?.cgPoint,
            CGPoint(x: 0.22, y: 0.78)
        )
        XCTAssertEqual(
            session.workbench.xyRotationWorkspace.tabs.state(for: .rxyVsPhi).legendPoint?.cgPoint,
            CGPoint(x: 0.61, y: 0.39)
        )
        XCTAssertNil(session.workbench.aheWorkspace.tabs.state(for: .ahe).legendPoint)

        session.saveNow()
        XCTAssertNil(disk.stored.threeOmegaPlotLegendPoints)
        XCTAssertNil(disk.stored.xyRotationPlotLegendPoints)
        XCTAssertEqual(
            disk.stored.workbenchPlotLegendPoints?[WorkflowKey.threeOmega.rawValue]?["fieldSweep1omega"],
            [0.22, 0.78]
        )
        XCTAssertEqual(
            disk.stored.workbenchPlotLegendPoints?[WorkflowKey.xyRotation.rawValue]?["rxyVsPhi"],
            [0.61, 0.39]
        )
    }

    func testNewAuthoritativeFieldWinsAndExplicitEmptyDoesNotResurrectLegacy() {
        var both = SpinLabInteractionSnapshot()
        both.threeOmegaPlotLegendPoints = ["fieldSweep1omega": [0.11, 0.89]]
        both.xyRotationPlotLegendPoints = ["rxxVsPhi": [0.22, 0.88]]
        both.workbenchPlotLegendPoints = [:]

        let emptySession = launchWorkbenchSession(WorkbenchSnapshotDiskStandIn(snapshot: both))
        XCTAssertNil(emptySession.workbench.threeOmegaWorkspace.tabs.state(for: .fieldSweep1omega).legendPoint)
        XCTAssertNil(emptySession.workbench.xyRotationWorkspace.tabs.state(for: .rxxVsPhi).legendPoint)

        both.workbenchPlotLegendPoints = [
            WorkflowKey.threeOmega.rawValue: ["fieldSweep1omega": [0.55, 0.45]]
        ]
        let overrideSession = launchWorkbenchSession(WorkbenchSnapshotDiskStandIn(snapshot: both))
        XCTAssertEqual(
            overrideSession.workbench.threeOmegaWorkspace.tabs.state(for: .fieldSweep1omega).legendPoint?.cgPoint,
            CGPoint(x: 0.55, y: 0.45)
        )
        XCTAssertNil(overrideSession.workbench.xyRotationWorkspace.tabs.state(for: .rxxVsPhi).legendPoint)
    }

    func testUnknownKeysAndMalformedOrNonFinitePointsAreIgnored() {
        var snapshot = SpinLabInteractionSnapshot()
        snapshot.workbenchPlotLegendPoints = [
            "unknownWorkflow": ["ahe": [0.5, 0.5]],
            WorkflowKey.ahe.rawValue: [
                "unknownTab": [0.5, 0.5],
                "ahe": [0.5]
            ],
            WorkflowKey.iv.rawValue: [
                "voltage": [0.1, 0.2, 0.3]
            ],
            WorkflowKey.rt.rawValue: [
                "rtCurve": [0.4, 0.6]
            ]
        ]

        let workbench = launchWorkbenchSession(WorkbenchSnapshotDiskStandIn(snapshot: snapshot)).workbench
        XCTAssertNil(workbench.aheWorkspace.tabs.state(for: .ahe).legendPoint)
        XCTAssertNil(workbench.ivWorkspace.tabs.state(for: .voltage).legendPoint)
        XCTAssertEqual(workbench.rtWorkspace.tabs.state(for: .rtCurve).legendPoint?.cgPoint, CGPoint(x: 0.4, y: 0.6))

        // Non-finite coordinates cannot be JSON-encoded by standard JSONEncoder, so test
        // restoreInteraction directly to verify the isFinite guard.
        workbench.restoreInteraction(
            selectedArchivedRecordID: nil,
            workbenchResultDraft: "",
            workbenchPlotLegendPoints: [
                WorkflowKey.iv.rawValue: [
                    "voltage": [Double.nan, 0.5],
                    "resistance": [0.3, Double.infinity]
                ],
                WorkflowKey.rt.rawValue: [
                    "rtCurve": [0.4, 0.6]
                ]
            ]
        )
        XCTAssertNil(workbench.ivWorkspace.tabs.state(for: .voltage).legendPoint)
        XCTAssertNil(workbench.ivWorkspace.tabs.state(for: .resistance).legendPoint)
        XCTAssertEqual(workbench.rtWorkspace.tabs.state(for: .rtCurve).legendPoint?.cgPoint, CGPoint(x: 0.4, y: 0.6))
    }

    func testClearPlotPreservesLegendPositionsAcrossWorkflows() {
        let disk = WorkbenchSnapshotDiskStandIn()
        let session = launchWorkbenchSession(disk)

        let ahePoint = CGPoint(x: 0.2, y: 0.8)
        let ivPoint = CGPoint(x: 0.3, y: 0.7)
        let rtPoint = CGPoint(x: 0.4, y: 0.6)
        session.workbench.aheWorkspace.updateLegendPoint(ahePoint)
        session.workbench.ivWorkspace.updateLegendPoint(ivPoint)
        session.workbench.rtWorkspace.updateLegendPoint(rtPoint)

        session.workbench.aheWorkspace.clearPlot()
        session.workbench.ivWorkspace.clearPlot()
        session.workbench.rtWorkspace.clearPlot()

        XCTAssertEqual(session.workbench.aheWorkspace.tabs.state(for: .ahe).legendPoint?.cgPoint, ahePoint)
        XCTAssertEqual(session.workbench.ivWorkspace.tabs.state(for: .voltage).legendPoint?.cgPoint, ivPoint)
        XCTAssertEqual(session.workbench.rtWorkspace.tabs.state(for: .rtCurve).legendPoint?.cgPoint, rtPoint)
    }
}
