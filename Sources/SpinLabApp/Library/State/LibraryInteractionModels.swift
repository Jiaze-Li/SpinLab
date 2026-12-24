import Foundation

struct LibraryInteractionState: Codable, Equatable {
    var selectedPrefix: String?
    var selectedBatchId: String?
    var selectedSampleId: String?
    var isLibrarySettingsExpanded: Bool = true
    var isSearchWorkspaceExpanded: Bool = true
    var isMetadataSectionExpanded: Bool = true
    var searchBatchIdText: String = ""
    var searchSubstrateText: String = ""
    var searchKeywordText: String = ""
    var searchThicknessText: String = ""
    var searchOxygenText: String = ""
    var searchTemperatureText: String = ""
    var searchEnergyText: String = ""
    var searchThicknessToleranceText: String = ""
    var searchOxygenToleranceText: String = ""
    var searchTemperatureToleranceText: String = ""
    var searchEnergyToleranceText: String = ""
    var searchHasExecuted: Bool = false
    var expandedWorkflowIDs: Set<String>?
    var expandedSetIDs: Set<String>?
    var expandedUncategorizedIDs: Set<String>?

    enum CodingKeys: String, CodingKey {
        case selectedPrefix
        case selectedBatchId
        case selectedSampleId
        case isLibrarySettingsExpanded
        case isSearchWorkspaceExpanded
        case isMetadataSectionExpanded
        case searchBatchIdText
        case searchSubstrateText
        case searchKeywordText
        case searchThicknessText
        case searchOxygenText
        case searchTemperatureText
        case searchEnergyText
        case searchThicknessToleranceText
        case searchOxygenToleranceText
        case searchTemperatureToleranceText
        case searchEnergyToleranceText
        case searchHasExecuted
        case expandedWorkflowIDs
        case expandedSetIDs
        case expandedUncategorizedIDs
    }

    init(
        selectedPrefix: String? = nil,
        selectedBatchId: String? = nil,
        selectedSampleId: String? = nil,
        isLibrarySettingsExpanded: Bool = true,
        isSearchWorkspaceExpanded: Bool = true,
        isMetadataSectionExpanded: Bool = true,
        searchBatchIdText: String = "",
        searchSubstrateText: String = "",
        searchKeywordText: String = "",
        searchThicknessText: String = "",
        searchOxygenText: String = "",
        searchTemperatureText: String = "",
        searchEnergyText: String = "",
        searchThicknessToleranceText: String = "",
        searchOxygenToleranceText: String = "",
        searchTemperatureToleranceText: String = "",
        searchEnergyToleranceText: String = "",
        searchHasExecuted: Bool = false,
        expandedWorkflowIDs: Set<String>? = nil,
        expandedSetIDs: Set<String>? = nil,
        expandedUncategorizedIDs: Set<String>? = nil
    ) {
        self.selectedPrefix = selectedPrefix
        self.selectedBatchId = selectedBatchId
        self.selectedSampleId = selectedSampleId
        self.isLibrarySettingsExpanded = isLibrarySettingsExpanded
        self.isSearchWorkspaceExpanded = isSearchWorkspaceExpanded
        self.isMetadataSectionExpanded = isMetadataSectionExpanded
        self.searchBatchIdText = searchBatchIdText
        self.searchSubstrateText = searchSubstrateText
        self.searchKeywordText = searchKeywordText
        self.searchThicknessText = searchThicknessText
        self.searchOxygenText = searchOxygenText
        self.searchTemperatureText = searchTemperatureText
        self.searchEnergyText = searchEnergyText
        self.searchThicknessToleranceText = searchThicknessToleranceText
        self.searchOxygenToleranceText = searchOxygenToleranceText
        self.searchTemperatureToleranceText = searchTemperatureToleranceText
        self.searchEnergyToleranceText = searchEnergyToleranceText
        self.searchHasExecuted = searchHasExecuted
        self.expandedWorkflowIDs = expandedWorkflowIDs
        self.expandedSetIDs = expandedSetIDs
        self.expandedUncategorizedIDs = expandedUncategorizedIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        selectedPrefix = try container.decodeIfPresent(String.self, forKey: .selectedPrefix)
        selectedBatchId = try container.decodeIfPresent(String.self, forKey: .selectedBatchId)
        selectedSampleId = try container.decodeIfPresent(String.self, forKey: .selectedSampleId)
        isLibrarySettingsExpanded = try container.decodeIfPresent(Bool.self, forKey: .isLibrarySettingsExpanded) ?? true
        isSearchWorkspaceExpanded = try container.decodeIfPresent(Bool.self, forKey: .isSearchWorkspaceExpanded) ?? true
        isMetadataSectionExpanded = try container.decodeIfPresent(Bool.self, forKey: .isMetadataSectionExpanded) ?? true
        searchBatchIdText = try container.decodeIfPresent(String.self, forKey: .searchBatchIdText) ?? ""
        searchSubstrateText = try container.decodeIfPresent(String.self, forKey: .searchSubstrateText) ?? ""
        searchKeywordText = try container.decodeIfPresent(String.self, forKey: .searchKeywordText) ?? ""
        searchThicknessText = try container.decodeIfPresent(String.self, forKey: .searchThicknessText) ?? ""
        searchOxygenText = try container.decodeIfPresent(String.self, forKey: .searchOxygenText) ?? ""
        searchTemperatureText = try container.decodeIfPresent(String.self, forKey: .searchTemperatureText) ?? ""
        searchEnergyText = try container.decodeIfPresent(String.self, forKey: .searchEnergyText) ?? ""
        searchThicknessToleranceText = try container.decodeIfPresent(String.self, forKey: .searchThicknessToleranceText) ?? ""
        searchOxygenToleranceText = try container.decodeIfPresent(String.self, forKey: .searchOxygenToleranceText) ?? ""
        searchTemperatureToleranceText = try container.decodeIfPresent(String.self, forKey: .searchTemperatureToleranceText) ?? ""
        searchEnergyToleranceText = try container.decodeIfPresent(String.self, forKey: .searchEnergyToleranceText) ?? ""
        searchHasExecuted = try container.decodeIfPresent(Bool.self, forKey: .searchHasExecuted) ?? false
        expandedWorkflowIDs = try container.decodeIfPresent(Set<String>.self, forKey: .expandedWorkflowIDs)
        expandedSetIDs = try container.decodeIfPresent(Set<String>.self, forKey: .expandedSetIDs)
        expandedUncategorizedIDs = try container.decodeIfPresent(Set<String>.self, forKey: .expandedUncategorizedIDs)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(selectedPrefix, forKey: .selectedPrefix)
        try container.encodeIfPresent(selectedBatchId, forKey: .selectedBatchId)
        try container.encodeIfPresent(selectedSampleId, forKey: .selectedSampleId)
        try container.encode(isLibrarySettingsExpanded, forKey: .isLibrarySettingsExpanded)
        try container.encode(isSearchWorkspaceExpanded, forKey: .isSearchWorkspaceExpanded)
        try container.encode(isMetadataSectionExpanded, forKey: .isMetadataSectionExpanded)
        try container.encode(searchBatchIdText, forKey: .searchBatchIdText)
        try container.encode(searchSubstrateText, forKey: .searchSubstrateText)
        try container.encode(searchKeywordText, forKey: .searchKeywordText)
        try container.encode(searchThicknessText, forKey: .searchThicknessText)
        try container.encode(searchOxygenText, forKey: .searchOxygenText)
        try container.encode(searchTemperatureText, forKey: .searchTemperatureText)
        try container.encode(searchEnergyText, forKey: .searchEnergyText)
        try container.encode(searchThicknessToleranceText, forKey: .searchThicknessToleranceText)
        try container.encode(searchOxygenToleranceText, forKey: .searchOxygenToleranceText)
        try container.encode(searchTemperatureToleranceText, forKey: .searchTemperatureToleranceText)
        try container.encode(searchEnergyToleranceText, forKey: .searchEnergyToleranceText)
        try container.encode(searchHasExecuted, forKey: .searchHasExecuted)
        try container.encodeIfPresent(expandedWorkflowIDs, forKey: .expandedWorkflowIDs)
        try container.encodeIfPresent(expandedSetIDs, forKey: .expandedSetIDs)
        try container.encodeIfPresent(expandedUncategorizedIDs, forKey: .expandedUncategorizedIDs)
    }
}
