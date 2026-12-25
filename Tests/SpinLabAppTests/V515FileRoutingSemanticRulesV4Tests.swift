import Foundation
import Testing
@testable import SpinLabApp

/// F4 regression coverage: the free-text/filename path (`FileRoutingRuleBook`, exercised here
/// through `SampleKeyNormalizer`) must honor each substrate rule's declared `match.type`
/// (`equals` vs `contains`) — not silently
/// degrade every rule to substring containment. Originally this suite asserted on
/// `FileRoutingSemanticRules`'s internal flattened needle dictionaries (the type that caused
/// the drift); it now asserts on caller-visible canonical-key behavior instead.
@Suite("V5.1.5/5.4.3 FileRoutingRuleBook honors match.type (equals vs contains)")
struct V515FileRoutingSemanticRulesV4Tests {

    private func makeProvider(config: String) throws -> InlineRuleProvider {
        let json = """
        {
            "version": 4,
            "tokenization": { "separators": "_", "caseFold": "preserve" },
            "sources": ["file"],
            "channel": { "aliases": {} },
            "sampleId": { "batchPrefixes": [] },
            "substrateConfig": \(config)
        }
        """
        var ruleSet = try JSONDecoder().decode(FilenameRuleSet.self, from: Data(json.utf8))
        ruleSet.loadWarnings = ruleSet.compile()
        let loadResult = RuleLoader.LoadResult(
            ruleSet: ruleSet,
            metadata: RuleLoader.RuleMetadata(
                schemaVersion: ruleSet.version,
                sourceLabel: "test",
                sourcePath: "",
                contentHash: "test"
            )
        )
        return InlineRuleProvider(loadResult: loadResult)
    }

    private static let config = """
    {
        "materials": [
            { "displayName": "STO", "matches": [
                { "type": "equals", "value": "STO" },
                { "type": "contains", "value": "STO" }
            ]},
            { "displayName": "NGO", "matches": [
                { "type": "equals", "value": "NGO" }
            ]}
        ],
        "treatments": [
            { "displayName": "HF", "matches": [
                { "type": "contains", "value": "hf" }
            ]}
        ],
        "orientations": [
            { "displayName": "001", "matches": [
                { "type": "equals", "value": "001" },
                { "type": "equals", "value": "100" }
            ]},
            { "displayName": "111", "matches": [
                { "type": "equals", "value": "111" }
            ]}
        ]
    }
    """

    private func normalizer(_ provider: InlineRuleProvider) -> SampleKeyNormalizer {
        SampleKeyNormalizer(rules: FileRoutingRuleBook(ruleProvider: provider))
    }

    // NOTE: free-text substrate tokens are split on " /|,;+" (not parens), so "STO(111)"
    // stays one glued token "STO(111)" — production config anticipates this by declaring
    // "STO111"/"STO001"-style equals aliases. These tests use space-separated substrate
    // text ("STO 111") instead.

    @Test("contains-type treatment rule matches substring in free text")
    func containsTreatmentMatches() throws {
        let provider = try makeProvider(config: Self.config)
        let key = normalizer(provider).canonicalKey(from: "PN32-HF STO 111")
        #expect(key == "PN32|HF|STO|111")
    }

    @Test("equals-type orientation alias resolves to its canonical display name")
    func equalsOrientationAliasResolves() throws {
        let provider = try makeProvider(config: Self.config)
        // "100" is an equals-only alias for orientation "001" — must resolve to "001", not "100".
        let key = normalizer(provider).canonicalKey(from: "PN32-STO 100")
        #expect(key == "PN32||STO|001")
    }

    @Test("canonical orientation value round-trips to itself")
    func canonicalOrientationRoundTrips() throws {
        let provider = try makeProvider(config: Self.config)
        let key = normalizer(provider).canonicalKey(from: "PN32-STO 111")
        #expect(key == "PN32||STO|111")
    }

    @Test("equals-only material rule does NOT match as a substring of an unrelated token")
    func equalsOnlyMaterialRejectsSubstringFalsePositive() throws {
        let config = """
        {
            "materials": [
                { "displayName": "Si", "matches": [
                    { "type": "equals", "value": "SI" }
                ]}
            ],
            "treatments": [],
            "orientations": []
        }
        """
        let provider = try makeProvider(config: config)
        // "SILICATE" contains "SI" as a substring, but the rule is equals-only — must NOT match.
        let key = normalizer(provider).canonicalKey(from: "PN32-SILICATE")
        #expect(key == nil, "equals-only rule must not degrade to substring containment (no descriptor resolved)")
    }

    @Test("equals-only rule still matches when the token equals it exactly")
    func equalsOnlyMaterialMatchesExactToken() throws {
        let config = """
        {
            "materials": [
                { "displayName": "Si", "matches": [
                    { "type": "equals", "value": "SI" }
                ]}
            ],
            "treatments": [],
            "orientations": []
        }
        """
        let provider = try makeProvider(config: config)
        let key = normalizer(provider).canonicalKey(from: "PN32-Si")
        #expect(key == "PN32||SI|UNKNOWN")
    }

    // MARK: - Compound-segment cross-path regression (glued material+orientation token)

    /// Regression: "MgO(STO111)" is a compound token — outer material "MgO" plus an
    /// orientation alias "STO111" that happens to embed a DIFFERENT material's `.contains`
    /// needle ("STO"). The segment is tokenized and
    /// equals comes before contains.
    @Test("A glued material(orientation-alias) token keeps the outer material")
    func compoundGluedTokenKeepsOuterMaterial() throws {
        try withBundledRules { provider in

            let freeTextKey = SampleKeyNormalizer(rules: FileRoutingRuleBook(ruleProvider: provider))
                .canonicalKey(from: "PN200-MgO(STO111)")

            #expect(freeTextKey == "PN200||MGO|111")
        }
    }

    /// Generic (non-MgO/STO) cross-entry precedence: within one compound segment, a material
    /// whose own display name is an exact token hit must win over a different, earlier-declared
    /// material whose `.contains` needle only matches as an embedded substring.
    @Test("exact material token outranks an earlier contains-rule substring collision")
    func exactTokenOutranksContainsCollision() throws {
        let config = """
        {
            "materials": [
                { "displayName": "Sub", "matches": [
                    { "type": "contains", "value": "AAA" }
                ]},
                { "displayName": "Exact", "matches": [] }
            ],
            "treatments": [],
            "orientations": [
                { "displayName": "999", "matches": [
                    { "type": "equals", "value": "999" },
                    { "type": "equals", "value": "AAAEXACT" }
                ]}
            ]
        }
        """
        let provider = try makeProvider(config: config)

        let freeTextKey = normalizer(provider).canonicalKey(from: "PNX-Exact(AAAEXACT)")

        #expect(freeTextKey == "PNX||EXACT|999")
    }
}
