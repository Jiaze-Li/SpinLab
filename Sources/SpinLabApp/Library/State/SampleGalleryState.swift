import Foundation

/// Search and sort the formal Plots already scoped to a Sample.
struct SampleGalleryState {
    enum SortOrder: String, CaseIterable, Identifiable {
        case newestFirst = "Newest First"
        case oldestFirst = "Oldest First"
        case bySample = "By Sample"

        var id: String { rawValue }
    }

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All Plots"
        case multiSampleOnly = "Multi-Sample"

        var id: String { rawValue }
    }

    var sortOrder: SortOrder = .newestFirst
    var filterOption: Filter = .all
    var searchText = ""

    func sampleEntries(formalPlots: [FormalPlotSummary]) -> [FormalPlotSummary] {
        let matches = FormalPlotRanker.matcher(query: searchText)
        return formalPlots.filter { plot in
            matches(plot) && (filterOption == .all || Set(plot.sampleUIDs).count > 1)
        }.sorted { a, b in
            if sortOrder == .bySample {
                let order = (a.sampleLabels.first ?? "").localizedStandardCompare(b.sampleLabels.first ?? "")
                if order != .orderedSame { return order == .orderedAscending }
            } else if a.savedAt != b.savedAt {
                return sortOrder == .newestFirst ? a.savedAt > b.savedAt : a.savedAt < b.savedAt
            }
            return a.id < b.id
        }
    }
}
