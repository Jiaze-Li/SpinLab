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

    @Test("Several conditions must hold in one layer; mixed-layer samples do not match and the matched layer is reported")
    func singleLayerConditions() {
        let layers: [[String: Double]] = [["growthTemperature": 700, "oxygenPressure": 100], ["growthTemperature": 650, "oxygenPressure": 200]]
        let both700and200 = [GrowthSearchFacts.Condition(tagIDs: ["growthTemperature"], expected: 700, tolerance: 1),
                             GrowthSearchFacts.Condition(tagIDs: ["oxygenPressure"], expected: 200, tolerance: 1)]
        #expect(GrowthSearchFacts.firstLayerSatisfying(both700and200, layers: layers) == nil)
        let second = [GrowthSearchFacts.Condition(tagIDs: ["growthTemperature"], expected: 650, tolerance: 1),
                      GrowthSearchFacts.Condition(tagIDs: ["oxygenPressure"], expected: 200, tolerance: 1)]
        #expect(GrowthSearchFacts.firstLayerSatisfying(second, layers: layers) == 1)
        #expect(GrowthSearchFacts.firstLayerSatisfying([], layers: layers) == nil)
        // Library filter uses the same rule.
        let sample = LibrarySample(id: "s", displayName: "PN1", batchId: "PN1", substrateRaw: "", substrateDisplay: "", substrateTokens: [], substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:], sourceSheetName: nil, sourceRowNumber: nil, updatedAt: Date())
        var filters = LibrarySearchFilters(batchText: "", substrateText: "", keywordText: "", oxygen: 200, temperature: 700, energy: nil,
                                           oxygenTolerance: 1, temperatureTolerance: 1, energyTolerance: nil)
        #expect(!LibraryViewComputationService().matchesSearch(sample: sample, filters: filters, growthLayers: layers))
        filters.temperature = 650
        #expect(LibraryViewComputationService().matchesSearch(sample: sample, filters: filters, growthLayers: layers))
    }

    @Test("Workbench: numeric terms are answered by one layer; adopted Batches never fall back to legacy values")
    func workbenchSingleLayerNoFallback() {
        let layers: [[String: Double]] = [["growthTemperature": 700, "oxygenPressure": 100], ["growthTemperature": 650, "oxygenPressure": 200]]
        func ok(_ terms: [(value: Double, field: String, fallbackToken: String)], legacy: [String: Double] = [:], tokens: Set<String> = [], _ layers: [[String: Double]]?) -> Bool {
            SearchWorkflowMeasurementsUseCase.numericTermsSatisfied(terms, sampleNumericTags: legacy, tokens: tokens, growthLayers: layers)
        }
        let t700 = (value: 700.0, field: "生长温度", fallbackToken: "700c")
        let p200 = (value: 200.0, field: "氧压", fallbackToken: "200mt")
        let t650 = (value: 650.0, field: "生长温度", fallbackToken: "650c")
        #expect(!ok([t700, p200], layers))
        #expect(ok([t650, p200], layers))
        #expect(ok([t700], layers))
        // Adopted but this Sample has no layer value: legacy numbers and text tokens must not answer.
        #expect(!ok([t700], legacy: ["生长温度": 700], tokens: ["700c"], []))
        #expect(!ok([t700], legacy: ["生长温度": 700], tokens: ["700c"], [["sputterPower": 40]]))
        // No Growth record (legacy Batch): old behaviour is unchanged.
        #expect(ok([t700], legacy: ["生长温度": 700], nil))
        #expect(ok([t700], tokens: ["700c"], nil))
    }
}
