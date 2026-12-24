import Foundation
import Testing
@testable import SpinLabApp

@Suite("V2.1.4 Registry sheet filter")
struct V214RegistryRuleBookTests {
    @Test("system log sheets, unnamed sheets and configured overview sheets are skipped; data sheets are read")
    func skipsSheetsWithoutSamples() {
        let excluded: Set<String> = ["实验大纲"]
        for name in ["__metadata_sync_log", "__numeric_tags_log", "  ", "实验大纲"] {
            #expect(RegistrySheetFilter.shouldSkipSheet(named: name, excludedSheetNames: excluded), "\(name)")
        }
        #expect(!RegistrySheetFilter.shouldSkipSheet(named: "PN", excludedSheetNames: excluded))
        #expect(!RegistrySheetFilter.shouldSkipSheet(named: "实验大纲", excludedSheetNames: []), "no built-in exclusion")
    }
}
