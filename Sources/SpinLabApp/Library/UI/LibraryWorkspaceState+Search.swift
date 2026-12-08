import Foundation

// MARK: - Global Search (filters persisted by the stable owner; results and
// the preview target are page-local and rebuilt from current Library data)

extension LibraryWorkspaceState {

    private static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var searchFilters: LibrarySearchFilters {
        LibrarySearchFilters(
            batchText: searchBatchIdText,
            substrateText: searchSubstrateText,
            keywordText: searchKeywordText,
            oxygen: Self.number(searchOxygenText),
            temperature: Self.number(searchTemperatureText),
            energy: Self.number(searchEnergyText),
            oxygenTolerance: Self.number(searchOxygenToleranceText),
            temperatureTolerance: Self.number(searchTemperatureToleranceText),
            energyTolerance: Self.number(searchEnergyToleranceText)
        )
    }

    var searchFingerprint: String {
        [
            searchBatchIdText,
            searchSubstrateText,
            searchKeywordText,
            searchOxygenText,
            searchTemperatureText,
            searchEnergyText,
            searchOxygenToleranceText,
            searchTemperatureToleranceText,
            searchEnergyToleranceText
        ].joined(separator: "|")
    }

    /// Every existing-drawer sample in the legacy sort order.
    func allExistingDrawerSamples(_ appState: any LibraryAppContext) -> [SearchResultItem] {
        let flat = appState.library.libraryExistingGroups.flatMap { prefix, batchGroups in
            batchGroups.flatMap { group in
                group.samples.map { SearchResultItem(prefix: prefix, sample: $0) }
            }
        }
        return LibrarySort.sortedExistingDrawerSamples(flat, prefix: \.prefix, batchId: \.sample.batchId, substrate: \.sample.substrateDisplay)
    }

    func executeSearch(appState: any LibraryAppContext) {
        let service = LibraryViewComputationService()
        let filters = searchFilters
        let batchesByID = appState.library.libraryExistingBatchesByID
        var recordCache: [String: GrowthBatchRecord?] = [:]
        func layers(for sample: LibrarySample) -> [[String: Double]]? {
            guard appState.isV2LibraryLayout else { return nil }
            let record: GrowthBatchRecord?
            if let cached = recordCache[sample.batchId] { record = cached } else {
                record = appState.loadGrowthRecord(batchID: sample.batchId)
                recordCache[sample.batchId] = record
            }
            guard let record, !record.growths.isEmpty else { return nil }
            return GrowthSearchFacts.layerNumbers(forSampleUID: sample.sampleUID ?? sample.id, in: record)
        }
        let conditions = service.growthConditions(filters)
        searchMatchedResults = allExistingDrawerSamples(appState).compactMap { item in
            let sampleLayers = layers(for: item.sample)
            guard service.matchesSearch(sample: item.sample, batch: batchesByID[item.sample.batchId], filters: filters, growthLayers: sampleLayers) else { return nil }
            var matched = item
            if let sampleLayers, let index = GrowthSearchFacts.firstLayerSatisfying(conditions, layers: sampleLayers) {
                matched.matchedLayer = index + 1
            }
            return matched
        }
        searchHasExecuted = true
        reconcileSearchPreview(appState: appState)
    }

    func clearSearchFilters() {
        searchBatchIdText = ""
        searchSubstrateText = ""
        searchKeywordText = ""
        searchOxygenText = ""
        searchTemperatureText = ""
        searchEnergyText = ""
        searchOxygenToleranceText = ""
        searchTemperatureToleranceText = ""
        searchEnergyToleranceText = ""
        searchMatchedResults = []
        searchHasExecuted = false
        searchPreviewTarget = nil
    }

    // MARK: Preview target (search-local; never touches Drawer/Browser selection)

    func selectSearchPreview(_ result: SearchResultItem) {
        searchPreviewTarget = SearchPreviewTarget(
            prefix: result.prefix,
            batchId: result.sample.batchId,
            sampleId: result.sample.id
        )
    }

    func isSearchPreviewTarget(_ result: SearchResultItem) -> Bool {
        searchPreviewTarget == SearchPreviewTarget(
            prefix: result.prefix,
            batchId: result.sample.batchId,
            sampleId: result.sample.id
        )
    }

    /// Current sample for the preview target, resolved from live Library data
    /// and required to still be a match. Nil when anything no longer lines up.
    func resolvedSearchPreviewSample(_ appState: any LibraryAppContext) -> LibrarySample? {
        guard let target = searchPreviewTarget, searchHasExecuted else {
            return nil
        }
        guard searchMatchedResults.contains(where: {
            $0.prefix == target.prefix && $0.sample.batchId == target.batchId && $0.sample.id == target.sampleId
        }) else {
            return nil
        }
        return appState.library.libraryExistingGroups[target.prefix]?
            .first(where: { $0.batchId == target.batchId })?
            .samples.first(where: { $0.id == target.sampleId })
    }

    /// Drops a preview whose result vanished (filters changed / data refreshed).
    func reconcileSearchPreview(appState: any LibraryAppContext) {
        if searchPreviewTarget != nil, resolvedSearchPreviewSample(appState) == nil {
            searchPreviewTarget = nil
        }
    }
}
