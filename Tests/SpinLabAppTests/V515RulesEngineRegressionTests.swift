import Foundation
import Testing
@testable import SpinLabApp

@Suite("V5.1.5 Rules Engine Regression", .serialized, .rulesGlobalState)
struct V515RulesEngineRegressionTests {

    private func writeWorkflowJSON(
        to url: URL,
        entries: [(id: String, displayName: String, conditionFieldIDs: [String])]
    ) throws {
        let workflows = entries.map { entry -> [String: Any] in
            [
                "id": entry.id,
                "displayName": entry.displayName,
                "matchRules": [
                    [
                        "type": "equals",
                        "value": entry.id
                    ]
                ],
                "conditionFieldIDs": entry.conditionFieldIDs
            ]
        }
        let json: [String: Any] = ["version": 1, "workflows": workflows, "measurementTagRules": []]
        let data = try JSONSerialization.data(withJSONObject: json, options: .prettyPrinted)
        try data.write(to: url)
    }

    // MARK: - Routing (measurement name)

    @Test("MR filename routes to MR")
    func routingMR() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_300K_1T.dat"))
        #expect(hints.measurementName == "MR")
    }

    @Test("AHE filename routes to ahe (workflow id is lowercase)")
    func routingAHE() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_AHE_300K.dat"))
        #expect(hints.measurementName == "ahe")
    }

    @Test("3w filename routes to 3w")
    func routing3w() throws {
        withBundledRules { provider in
            let parser = FilenameRuleParser(ruleSet: provider.ruleSet())
            let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_3w.dat"))
            #expect(hints.measurementName == "3w")
        }
    }

    @Test("IV_1w filename routes to IV with harmonic metadata")
    func routingIV1w() throws {
        try withTempRulesBook(prefix: "SL-route-iv-1w") { paths, _ in
            try writeWorkflowJSON(
                to: paths.workflowURL,
                entries: [
                    (id: "IV", displayName: "IV", conditionFieldIDs: []),
                    (id: "3w", displayName: "3w", conditionFieldIDs: [])
                ]
            )
            let parser = FilenameRuleParser(ruleSet: RuleLoader.shared.reloadCached().ruleSet)
            let hints = parser.parse(from: URL(fileURLWithPath: "/data/20260616214105_PN80_001_150deg_IV_1w_0T_sample.lvm"))
            #expect(hints.measurementName == "IV")
            #expect(hints.workflowID == "IV")
            #expect(hints.conditionValues["harmonic"] == "1w")
        }
    }

    @Test("IV_3w filename routes to IV with harmonic metadata")
    func routingIV3w() throws {
        try withTempRulesBook(prefix: "SL-route-iv-3w") { paths, _ in
            try writeWorkflowJSON(
                to: paths.workflowURL,
                entries: [
                    (id: "IV", displayName: "IV", conditionFieldIDs: []),
                    (id: "3w", displayName: "3w", conditionFieldIDs: [])
                ]
            )
            let parser = FilenameRuleParser(ruleSet: RuleLoader.shared.reloadCached().ruleSet)
            let hints = parser.parse(from: URL(fileURLWithPath: "/data/20260616214105_PN80_001_150deg_IV_3w_0T_sample.lvm"))
            #expect(hints.measurementName == "IV")
            #expect(hints.workflowID == "IV")
            #expect(hints.conditionValues["harmonic"] == "3w")
            #expect(hints.warnings.contains("Ignored lower match: 3w"))
        }
    }

    @Test("3w-only order still routes standalone 3w files to 3w")
    func routingStandalone3wWithOnly3wWorkflow() throws {
        try withTempRulesBook(prefix: "SL-route-3w") { paths, _ in
            try writeWorkflowJSON(
                to: paths.workflowURL,
                entries: [
                    (id: "3w", displayName: "3w", conditionFieldIDs: [])
                ]
            )
            let parser = FilenameRuleParser(ruleSet: RuleLoader.shared.reloadCached().ruleSet)
            let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_3w.dat"))
            #expect(hints.measurementName == "3w")
            #expect(hints.workflowID == "3w")
        }
    }

    @Test("RT filename routes to RT")
    func routingRT() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_RT_1mA.dat"))
        #expect(hints.measurementName == "RT")
    }

    @Test("XY filename routes to XY")
    func routingXY() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_XY.dat"))
        #expect(hints.measurementName == "XY")
    }

    // MARK: - Measurement tags

    @Test("measurement tokens produce their tags", arguments: [
        ("AMR", "AMR"), ("PHE", "PHE"), ("RXX", "Rxx"), ("RXY", "Rxy")
    ])
    func measurementTokenProducesTag(token: String, tag: String) throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_\(token).dat"))
        #expect(hints.measurementTags.contains(tag))
    }

    // MARK: - Batch prefix (sample IDs)

    @Test("PN prefix matches as sample ID")
    func batchPrefixPN() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR.dat"))
        #expect(hints.sampleIDs.contains("PN20"))
    }

    @Test("PT prefix matches as sample ID")
    func batchPrefixPT() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PT5_MR.dat"))
        #expect(hints.sampleIDs.contains("PT5"))
    }

    @Test("SL prefix matches as sample ID")
    func batchPrefixSL() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/SL1_MR.dat"))
        #expect(hints.sampleIDs.contains("SL1"))
    }

    @Test("non-prefix token is not matched as sample ID")
    func batchPrefixNoMatch() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/XX99_MR.dat"))
        #expect(hints.sampleIDs.isEmpty)
    }

    // MARK: - Unit suffix conditions

    @Test("temperature: K suffix extracted")
    func conditionTemperatureK() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_300K.dat"))
        #expect(hints.conditionValues["temperature"] == "300K")
    }

    @Test("temperature: lowercase k suffix extracted")
    func conditionTemperatureLowercaseK() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_300k.dat"))
        #expect(hints.conditionValues["temperature"] == "300K")
    }

    @Test("current: mA suffix extracted")
    func conditionCurrentmA() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_RT_1mA.dat"))
        #expect(hints.conditionValues["current"] == "1mA")
    }

    @Test("field: T suffix extracted")
    func conditionFieldT() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_300K_1T.dat"))
        #expect(hints.conditionValues["field"] == "1T")
    }

    @Test("field: mT suffix extracted")
    func conditionFieldmT() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_300K_500mT.dat"))
        #expect(hints.conditionValues["field"] == "0.5T")
    }

    @Test("shift: shift suffix extracted")
    func conditionShift() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_90shift.dat"))
        #expect(hints.conditionValues["shift"] == "90shift")
    }

    @Test("leading dash in filename is treated as separator: -10K becomes 10K")
    func conditionTemperatureLeadingDashStripped() throws {
        // '-' is a filename separator, so "-10K" tokenizes to "10K" (sign lost).
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_-10K.dat"))
        #expect(hints.conditionValues["temperature"] == "10K")
    }

    @Test("half-step normalization rounds 4.5K to 5K")
    func conditionTemperatureHalfStepNormalization() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_4.5K.dat"))
        #expect(hints.conditionValues["temperature"] == "5K")
    }

    // MARK: - Substrate matches

    @Test("STO111 token produces STO material and 111 orientation tags")
    func substrateSTOWithOrientation() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_STO111.dat"))
        #expect(hints.substrateTags.contains("STO"))
        #expect(hints.substrateTags.contains("111"))
    }

    @Test("HF token produces HF treatment tag")
    func substrateHFTreatment() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_STO111_HF.dat"))
        #expect(hints.substrateTags.contains("HF"))
    }

    @Test("MGO token produces MgO material tag")
    func substrateMGO() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/data/PN20_MR_MGO.dat"))
        #expect(hints.substrateTags.contains("MgO"))
    }

    // MARK: - Any expansion equivalence

    // MARK: - Legacy evaluator baseline

    // A private reference evaluator that applies the 4 ops directly without
    // the CompiledMatchSpec / NSRegularExpression machinery. Used to cross-check
    // that the compiled engine produces identical results.

    @Test("unit-suffix condition matches (baseline expected values)")
    func unitSuffixConditionBaseline() throws {
        var ruleSet = try loadBundledRuleSet()
        _ = ruleSet.compile()

        let cases: [(token: String, conditionID: String, expected: String?)] = [
            ("300K",   "temperature", "300K"),
            ("1T",     "field",       "1T"),
            ("1mA",    "current",     "1mA"),
            ("90shift","shift",       "90shift"),
            ("foobar", "temperature", nil),
            ("K",      "temperature", nil),
        ]

        for c in cases {
            let engineResult = ruleSet.conditionEvaluation(from: [c.token]).values[c.conditionID]
            #expect(
                engineResult == c.expected,
                "engine: token '\(c.token)' conditionID '\(c.conditionID)': expected \(String(describing: c.expected))"
            )
        }
    }

    @Test("starts-with sample ID matches (baseline expected values)")
    func sampleIDStartsWithBaseline() throws {
        var ruleSet = try loadBundledRuleSet()
        _ = ruleSet.compile()

        let cases: [(token: String, expected: Bool)] = [
            ("PN20",   true),
            ("PT5",    true),
            ("SL1",    true),
            ("XX99",   false),
            ("PN",     false),
            ("pn20",   false),
        ]

        for c in cases {
            let engineIDs = ruleSet.sampleIDs(from: [c.token])
            let engineMatch = engineIDs.contains(c.token)
            #expect(engineMatch == c.expected, "engine: '\(c.token)' expected \(c.expected)")
        }
    }

    // MARK: - Helpers

    private func loadBundledRuleSet() throws -> FilenameRuleSet {
        let result = RuleLoader.shared.loadFromBundleOnly()
        guard result.metadata.sourceLabel != "Fallback" else {
            throw NSError(domain: "V515RegressionTests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Bundle rules unavailable: \(result.warnings.joined(separator: "; "))"
            ])
        }
        return result.ruleSet
    }

    private func decodeRuleSet(_ json: String) throws -> FilenameRuleSet {
        let data = try #require(json.data(using: .utf8))
        return try JSONDecoder().decode(FilenameRuleSet.self, from: data)
    }
}
