import Foundation
import Testing
@testable import SpinLabApp

@MainActor
@Suite("V2.2.4 Substrate Match Rule Book")
struct V224SubstrateMatchRuleBookTests {
    @Test("standalone origin token is detected from filename tokens")
    func standaloneOriginTokenIsDetected() {
        let rules = makeRules()
        #expect(rules.hasStandaloneOriginToken(fileName: "PN40_RT_O_ch1_AMR.dat", originalFilePath: nil))
    }

    @Test("single-letter origin token does not falsely match unrelated tokens")
    func originTokenDoesNotFalselyMatchUnrelatedTokens() {
        let rules = makeRules()
        #expect(!rules.hasStandaloneOriginToken(fileName: "PN40_STO111_ch1_AMR.dat", originalFilePath: nil))
    }

    @Test("exactly one fitting Library substrate gives no warning; none or several do")
    func warnsUnlessExactlyOneFits() {
        let rules = makeRules()
        func warning(_ library: [String], _ tags: [String]) -> String? {
            rules.warning(batchName: "PN40", librarySubstrates: library, fileSubstrateTags: tags, allowsOriginToken: true)
        }
        #expect(warning(["HF STO(111)", "baked STO(111)"], ["HF", "STO"]) == nil)
        #expect(warning(["HF STO(111)", "baked STO(111)"], ["STO"])?.contains("Several Library samples of PN40") == true)
        #expect(warning(["baked STO(111)"], ["HF", "STO"])?.contains("No Library sample of PN40") == true)
        #expect(warning(["HF STO(111)", "baked STO(111)"], []) == nil, "the file name states no substrate")
        #expect(warning(["HF STO(111)", "baked STO(111)"], ["QQ9"])?.contains("Several Library samples of PN40") == true, "words the rules do not know")
        #expect(warning(["HF STO(111)"], ["QQ9"]) == nil)
        #expect(warning(["HF STO(111)", " "], ["QQ9"]) == nil, "a sample without a substrate is no candidate")
        #expect(warning(["", " "], ["HF", "STO"]) == nil, "nothing to compare with")
    }

    private func makeRules() -> SubstrateMatchRuleBook {
        withBundledRules { provider in
            SubstrateMatchRuleBook(ruleProvider: provider)
        }
    }
}
