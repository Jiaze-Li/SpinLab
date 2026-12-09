import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Task 11 P5a §4.5 — every field comes from the nearest layer that states it; layers never merge.
@Suite("Nearest-layer filename parsing")
struct P5aNearestLayerParserTests {
    private func parse(_ path: String) throws -> SpinLabDomain.ParsedFilenameHints {
        let result = RuleLoader.shared.loadFromBundleOnly()
        try #require(result.metadata.sourceLabel != "Fallback")
        return FilenameRuleParser(ruleSet: result.ruleSet).parse(from: URL(fileURLWithPath: path))
    }

    @Test("The 3ω CSV path reaches PN120 and 0deg through the 110 and the dated folder above")
    func csvPath() throws {
        let p = try parse("/x/20261029_PN119_3w/PN120_110_0deg_3w/PN120_001_0deg_3w/PPMS_20261029_132550/PPMS_20261029_132550.csv")
        #expect(p.fileSampleKey == "PN120")
        #expect(p.deviceName == "0deg")
        #expect(p.warnings.contains { $0.contains("PN119") || $0.contains("PN120_110") })
    }

    @Test("A file name decides over folders, a nearer folder over a farther one, both with a warning and no ambiguity")
    func nearestWins() throws {
        let file = try parse("/x/PN40/RT_run/RT_1mA_PN41_AMR.dat")
        #expect(file.fileSampleKey == "PN41")
        #expect(file.warnings.contains { $0.contains("PN40") })
        let folders = try parse("/x/PN50/PN51/run/data.dat")
        #expect(folders.fileSampleKey == "PN51")
        #expect(folders.warnings.contains { $0.contains("PN50") })
    }

    @Test("Two different samples in the same layer stay ambiguous")
    func sameLayerAmbiguous() throws {
        let p = try parse("/x/PN60_PN61/run/data.dat")
        #expect(p.fileSampleKey == nil)
    }

    @Test("Only a far layer is enough, up to four folders up; a fifth is not read")
    func farLayers() throws {
        #expect(try parse("/x/PN70/a/b/c/data.dat").fileSampleKey == "PN70")
        #expect(try parse("/x/PN70/a/b/c/d/data.dat").fileSampleKey == nil)
    }

    @Test("Batch and substrate come from one layer, never one from each")
    func noStitching() throws {
        let p = try parse("/x/111/PN76/run/data.dat")
        #expect(p.fileSampleKey == "PN76")
        #expect(p.substrateTags.isEmpty)
    }
}
