import Foundation
import Testing
@testable import SpinLabApp

@Suite("Registry pre-fill (phase B, C15)")
struct RegistryPrefillTests {
    private func registryRow() -> (LibrarySample, LibraryBatch) {
        let sample = LibrarySample(id: "PN122-A", displayName: "PN122 STO(001)", batchId: "PN122", substrateRaw: "STO(001)", substrateDisplay: "STO(001)",
                                   substrateTokens: [], substrateTags: [], metadata: [:], numericTags: [:], numericDisplay: [:], updatedAt: Date())
        let batch = LibraryBatch(id: "PN122", displayName: "PN122", sheetName: "S", metadata: [
            "生长温度": "700", "氧压": "100mT", "靶机距": "45", "镜前60mJ，激光252mJ (22.1kV)": "x", "能量": "镜前60mJ，激光252mJ (22.1kV)", "厚度": "2000 ps", "靶": "SRO"
        ], numericTags: [:], numericDisplay: [:], sampleKeys: [], updatedAt: Date())
        return (sample, batch)
    }

    @Test("Pre-fill uses the one alias table and normalizer; unknown Registry text stays visible as pending")
    func prefillThroughSharedRules() throws {
        let (sample, batch) = registryRow()
        let classifier = SubstrateSemanticClassifier(compiled: SpinLabRuleProvider.shared.ruleSet().compiled)
        let prefill = RegistryPrefill.make(registrySamples: [sample], registryBatch: batch, existing: nil, rules: .builtin, classifier: classifier)
        #expect(prefill.batchId == "PN122" && prefill.growthTypeID == "pld")
        #expect(prefill.inputs["growthTemperature"] == "700" && prefill.inputs["oxygenPressure"] == "100")
        #expect(prefill.inputs["sampleHeight"] == "45" && prefill.inputs["frontEnergy"] == "60" && prefill.inputs["laserOutputEnergy"] == "252")
        #expect(prefill.inputs["growthPulseCount"] == "2000")
        #expect(prefill.pending.contains { $0.key == "靶" && $0.raw == "SRO" })
        #expect(prefill.substrates.count == 1)
    }

    @Test("PN122: a Native Sample already exists in the Batch with the same substrate: hint only, nothing is created or merged")
    func pn122Hint() throws {
        let (sample, batch) = registryRow()
        let native = LibrarySample(id: "smp_native", displayName: "PN122 - STO(001)", batchId: "PN122", substrateRaw: "STO(001)", substrateDisplay: "STO(001)",
                                   substrateTokens: [], substrateTags: [], metadata: [:], numericTags: [:], numericDisplay: [:], updatedAt: Date(),
                                   sampleUID: "smp_native", origin: "native")
        let other = LibrarySample(id: "smp_other", displayName: "PN122 - LAO", batchId: "PN122", substrateRaw: "LAO(001)", substrateDisplay: "LAO(001)",
                                  substrateTokens: [], substrateTags: [], metadata: [:], numericTags: [:], numericDisplay: [:], updatedAt: Date(), sampleUID: "smp_other", origin: "native")
        let index = LibraryIndex(createdAt: Date(), updatedAt: Date(), registryInternalPath: nil, registrySourcePath: nil, batches: [batch], samples: [native, other])
        let classifier = SubstrateSemanticClassifier(compiled: SpinLabRuleProvider.shared.ruleSet().compiled)
        let prefill = RegistryPrefill.make(registrySamples: [sample], registryBatch: batch, existing: index, rules: .builtin, classifier: classifier)
        #expect(prefill.possibleExisting.map(\.uid) == ["smp_native"])
        #expect(index.samples.count == 2)   // the pre-fill never changes the Library
    }
}
