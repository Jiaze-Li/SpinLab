import Foundation
import Testing
@testable import SpinLabApp

/// Reads the shipped rules directly, so it never touches the process-wide Rules Book.
@Suite("Substrate material is not read out of the middle of a word")
struct SubstrateMidWordMaterialTests {

    private func compiled() throws -> FilenameRuleSet.CompiledRules {
        try withTempRulesDirectory(prefix: "SL-substrate-midword") { _, paths in
            seedBundledRulesForTest(at: paths)
            var rules = FilenameRuleSet.fallback()
            let file = try JSONDecoder().decode(SubstrateFile.self, from: Data(contentsOf: paths.sampleIdentificationURL))
            rules.substrateConfig = file.substrate
            _ = rules.compile()
            return rules.compiled
        }
    }

    private struct SubstrateFile: Decodable { var substrate: FilenameRuleSet.SubstrateConfig }

    @Test("a word that merely contains a material's letters is unknown",
          arguments: ["CustomSubstrateUnknownChemical", "Custom glass", "Polystonia"])
    func midWordIsNotAMaterial(name: String) throws {
        let compiled = try compiled()
        #expect(SubstrateSemanticClassifier(compiled: compiled).material(inSegment: name) == nil)
    }

    @Test("usual spellings still name the material",
          arguments: ["STO", "sto(111)", "HF STO(111)", "NbSTO", "NSTO111", "Nb:STO", "STOsubstrate", "掺铌STO衬底"])
    func usualSpellings(name: String) throws {
        let compiled = try compiled()
        #expect(SubstrateSemanticClassifier(compiled: compiled).material(inSegment: name) == "STO")
    }

    @Test("the compound-segment matcher applies the same material rule")
    func compoundSegmentMatcher() throws {
        let sto = try #require(try compiled().substrateMaterialEntries.first { $0.displayName == "STO" })
        #expect(!sto.matches(normalizedSegmentTokens: ["CUSTOM", "GLASS"], segment: "Custom glass"))
        #expect(sto.matches(normalizedSegmentTokens: ["NBSTO"], segment: "NbSTO"))
    }

    @Test("treatments keep plain contains matching")
    func treatmentsUnchanged() throws {
        let compiled = try compiled()
        #expect(SubstrateSemanticClassifier(compiled: compiled).treatments(inSegment: "BHFetched").contains("HF"))
    }
}
