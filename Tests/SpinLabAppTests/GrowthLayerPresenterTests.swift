import Foundation
import Testing
@testable import SpinLabApp

@Suite("Growth layer presentation (phase B)")
struct GrowthLayerPresenterTests {
    private func growth(_ id: String, type: String, uids: [String], params: [String: GrowthValue], pending: [GrowthPendingItem] = []) -> LibraryGrowth {
        LibraryGrowth(id: id, growthTypeId: type, occurredOn: "2026-11-30", sampleUIDs: uids, parameters: params, pending: pending, rulesVersion: "v",
                      creation: GrowthOperationRecord(id: id, digest: "d"), recordedAt: Date(), updatedAt: Date())
    }

    @Test("A/B/C: layers are derived per Sample, with English labels and units; a removed config field stays visible")
    func layersPerSample() {
        let sro = growth("g1", type: "pld", uids: ["A", "B", "C"], params: ["material": .text("SRO"), "oxygenPressure": .double(100), "growthPulseCount": .integer(2000), "legacyThing": .text("kept")],
                         pending: [GrowthPendingItem(key: "growthTemperature", raw: "about 700", reason: .unparseable)])
        let co = growth("g2", type: "sputtering", uids: ["A", "B"], params: ["material": .text("Co"), "filmThickness": .double(7)])
        let record = GrowthBatchRecord(schemaVersion: 1, growths: [sro, co])
        let a = GrowthLayerPresenter.layers(forSampleUID: "A", in: record, rules: .builtin)
        let c = GrowthLayerPresenter.layers(forSampleUID: "C", in: record, rules: .builtin)
        #expect(a.map(\.typeLabel) == ["PLD", "Sputtering"] && a.map(\.layerNumber) == [1, 2])
        #expect(c.count == 1 && c[0].layerNumber == 1)
        let rows = Dictionary(uniqueKeysWithValues: a[0].rows.map { ($0.label, $0) })
        #expect(rows["Oxygen Pressure"]?.value == "100 mTorr" && rows["Growth Pulses"]?.value == "2000 pulses")
        #expect(rows["legacyThing"]?.value == "kept")
        #expect(rows["Growth Temperature"]?.isPending == true && rows["Growth Temperature"]?.value == "about 700")
        #expect(a[1].rows.first { $0.label == "Film Thickness" }?.value == "7 nm")
    }
}
