import Foundation
import SpinLabDomain

// MARK: - Pack types (Phase 4D)

struct AFMPackResult: Codable {
    /// The full parsed ingestion result, so restore never re-reads/re-parses the source `.ibw`
    /// file — everything needed to reprocess and rerender comes from here plus
    /// `AFMPackState.processingConfiguration`.
    var canonicalDataset: CanonicalAFMDataset?

    init(canonicalDataset: CanonicalAFMDataset? = nil) {
        self.canonicalDataset = canonicalDataset
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        canonicalDataset = try c.decodeIfPresent(CanonicalAFMDataset.self, forKey: .canonicalDataset)
    }

    private enum CodingKeys: String, CodingKey {
        case canonicalDataset
    }
}

struct AFMPackConfig: Codable, SearchQueryTextInjectable {
    var packState: AFMPackState
    var displayState: HeatmapTabRenderState
    var cachedSearchResults: [WorkflowMeasurementSearchHit] = []
    var searchQueryText: String = ""
    var selectedSearchResultIDs: [String] = []
    /// The hit that was actually analyzed. Title tokens bind to it, never to the search list's
    /// first entry. Additive: packs without it fall back to matching the pack's source file.
    var analyzedHit: WorkflowMeasurementSearchHit? = nil
    /// Numeric template values (#氧压 …) of the analyzed hit, frozen at analysis time so they do
    /// not depend on the search cache. Additive: absent on older packs.
    var analyzedNumericDisplay: [String: String]? = nil

    init(
        packState: AFMPackState,
        displayState: HeatmapTabRenderState,
        cachedSearchResults: [WorkflowMeasurementSearchHit] = [],
        searchQueryText: String = "",
        selectedSearchResultIDs: [String] = [],
        analyzedHit: WorkflowMeasurementSearchHit? = nil,
        analyzedNumericDisplay: [String: String]? = nil
    ) {
        self.analyzedHit = analyzedHit
        self.analyzedNumericDisplay = analyzedNumericDisplay
        self.packState = packState
        self.displayState = displayState
        self.cachedSearchResults = cachedSearchResults
        self.searchQueryText = searchQueryText
        self.selectedSearchResultIDs = selectedSearchResultIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        packState = try c.decode(AFMPackState.self, forKey: .packState)
        displayState = try c.decode(HeatmapTabRenderState.self, forKey: .displayState)
        cachedSearchResults = try c.decodeIfPresent([WorkflowMeasurementSearchHit].self, forKey: .cachedSearchResults) ?? []
        searchQueryText = try c.decodeIfPresent(String.self, forKey: .searchQueryText) ?? ""
        selectedSearchResultIDs = try c.decodeIfPresent([String].self, forKey: .selectedSearchResultIDs) ?? []
        analyzedHit = try c.decodeIfPresent(WorkflowMeasurementSearchHit.self, forKey: .analyzedHit)
        analyzedNumericDisplay = try c.decodeIfPresent([String: String].self, forKey: .analyzedNumericDisplay)
    }
}


/// AFM workflow pack state — persisted selected-channel identity and processing configuration
/// needed to restore an equivalent rendered state without re-parsing the source `.ibw` file
/// (the ingestion result itself is carried separately, in `AFMPackResult`).
struct AFMPackState: Codable, Hashable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    /// Opaque source provenance token (the source file path at analysis time).
    var sourceFileIdentity: String?
    var processingConfiguration: AFMProcessingConfiguration
    var scaleBar: AFMScaleBarSetting

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        sourceFileIdentity: String? = nil,
        processingConfiguration: AFMProcessingConfiguration,
        scaleBar: AFMScaleBarSetting = .init()
    ) {
        self.schemaVersion = schemaVersion
        self.sourceFileIdentity = sourceFileIdentity
        self.processingConfiguration = processingConfiguration
        self.scaleBar = scaleBar
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case sourceFileIdentity
        case processingConfiguration
        case scaleBar
    }

    /// Old/missing fields decode to V1 defaults (empty channel selection, all processing off)
    /// rather than failing to decode a legacy/partial pack.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        sourceFileIdentity = try c.decodeIfPresent(String.self, forKey: .sourceFileIdentity)
        processingConfiguration = try c.decodeIfPresent(AFMProcessingConfiguration.self, forKey: .processingConfiguration)
            ?? AFMProcessingConfiguration(activeChannelID: "")
        scaleBar = try c.decodeIfPresent(AFMScaleBarSetting.self, forKey: .scaleBar) ?? .init()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encodeIfPresent(sourceFileIdentity, forKey: .sourceFileIdentity)
        try c.encode(processingConfiguration, forKey: .processingConfiguration)
        try c.encode(scaleBar, forKey: .scaleBar)
    }
}
