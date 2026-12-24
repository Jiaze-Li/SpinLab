// Test-only shorthands over Library result types. The app branches on the cases and items
// directly, so these summaries live with the tests that use them (unused-code rule 6a: code
// only tests call is not product code).
@testable import SpinLabApp

extension RegistryGrowthImportPlan {
    var appendCount: Int { items.filter { if case .appendNewRow = $0.action { return true }; return false }.count }
    var fillReservedCount: Int { items.filter { if case .fillReservedRow = $0.action { return true }; return false }.count }
    var skipExistingCount: Int { items.filter { if case .skipExisting = $0.action { return true }; return false }.count }
    var blockedCount: Int { items.filter { if case .blocked = $0.action { return true }; return false }.count }
}

extension LibrarySampleEmptyCheckResult {
    /// Anything but a provably empty sample needs the user's confirmation before deletion.
    var requiresConfirmation: Bool {
        switch self {
        case .empty:
            return false
        case .nonEmpty, .unreadable:
            return true
        }
    }
}

extension LibraryRegistryParser {
    /// Parser over an in-memory rule load result instead of the shared rule provider.
    convenience init(ruleLoadResult: RuleLoader.LoadResult) {
        self.init(ruleProvider: InlineRuleProvider(loadResult: ruleLoadResult))
    }
}

extension RegistryLookupRuleBook {
    /// Rule book over an in-memory rule load result instead of the shared rule provider.
    init(ruleLoadResult: RuleLoader.LoadResult) {
        self.init(ruleProvider: InlineRuleProvider(loadResult: ruleLoadResult))
    }
}

extension RegistrySheetProfile {
    /// Highest numeric suffix observed for `series` on this sheet; nil if never observed.
    func maxNumber(forSeries series: String) -> Int? {
        rowsBySeries[series]?.keys.max()
    }
}

@MainActor
extension LibraryFeatureStore {
    /// Applies only the pending selection (if any) and clears the pending record. The app
    /// commits whole navigations through `SpinLabAppState` instead.
    func applyPendingSelectionChangeIfNeeded() -> SelectionChangeOutcome? {
        guard let pending = takePendingNavigation(), let selection = pending.selection else {
            return nil
        }
        return applySelectionChange(selection)
    }
}
