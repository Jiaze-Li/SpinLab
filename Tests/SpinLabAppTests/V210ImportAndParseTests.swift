import Foundation
import Testing
@testable import SpinLabApp

@MainActor
@Suite("V2.1.0 Import And Parse", .rulesGlobalState)
struct V210ImportAndParseTests {
    @Test("managed storage applies allow list and explicit ignore list")
    func managedStorageFiltersByExtensionRules() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spinlab-tests-\(UUID().uuidString)", isDirectory: true)
        let input = root.appendingPathComponent("input", isDirectory: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let names = [
            "a.dat",
            "b.lvm",
            "c.txt",
            "d.csv",
            "e.gph"
        ]
        for name in names {
            let url = input.appendingPathComponent(name)
            try Data("content-\(name)".utf8).write(to: url)
        }

        let imported = InboxImportFilterService().scanMeasurementSourceFiles(
            from: [input],
            allowedFileExtensions: ["dat", "lvm", "txt", "csv"],
            ignoredFileExtensions: ["gph"]
        )
        let importedNames = Set(imported.map(\.lastPathComponent))

        #expect(imported.count == 4)
        #expect(importedNames == Set(["a.dat", "b.lvm", "c.txt", "d.csv"]))
        #expect(!importedNames.contains("e.gph"))
    }

    @Test("scan passes both same-name paths to the content check and visits each path once")
    func scanKeepsSameNameForContentCheck() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("spinlab-tests-\(UUID().uuidString)", isDirectory: true)
        let left = root.appendingPathComponent("left", isDirectory: true)
        let right = root.appendingPathComponent("right", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileName = "XY_90shift_80K_PN39_STO111_wafer_ch2_AMR.dat"
        let contents = Data("same-content".utf8)
        try contents.write(to: left.appendingPathComponent(fileName))
        try contents.write(to: right.appendingPathComponent(fileName))

        let imported = InboxImportFilterService().scanMeasurementSourceFiles(
            from: [left, right, left],
            allowedFileExtensions: ["dat"]
        )

        #expect(imported.count == 2)
        let expected = [left, right].map { $0.appendingPathComponent(fileName).resolvingSymlinksInPath().path }
        #expect(Set(imported.map { $0.resolvingSymlinksInPath().path }) == Set(expected))
    }

    @Test("import pipeline rejects gph files even if they are passed in")
    func importPipelineRejectsGph() throws {
        let temp = FileManager.default.temporaryDirectory
        let sourceURL = temp.appendingPathComponent("sample.gph")
        let managedURL = temp.appendingPathComponent("\(UUID().uuidString)-sample.gph")
        let file = ImportedMeasurementFile(
            fileName: "sample.gph",
            sourceFileURL: managedURL,
            originalFileURL: sourceURL
        )

        let imported = WorkflowRegistry.shared
            .defaultBundle()
            .importPipeline
            .importFiles([file])
        #expect(imported.isEmpty)
    }

    @Test("parser emits workflow and default sample from parent folder fallback")
    func parserEmitsParentDerivedDefaultSampleKey() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/PN40/RT_run/RT_1mA_ch1_AMR.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.workflowID == "RT")
        #expect(parsed.fileSampleKey == "PN40")
        #expect(parsed.folderDerivedSampleKeys == ["PN40"])
        #expect(parsed.temperature == nil)
    }

    @Test("workflow uses file token when file and parent provide conflicting workflow categories")
    func parserPrefersFileWorkflowOverParentWorkflowCategory() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/20260317_PN49to61_RT_MR_AHE/RT_1mA_ch1_PN59_ch2_PN60_ch3_PN61_wafer.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.workflowID == "RT")
    }

    @Test("parser keeps channel substrate tags out of file-level substrate tags")
    func parserSeparatesFileAndChannelScopesByFirstChannelToken() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/RT_1mA_ch1_PN36_ch2_PN36_HF_STO111_ch3_PN37_wafer.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.substrateTags.isEmpty)
        #expect(parsed.channelHints.count == 3)

        let ch1 = parsed.channelHints.first(where: { $0.channel == "ch1" })
        #expect(ch1?.sampleID == "PN36")
        #expect(ch1?.tags.isEmpty == true)

        let ch2 = parsed.channelHints.first(where: { $0.channel == "ch2" })
        #expect(ch2?.sampleID == "PN36 STO HF 111")
        #expect(ch2?.tags == ["STO", "HF", "111"])

        let ch3 = parsed.channelHints.first(where: { $0.channel == "ch3" })
        #expect(ch3?.sampleID == "PN37")
        #expect(ch3?.tags.isEmpty == true)
    }

    @Test("parser emits conflict warning when filename and folder sample ids disagree")
    func parserEmitsConflictWarningForDisjointFileAndFolderSamples() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/PN40/RT_run/RT_1mA_PN41_AMR.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.sampleIDs.contains("PN40"))
        #expect(parsed.sampleIDs.contains("PN41"))
        #expect(parsed.warnings.contains(where: { $0.lowercased().contains("conflict") }))
    }

    @Test("parser extracts PN sample ID from a glued token")
    func parserExtractsPNFromGluedToken() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/misc/20260430140313PN80_001_180deg_3w__Position_0.000000 degree_Iac_0.001000 A_T_50.004 K_Vg_0.000000 V_Ig_0.000000 A.lvm")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.sampleIDs.contains("PN80"))
        #expect(parsed.fileSampleKey == "PN80")
    }

    @Test("parser does not extract sample IDs from embedded letter prefixes")
    func parserDoesNotExtractPNFromEmbeddedLetters() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/misc/alphaPN80_001_180deg_3w__Position_0.000000 degree_Iac_0.001000 A_T_50.004 K_Vg_0.000000 V_Ig_0.000000 A.lvm")

        let parsed = parser.parse(from: fileURL)

        #expect(!parsed.sampleIDs.contains("PN80"))
        #expect(parsed.fileSampleKey == nil)
    }

    @Test("parser score arbitration selects unique winner when no single-source shortcut applies")
    func parserSelectsUniqueScoreArbitrationWinner() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/PN40/RT_run/RT_1mA_PN40_PN41_ch1_PN40_ch2_PN41_AMR.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.fileSampleKey == "PN40")
        #expect(!parsed.warnings.contains(where: { $0.lowercased().contains("ambiguous") }))
    }

    @Test("parser leaves default sample empty when top score arbitration ties")
    func parserLeavesDefaultSampleEmptyOnArbitrationTie() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/misc/RT_1mA_PN40_PN41_ch1_PN40_ch2_PN41_AMR.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.fileSampleKey == nil)
        #expect(parsed.warnings.contains(where: { $0.lowercased().contains("arbitration is ambiguous") }))
    }

    @Test("channel-only winner is selected without ambiguity warning under channel-first priority")
    func parserSelectsChannelOnlyWinnerWithoutAmbiguityWarning() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/misc/RT_1mA_ch1_PN40_ch2_AMR.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.fileSampleKey == "PN40")
        #expect(!parsed.warnings.contains(where: { $0.lowercased().contains("ambiguous") }))
    }

    @Test("single file sample shortcut wins before score aggregation")
    func parserSingleFileSampleShortcutWinsBeforeScoring() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/PN42/RT_run/RT_1mA_PN40_ch1_PN42_ch2_AMR.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.fileSampleKey == "PN40")
        #expect(!parsed.warnings.contains(where: { $0.lowercased().contains("score fallback") }))
    }

    @Test("file-only winner is high-confidence and does not emit score fallback warning")
    func parserDoesNotWarnForFileOnlyWinner() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/misc/RT_PN40_PN41_1mA_ch1_PN40_ch2_AMR.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.fileSampleKey == "PN40")
        #expect(!parsed.warnings.contains(where: { $0.lowercased().contains("score fallback") }))
    }

    @Test("folder-derived sample wins over single-channel promotion when no file-scope sample exists")
    func parserFolderSampleWinsOverSingleChannelPromotionWithNoFileScope() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/PN40/RT_run/RT_1mA_ch1_PN41_AMR.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.fileSampleKey == "PN40")
    }

    @Test("score aggregation lets channel evidence outrank split file and folder evidence")
    func parserScoreAggregationLetsChannelEvidenceOutrankFileAndFolder() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/PN42/RT_run/RT_PN40_PN41_1mA_ch1_PN42_ch2_PN43_AMR.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.fileSampleKey == "PN42")
        #expect(!parsed.warnings.contains(where: { $0.lowercased().contains("ambiguous") }))
    }

    @Test("trailing file-level condition after channels is still parsed as global condition")
    func parserParsesTrailingFileLevelConditionAfterChannels() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/misc/C1_PN21_STO_001_C2_PN21_STO_111_C3_PN20_STO_001_80K.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.channelHints.count == 3)
    }

    @Test("channel test-content tokens are not interpreted as channel sample keys")
    func parserKeepsChannelTestContentOutOfChannelSampleKeys() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(
            fileURLWithPath: "/tmp/misc/XY_90shift_80K_PN36_original_STO111_wafer_ch2_AMR_ch3_PHE_8T_1mA.dat"
        )

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.fileSampleKey == "PN36")
        #expect(parsed.deviceName == "wafer")
        #expect(parsed.typedConditions["phiOffset"] == .quantity(90, unit: "deg"))
        #expect(parsed.channelHints.first(where: { $0.channel == "ch2" })?.sampleID == nil)
        #expect(parsed.channelHints.first(where: { $0.channel == "ch3" })?.sampleID == nil)
    }

    @Test("parser falls back to file stem when no workflow token is detected")
    func parserFallsBackToFileStemWithoutWorkflowMatch() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/PN40/misc/unknown_pattern_file.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.workflowID == nil)
        #expect(parsed.measurementName == "unknown_pattern_file")
    }

    @Test("parser extracts exact instrument-labelled temperature without rounding")
    func parserRecognizesExactInstrumentLabelledTemperature() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/PN69/RT_run/20260328000728_3w_0deg_O_Position_0.000000 degree_Iac_0.001000 A_T_160.002 K_Vg_0.000000 V_Ig_0.000000 A.lvm")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.temperature == "160.002 K")
        #expect(parsed.deviceName == "0deg")
    }

    @Test("parser keeps parent folder whitespace as sample delimiter")
    func parserKeepsParentFolderWhitespaceAsSampleDelimiter() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(
            fileURLWithPath: "/tmp/3w/PN76 111/30deg/20260430220118PN76_111_30deg_3w__Position_0.000000 degree_Iac_0.001000 A_T_30.000 K_Vg_0.000000 V_Ig_0.000000 A.lvm"
        )

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.fileSampleKey == "PN76")
        #expect(parsed.sampleName == "PN76 111")
        #expect(parsed.sampleIDs.contains("PN76"))
        #expect(!parsed.sampleIDs.contains("PN76111"))
        #expect(parsed.substrateTags == ["111"])
        #expect(parsed.temperature == "30 K")
        #expect(parsed.deviceName == "30deg")
    }

    @Test("parser keeps whitespace-delimited sample tokens")
    func parserKeepsWhitespaceDelimitedSampleTokensWhileCompactingSpacedConditionUnits() throws {
        let ruleSet = try loadBundledRuleSetForTests()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/PN76 111/RT_run/RT_1 mA_80 K.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.sampleName == "PN76 111")
        #expect(parsed.fileSampleKey == "PN76")
    }

    @Test("parser respects configured folder sources when evaluating folder conditions")
    func parserRespectsConfiguredFolderSourcesForConditions() throws {
        var ruleSet = try loadBundledRuleSetForTests()
        ruleSet.sources = [.file, .parent]
        ruleSet.loadWarnings = ruleSet.compile()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let fileURL = URL(fileURLWithPath: "/tmp/80K/PN76 111/RT_run/sample.dat")

        let parsed = parser.parse(from: fileURL)

        #expect(parsed.fileSampleKey == "PN76")
        #expect(parsed.temperature == nil)
    }

    private func loadBundledRuleSetForTests() throws -> FilenameRuleSet {
        let result = loadSeededRulesForTest()
        guard result.metadata.sourceLabel != "Fallback" else {
            throw NSError(domain: "V210Tests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Bundle rules unavailable: \(result.ruleSet.loadWarnings.joined(separator: "; "))"
            ])
        }
        return result.ruleSet
    }

    // MARK: - s11 decode compat tests

    @Test("MatchSpec {type,value} decodes and evaluates correctly")
    func matchSpecWithoutScopeDecodesAsTokens() throws {
        let json = """
        {
          "version": 5,
          "tokenization": {"separators": "_- ()", "caseFold": "preserve"},
          "sources": ["file"],
          "sampleId": {"matches": []},
          "measurementNameRules": [],
          "measurementTagRules": [
            {"match": {"type": "equals", "value": "AMR"}, "value": "AMR"}
          ],
          "channel": {"aliases": {}}
        }
        """
        let data = try #require(json.data(using: .utf8))
        var ruleSet = try JSONDecoder().decode(FilenameRuleSet.self, from: data)
        _ = ruleSet.compile()

        let tags = ruleSet.measurementTags(from: ["AMR", "other"])
        #expect(tags == ["AMR"])
    }
}
