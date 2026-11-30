import Foundation
import Testing
@testable import SpinLabApp

@Suite("Growth search facts (phase B consumers)")
struct GrowthSearchFactsTests {
    private func record() -> GrowthBatchRecord {
        func g(_ id: String, _ type: String, _ uids: [String], _ p: [String: GrowthValue]) -> LibraryGrowth {
            LibraryGrowth(id: id, growthTypeId: type, occurredOn: "2026-11-30", sampleUIDs: uids, parameters: p, pending: [], rulesVersion: "v", creation: GrowthOperationRecord(id: id, digest: "d"), recordedAt: Date(), updatedAt: Date())
        }
        return GrowthBatchRecord(schemaVersion: 1, growths: [
            g("g1", "pld", ["A", "B", "C"], ["growthTemperature": .double(700), "oxygenPressure": .double(100)]),
            g("g2", "sputtering", ["A", "B"], ["sputterPower": .double(40), "growthTemperature": .unknown])
        ])
    }

    @Test("Layers are matched one by one, never merged; missing is nil, not a mismatch")
    func perLayer() {
        let r = record()
        let a = GrowthSearchFacts.layerNumbers(forSampleUID: "A", in: r)
        let c = GrowthSearchFacts.layerNumbers(forSampleUID: "C", in: r)
        #expect(a.count == 2 && c.count == 1)
        let temp = GrowthSearchFacts.tagIDs(forField: "生长温度")
        #expect(GrowthSearchFacts.matches(tagIDs: temp, expected: 700, tolerance: 1, layers: a) == true)
        #expect(GrowthSearchFacts.matches(tagIDs: temp, expected: 800, tolerance: 1, layers: a) == false)
        #expect(GrowthSearchFacts.matches(tagIDs: ["sputterPower"], expected: 40, tolerance: 1, layers: c) == nil)
        #expect(GrowthSearchFacts.matches(tagIDs: ["sputterPower"], expected: 40, tolerance: 1, layers: a) == true)
        #expect(GrowthSearchFacts.matches(tagIDs: ["laserVoltage"], expected: 0, tolerance: 1, layers: a) == nil)
    }

    @Test("Library filter and Workbench numeric terms use the layers")
    func consumers() {
        let layers = GrowthSearchFacts.layerNumbers(forSampleUID: "A", in: record())
        #expect(SearchWorkflowMeasurementsUseCase.numericTermsSatisfied([(value: 700, field: "生长温度", fallbackToken: "700c")], sampleNumericTags: [:], tokens: [], growthLayers: layers))
        #expect(!SearchWorkflowMeasurementsUseCase.numericTermsSatisfied([(value: 900, field: "生长温度", fallbackToken: "900c")], sampleNumericTags: [:], tokens: [], growthLayers: layers))
        // No layer carries 氧压 for a Sputtering-only sample: falls back to the text rule (token absent → false).
        let onlyCo = [["sputterPower": 40.0]]
        #expect(!SearchWorkflowMeasurementsUseCase.numericTermsSatisfied([(value: 100, field: "氧压", fallbackToken: "100mt")], sampleNumericTags: [:], tokens: [], growthLayers: onlyCo))
    }
}
