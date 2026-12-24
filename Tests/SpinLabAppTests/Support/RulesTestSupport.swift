import Foundation
@testable import SpinLabApp

// Rule providers and initializers that only tests use (dead-code batch 6, #363).

/// A rule provider frozen on one load result: `loadResult()` never re-consults `RuleLoader`.
struct InlineRuleProvider: SpinLabRuleProviding {
    let cachedLoadResult: RuleLoader.LoadResult

    init(loadResult: RuleLoader.LoadResult) {
        cachedLoadResult = loadResult
    }

    func loadResult() -> RuleLoader.LoadResult {
        cachedLoadResult
    }

    func reloadResult() -> RuleLoader.LoadResult {
        cachedLoadResult
    }

    func ruleSet() -> FilenameRuleSet {
        cachedLoadResult.ruleSet
    }

    func registryRules() -> FilenameRuleSet.RegistryRules? {
        cachedLoadResult.ruleSet.registry
    }

    func importRules() -> FilenameRuleSet.ImportRules {
        cachedLoadResult.ruleSet.importRules ?? FilenameRuleSet.fallback().importRules!
    }

    func substrateConfig() -> FilenameRuleSet.SubstrateConfig? {
        cachedLoadResult.ruleSet.substrateConfig
    }
}

extension RegistrySubstrateRuleBook {
    /// Goes through the primary initializer with a frozen rule snapshot, so the compiled cache
    /// never sees a fingerprint change.
    init(ruleLoadResult: RuleLoader.LoadResult) {
        self.init(ruleProvider: InlineRuleProvider(loadResult: ruleLoadResult))
    }
}
