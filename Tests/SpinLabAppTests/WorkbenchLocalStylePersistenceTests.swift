import XCTest
@testable import SpinLabApp
@testable import SpinLabDomain

/// Each workflow's local chart-style overrides (today: the 3ω dual-axis tick counts) survive a
/// restart without reaching, or being overwritten by, another workflow.
@MainActor
final class WorkbenchLocalStylePersistenceTests: XCTestCase {

    /// The local overrides held by each workflow that has them.
    private func localStyles(_ workbench: WorkbenchFeatureStore) -> [WorkflowKey: [String: String]] {
        [
            .threeOmega: workbench.threeOmegaWorkspace.chartStyleOverrides,
            .xyRotation: workbench.xyRotationWorkspace.chartStyleOverrides,
            .ahe: workbench.aheWorkspace.chartStyleOverrides,
            .iv: workbench.ivWorkspace.chartStyleOverrides,
            .rt: workbench.rtWorkspace.chartStyleOverrides,
        ]
    }

    private func expected(_ filled: [WorkflowKey: [String: String]]) -> [WorkflowKey: [String: String]] {
        var all: [WorkflowKey: [String: String]] = [.threeOmega: [:], .xyRotation: [:], .ahe: [:], .iv: [:], .rt: [:]]
        all.merge(filled) { _, new in new }
        return all
    }

    func testThreeOmegaOverrideStaysInThreeOmegaAndCanBeChangedAgain() {
        let disk = WorkbenchSnapshotDiskStandIn()
        let first = launchWorkbenchSession(disk)
        first.workbench.threeOmegaWorkspace.chartStyleOverrides = ["tickTargetX": "8"]
        first.saveNow()

        let second = launchWorkbenchSession(disk)
        XCTAssertEqual(localStyles(second.workbench), expected([.threeOmega: ["tickTargetX": "8"]]))
        second.workbench.threeOmegaWorkspace.chartStyleOverrides = ["tickTargetX": "10"]
        second.saveNow()

        let third = launchWorkbenchSession(disk)
        XCTAssertEqual(localStyles(third.workbench), expected([.threeOmega: ["tickTargetX": "10"]]))
    }

    func testEveryWorkflowKeepsItsOwnValueOfTheSameKey() {
        let disk = WorkbenchSnapshotDiskStandIn()
        let first = launchWorkbenchSession(disk)
        first.workbench.threeOmegaWorkspace.chartStyleOverrides = ["tickTargetX": "3"]
        first.workbench.xyRotationWorkspace.chartStyleOverrides = ["tickTargetX": "4"]
        first.workbench.aheWorkspace.chartStyleOverrides = ["tickTargetX": "7"]
        first.workbench.ivWorkspace.chartStyleOverrides = ["tickTargetX": "8"]
        first.workbench.rtWorkspace.chartStyleOverrides = ["tickTargetX": "9"]
        first.saveNow()

        XCTAssertEqual(localStyles(launchWorkbenchSession(disk).workbench), [
            .threeOmega: ["tickTargetX": "3"],
            .xyRotation: ["tickTargetX": "4"],
            .ahe: ["tickTargetX": "7"],
            .iv: ["tickTargetX": "8"],
            .rt: ["tickTargetX": "9"],
        ])
    }

    func testClearedOverrideStaysClearedWhileOthersRemain() {
        let disk = WorkbenchSnapshotDiskStandIn()
        let first = launchWorkbenchSession(disk)
        first.workbench.threeOmegaWorkspace.chartStyleOverrides = ["tickTargetX": "3"]
        first.workbench.ivWorkspace.chartStyleOverrides = ["tickTargetX": "8"]
        first.saveNow()

        let second = launchWorkbenchSession(disk)
        second.workbench.threeOmegaWorkspace.chartStyleOverrides = [:]
        second.saveNow()

        XCTAssertEqual(
            localStyles(launchWorkbenchSession(disk).workbench),
            expected([.iv: ["tickTargetX": "8"]]))
    }

    func testGlobalDefaultsStaySharedAndNeverEnterLocalState() {
        let disk = WorkbenchSnapshotDiskStandIn()
        let first = launchWorkbenchSession(disk)
        first.workbench.globalPlotDefaults = ["titleFontSize": "31"]
        first.workbench.ivWorkspace.chartStyleOverrides = ["titleFontSize": "12", "tickTargetX": "8"]
        first.saveNow()

        let second = launchWorkbenchSession(disk).workbench
        XCTAssertEqual(localStyles(second), expected([.iv: ["tickTargetX": "8"]]))
        XCTAssertEqual(second.globalPlotDefaults, ["titleFontSize": "31"])
        XCTAssertEqual(second.rsmWorkspace.globalPlotDefaults, ["titleFontSize": "31"])
        XCTAssertEqual(second.afmWorkspace.globalPlotDefaults, ["titleFontSize": "31"])
    }

    // MARK: - Compatibility

    func testExplicitlyEmptyGlobalDefaultsDoNotResurrectLegacyOnes() {
        var both = SpinLabInteractionSnapshot()
        both.workbenchPlotDefaults = [:]
        both.workbenchChartStyleOverrides = ["titleFontSize": "29"]

        let workbench = launchWorkbenchSession(WorkbenchSnapshotDiskStandIn(snapshot: both)).workbench

        XCTAssertEqual(workbench.globalPlotDefaults, [:])
    }

    func testClearingEveryGlobalDefaultIsSavedAsEmptyRatherThanMissing() {
        let disk = WorkbenchSnapshotDiskStandIn()
        let first = launchWorkbenchSession(disk)
        first.workbench.globalPlotDefaults = ["lineWidth": "3"]
        first.saveNow()

        let second = launchWorkbenchSession(disk)
        second.workbench.globalPlotDefaults = [:]
        second.saveNow()

        XCTAssertEqual(disk.stored.workbenchPlotDefaults, [:])
        XCTAssertEqual(launchWorkbenchSession(disk).workbench.globalPlotDefaults, [:])
    }

    func testLegacyFlattenedFieldMigratesIntoThreeOmegaOnlyAndIsNotWrittenAgain() {
        var legacy = SpinLabInteractionSnapshot()
        legacy.workbenchChartStyleOverrides = ["tickTargetX": "8", "titleFontSize": "29"]
        let disk = WorkbenchSnapshotDiskStandIn(snapshot: legacy)

        let session = launchWorkbenchSession(disk)
        XCTAssertEqual(localStyles(session.workbench), expected([.threeOmega: ["tickTargetX": "8"]]))
        // Global keys mixed into the old field still become the shared defaults.
        XCTAssertEqual(session.workbench.globalPlotDefaults, ["titleFontSize": "29"])
        session.saveNow()

        XCTAssertNil(disk.stored.workbenchChartStyleOverrides)
        XCTAssertEqual(
            disk.stored.workbenchLocalStyleOverrides,
            [WorkflowKey.threeOmega.rawValue: ["tickTargetX": "8"]])
    }

    func testNewRepresentationWinsOverTheLegacyFieldEvenWhenEmpty() {
        var both = SpinLabInteractionSnapshot()
        both.workbenchChartStyleOverrides = ["tickTargetX": "8"]
        both.workbenchLocalStyleOverrides = [:]

        let workbench = launchWorkbenchSession(WorkbenchSnapshotDiskStandIn(snapshot: both)).workbench

        XCTAssertEqual(localStyles(workbench), expected([:]))
    }

    func testExplicitDefaultsBeatLegacyGlobalKeysAndUnknownWorkflowsAreIgnored() {
        var both = SpinLabInteractionSnapshot()
        both.workbenchPlotDefaults = ["titleFontSize": "31"]
        both.workbenchChartStyleOverrides = ["titleFontSize": "29"]
        both.workbenchLocalStyleOverrides = [
            WorkflowKey.iv.rawValue: ["tickTargetX": "8", "titleFontSize": "12"],
            "removedWorkflow": ["tickTargetX": "4"],
        ]

        let workbench = launchWorkbenchSession(WorkbenchSnapshotDiskStandIn(snapshot: both)).workbench

        XCTAssertEqual(localStyles(workbench), expected([.iv: ["tickTargetX": "8"]]))
        XCTAssertEqual(workbench.globalPlotDefaults, ["titleFontSize": "31"])
    }
}
