import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

// MARK: - Helpers

private func seedRegistryRules(at url: URL) throws {
    try """
    {
      "version": 1,
      "registry": {
        "labOptions": ["Lab A"],
        "growthMaterialOptions": ["SRO", "实验材料"]
      }
    }
    """.data(using: .utf8)!.write(to: url)
}

// MARK: - Suite

@Suite("V5.4.1c Fallback Removal + Substrate Single Source", .rulesGlobalState)
struct V541LibraryRegistryFallbackRemovalTests {

    // MARK: - Protocol: registryRules() returns Optional

    @Test("SpinLabRuleProvider.registryRules() returns nil when registry is absent")
    func providerReturnsNilWithoutRegistry() throws {
        withUnconfiguredRules {
            let provider = SpinLabRuleProvider(loader: RuleLoader())
            #expect(provider.registryRules() == nil)
        }
    }

    @Test("InlineRuleProvider.registryRules() returns nil when ruleSet has no registry")
    func inlineProviderReturnsNilWithoutRegistry() throws {
        try withTempRulesBook { paths, provider in
            #expect(provider.registryRules() == nil)
        }
    }

    @Test("InlineRuleProvider.registryRules() returns rules when library_import_rules.json present")
    func inlineProviderReturnsRulesWhenPresent() throws {
        try withTempRulesBook { paths, _ in
            try seedRegistryRules(at: paths.libraryImportRulesURL)
            RuleLoader.configure(bookPaths: paths, internalPaths: AppInternalPaths(appSupportDirectoryURL: paths.configDirectoryURL))
            let result = RuleLoader.shared.reloadCached()
            let provider = InlineRuleProvider(loadResult: result)
            let rules = try #require(provider.registryRules())
            #expect(rules.labOptions == ["Lab A"])
            #expect(rules.growthMaterialOptions == ["SRO", "实验材料"])
        }
    }

    // MARK: - No hardcoded fallback in FilenameRuleSet.fallback()

    @Test("FilenameRuleSet.fallback() has nil registry")
    func fallbackHasNilRegistry() {
        #expect(FilenameRuleSet.fallback().registry == nil)
    }

    @Test("FilenameRuleSet.fallback() has nil substrateConfig — sample_identification.json is sole source")
    func fallbackHasNilSubstrateConfig() {
        #expect(FilenameRuleSet.fallback().substrateConfig == nil)
    }

    // MARK: - Substrate single source: sample_identification.json only

    @Test("Bundled sample_identification.json decodes substrate materials")
    func bundledSubstrateIsDecodable() throws {
        withBundledRules { provider in
            let config = provider.substrateConfig()
            #expect(config != nil, "sample_identification.json must provide substrateConfig")
            if let config {
                #expect(!config.materials.isEmpty)
            }
        }
    }

    @Test("A minimal Rules Book has no substrate materials — no fallback substrate is injected")
    func substrateConfigNilWhenAbsent() throws {
        try withTempRulesBook { _, provider in
            // The minimal book has no substrate materials; none may appear from a fallback.
            #expect(provider.substrateConfig()?.materials.isEmpty ?? true)
        }
    }

    @Test("InlineRuleProvider.substrateConfig() returns nil when ruleSet has no substrateConfig")
    func inlineProviderSubstrateNilWhenAbsent() throws {
        let metadata = RuleLoader.RuleMetadata(
            schemaVersion: 1,
            sourceLabel: "test",
            sourcePath: "",
            contentHash: "test"
        )
        let emptyResult = RuleLoader.LoadResult(
            ruleSet: FilenameRuleSet.fallback(),
            metadata: metadata
        )
        let provider = InlineRuleProvider(loadResult: emptyResult)
        #expect(provider.substrateConfig() == nil)
    }

    // MARK: - The bundled file holds only what New Sample reads

    @Test("Bundle library_import_rules.json lists only the New Sample options")
    func bundleRegistryHasOnlyNewSampleLists() throws {
        let data = try withTempRulesDirectory(prefix: "SL-v541-reg") { _, paths in
            seedBundledRulesForTest(at: paths)
            return try Data(contentsOf: paths.libraryImportRulesURL)
        }
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let registry = try #require(json["registry"] as? [String: Any])
        #expect(Set(registry.keys) == ["labOptions", "growthMaterialOptions"])
    }
}
