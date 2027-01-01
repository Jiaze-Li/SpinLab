import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("V3.2.4 Chart Identity + Overwrite Behavior")
struct V324ChartIdentityOverwriteTests {

    // MARK: - Identity: style-only change does not affect key

    @Test("source identity key ignores title and axis label display changes")
    func sourceIdentityIgnoresDisplayChanges() {
        let base = makePayload(workflowID: "AHE", sourceRef: "a.dat",
                               xField: "X", yField: "Y", title: "Old Title")
        let retitled = makePayload(workflowID: "AHE", sourceRef: "a.dat",
                                   xField: "Temperature", yField: "Resistance",
                                   title: "New Title")

        #expect(WorkbenchChartIdentity.makeSourceIdentityKey(from: base) ==
                WorkbenchChartIdentity.makeSourceIdentityKey(from: retitled))
    }

    // MARK: - Identity: semantic changes produce new key

    @Test("different input files produce distinct identity key")
    func differentInputFilesProduceNewKey() {
        let payloadA = makePayload(workflowID: "AHE", sourceRef: "run1.dat",
                                   xField: "X", yField: "Y")
        let payloadB = makePayload(workflowID: "AHE", sourceRef: "run2.dat",
                                   xField: "X", yField: "Y")

        #expect(WorkbenchChartIdentity.makeSourceIdentityKey(from: payloadA) !=
                WorkbenchChartIdentity.makeSourceIdentityKey(from: payloadB))
    }

    @Test("workflowID change produces distinct identity key")
    func workflowIDChangeProducesNewKey() {
        let ahe = makePayload(workflowID: "AHE", sourceRef: "a.dat", xField: "X", yField: "Y")
        let rt = makePayload(workflowID: "RT", sourceRef: "a.dat", xField: "X", yField: "Y")

        #expect(WorkbenchChartIdentity.makeSourceIdentityKey(from: ahe) !=
                WorkbenchChartIdentity.makeSourceIdentityKey(from: rt))
    }

    @Test("angle sweep metadata changes chart identity away from single device")
    func angleSweepIdentityDiffersFromSingleDevice() {
        let single = makePayload(
            workflowID: "3w",
            sourceRef: "a.dat",
            xField: "H (T)",
            yField: "R(1ω) (Ω)",
            semanticParams: ["device": "0deg", "tabKey": "fieldSweep1omega"]
        )
        let mixed = makePayload(
            workflowID: "3w",
            sourceRef: "a.dat",
            xField: "H (T)",
            yField: "R(1ω) (Ω)",
            semanticParams: ["deviceMode": "angleSweep", "devices": "0deg,30deg,90deg", "tabKey": "fieldSweep1omega"]
        )

        #expect(WorkbenchChartIdentity.makeSourceIdentityKey(from: single) !=
                WorkbenchChartIdentity.makeSourceIdentityKey(from: mixed))
    }

    @Test("identity key format is source_ prefix followed by 64 hex chars")
    func identityKeyFormat() {
        let payload = makePayload(workflowID: "AHE", sourceRef: "a.dat", xField: "X", yField: "Y")
        let key = WorkbenchChartIdentity.makeSourceIdentityKey(from: payload)

        #expect(key.hasPrefix("source_"))
        let hex = String(key.dropFirst("source_".count))
        #expect(hex.count == 64)
        #expect(hex.allSatisfy { $0.isHexDigit })
    }

    // MARK: - Overwrite: same identity replaces artifact at same path
}

// MARK: - Helpers

private func makePayload(
    workflowID: String,
    sourceRef: String,
    xField: String,
    yField: String,
    title: String = "Test",
    styleParams: [String: String] = [:],
    semanticParams: [String: String] = [:]
) -> WorkbenchPlotPayload {
    WorkbenchPlotPayload(
        workflowID: workflowID,
        workflowDisplayName: workflowID,
        title: title,
        axisMapping: WorkbenchAxisMapping(xField: xField, yField: yField),
        series: [WorkbenchPlotSeries(label: "S", x: [1.0], y: [1.0], sourceRef: sourceRef)],
        semanticParams: semanticParams,
        styleParams: styleParams
    )
}
