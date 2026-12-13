import Foundation
import SpinLabDomain
import Testing
@testable import SpinLabApp

@Suite("Workbench Data Pane Tree")
struct WorkbenchDataPaneTreeTests {

    private func makeHit(
        id: String,
        batchID: String,
        sampleKey: String,
        sampleSubstrate: String = "STO",
        deviceName: String? = nil
    ) -> WorkflowMeasurementSearchHit {
        var conditions: [String: String] = [:]
        var typed: [String: TypedConditionValue] = [:]
        if let deviceName {
            conditions["device"] = deviceName
            typed["device"] = .text(deviceName)
        }
        return WorkflowMeasurementSearchHit(
            sidecarPath: "/tmp/\(id).spinlab.json",
            measurementFilePath: "/tmp/\(id).dat",
            sourceFilePath: "/tmp/\(id).dat",
            workflowID: "3omega",
            workflowDisplayName: "3ω",
            workflowCanonicalID: "3omega",
            batchID: batchID,
            sampleKey: sampleKey,
            sampleSubstrate: sampleSubstrate,
            conditions: conditions,
            typedConditions: typed,
            channels: [],
            appliedAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test("empty input yields empty tree")
    func emptyInput() {
        #expect(WorkbenchDataPaneTree.build(from: []).isEmpty)
    }

    @Test("groups batch -> sample -> device with unspecified and unbatched sorted last")
    func groupsAndSortsHierarchy() {
        let hits = [
            makeHit(id: "u1", batchID: "", sampleKey: "S_unbatched", deviceName: "D1"),
            makeHit(id: "b2s1d2", batchID: "PN2", sampleKey: "PN2-A", deviceName: "D2"),
            makeHit(id: "b1s1none", batchID: "PN1", sampleKey: "PN1-A", deviceName: nil),
            makeHit(id: "b1s1d1", batchID: "PN1", sampleKey: "PN1-A", deviceName: "D1"),
            makeHit(id: "b1s1d2", batchID: "PN1", sampleKey: "PN1-A", deviceName: "D2"),
        ]

        let tree = WorkbenchDataPaneTree.build(from: hits)
        #expect(tree.map(\.batchLabel) == ["PN1", "PN2", WorkbenchDataPaneTree.unbatchedLabel])

        let pn1 = tree[0]
        #expect(pn1.totalHitCount == 3)
        #expect(pn1.samples.count == 1)

        let pn1a = pn1.samples[0]
        #expect(pn1a.sampleKey == "PN1-A")
        #expect(pn1a.showsAllDevicesRow == true)
        #expect(pn1a.flattensDeviceLevel == false)
        #expect(pn1a.devices.map(\.name) == ["D1", "D2", WorkbenchDataPaneTree.unspecifiedDeviceLabel])
        #expect(pn1a.devices.last?.isUnspecified == true)
    }

    @Test("single unspecified device flattens device level and hides all-devices row")
    func flattensSingleUnspecifiedDevice() {
        let hits = [
            makeHit(id: "a", batchID: "PN10", sampleKey: "PN10-1", deviceName: nil),
            makeHit(id: "b", batchID: "PN10", sampleKey: "PN10-1", deviceName: ""),
        ]

        let tree = WorkbenchDataPaneTree.build(from: hits)
        let sample = tree[0].samples[0]
        #expect(sample.showsAllDevicesRow == false)
        #expect(sample.flattensDeviceLevel == true)
        #expect(sample.allHits.count == 2)
    }

    @Test("single named device shows all-devices row and keeps device node")
    func singleNamedDeviceShowsAllDevicesRow() {
        let hits = [
            makeHit(id: "a", batchID: "PN10", sampleKey: "PN10-1", deviceName: "DevA"),
        ]

        let tree = WorkbenchDataPaneTree.build(from: hits)
        let sample = tree[0].samples[0]
        #expect(sample.showsAllDevicesRow == true)
        #expect(sample.flattensDeviceLevel == false)
        #expect(sample.devices.map(\.name) == ["DevA"])
    }
}
