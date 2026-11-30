import Foundation
import Testing
@testable import SpinLabApp

@Suite("Growth form definition and Rules Book (phase B)")
struct GrowthFormDefinitionTests {
    @Test("PLD and Sputtering forms come from Tag Dictionary + type config, in config order")
    func formsAreGenerated() throws {
        let pld = try #require(GrowthFormDefinition.make(rules: .builtin, growthTypeID: "pld", labOptions: ["Lab A"], materialOptions: ["SRO"]))
        #expect(pld.fields.first?.tagID == "growthDate")
        #expect(pld.fields.first { $0.tagID == "material" }?.isRequired == true)
        #expect(pld.fields.first { $0.tagID == "material" }?.options == ["SRO"])
        #expect(pld.fields.first { $0.tagID == "oxygenPressure" }?.displayLabel == "Oxygen Pressure (mTorr)")
        let sp = try #require(GrowthFormDefinition.make(rules: .builtin, growthTypeID: "sputtering"))
        #expect(sp.fields.contains { $0.tagID == "sputterPower" } && !sp.fields.contains { $0.tagID == "oxygenPressure" })
        #expect(GrowthFormDefinition.make(rules: .builtin, growthTypeID: "nope") == nil)
    }

    @Test("Blank inputs are unknown, not zero; stored values pre-fill Edit")
    func rawFieldsAndEditInputs() throws {
        let form = try #require(GrowthFormDefinition.make(rules: .builtin, growthTypeID: "pld"))
        let raw = form.rawFields(from: ["material": " SRO ", "growthTemperature": "", "oxygenPressure": "100 mT"])
        #expect(raw == [GrowthRawField("oxygenPressure", "100 mT"), GrowthRawField("material", "SRO")] || Set(raw) == [GrowthRawField("oxygenPressure", "100 mT"), GrowthRawField("material", "SRO")])
        let growth = LibraryGrowth(id: "g", growthTypeId: "pld", occurredOn: "2026-11-30", sampleUIDs: ["u"],
                                   parameters: ["material": .text("SRO"), "growthPulseCount": .integer(2000)], rulesVersion: "v",
                                   creation: GrowthOperationRecord(id: "o", digest: "d"), recordedAt: Date(), updatedAt: Date())
        let inputs = form.inputs(from: growth)
        #expect(inputs["growthDate"] == "2026-11-30" && inputs["growthPulseCount"] == "2000" && inputs["material"] == "SRO")
    }

    @Test("A user increment adds a Growth Type from existing Tags; an invalid one is rejected whole")
    func rulesBookIncrement() throws {
        let custom = GrowthTypeConfig(id: "anneal", label: "Anneal", tagIDs: ["growthDate", "growthTemperature"], requiredTagIDs: ["growthTemperature"])
        let rules = try GrowthRules.make(increment: GrowthRulesIncrement(types: [custom]))
        #expect(GrowthFormDefinition.availableTypes(rules: rules).map(\.id) == ["pld", "sputtering", "anneal"])
        let bad = GrowthTypeConfig(id: "bad", label: "Bad", tagIDs: ["notATag"])
        #expect(throws: GrowthRulesError.self) { _ = try GrowthRules.make(increment: GrowthRulesIncrement(types: [bad])) }
    }

    @Test("Save validation of the Rules file keeps growthRules and rejects a bad increment")
    func ruleFileRoundTrip() throws {
        let json = """
        {"version":2,"registry":{"sampleHeaderAliases":["a"],"batchHeaderAliases":["b"],"substrateHeaderAliases":["c"],"excludedSheetNames":[],"sampleCellSeparators":",","numericKeyAliases":{},"metadataLookupAliases":{}},
         "growthRules":{"aliases":[{"header":"Temp","target":"growthTemperature"}],"types":[]}}
        """
        let draft = try JSONDecoder().decode(LibraryRegistryFileDraft.self, from: Data(json.utf8))
        #expect(draft.growthRules?.aliases.count == 1)
        let again = try JSONDecoder().decode(LibraryRegistryFileDraft.self, from: JSONEncoder().encode(draft))
        #expect(again.growthRules == draft.growthRules)
        let strategy = LibraryRegistryStrategy(runtimeURL: URL(fileURLWithPath: "/dev/null"))
        #expect(strategy.validate(draft, context: StoreContext(dirtyMeasuringCondition: nil, dirtyWorkflow: nil, loadMeasuringConditionFromDisk: { nil }, loadWorkflowFromDisk: { nil })).isEmpty)
        var bad = draft
        bad.growthRules = GrowthRulesIncrement(aliases: [.init(header: "Temp", target: "growthTemperature"), .init(header: "Temp", target: "oxygenPressure")])
        #expect(!strategy.validate(bad, context: StoreContext(dirtyMeasuringCondition: nil, dirtyWorkflow: nil, loadMeasuringConditionFromDisk: { nil }, loadWorkflowFromDisk: { nil })).isEmpty)
        var v1 = draft; v1.version = 1
        #expect(!strategy.validate(v1, context: StoreContext(dirtyMeasuringCondition: nil, dirtyWorkflow: nil, loadMeasuringConditionFromDisk: { nil }, loadWorkflowFromDisk: { nil })).isEmpty)
    }
}
