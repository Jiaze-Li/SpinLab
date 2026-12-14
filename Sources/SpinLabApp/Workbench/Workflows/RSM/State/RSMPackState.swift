import Foundation
import SpinLabDomain

/// RSM workflow pack state.
///
/// Stores only RSM-owned persisted state needed to re-open and re-parse the
/// source, then rebuild the heatmap path in later restore work.
/// This type intentionally omits derived render state, heatmap layout, PNG
/// bytes, and XY plot-preservation fields.
struct RSMPackState: Codable, Hashable, Sendable {

    static let currentSchemaVersion = 1

    var schemaVersion: Int

    /// Opaque source provenance token. May be a file identity, imported-file
    /// reference, or other stable lookup placeholder.
    var sourceFileIdentity: String?

    /// Raw detector column name used by the active source schema.
    var detectorColumnName: String

    /// Active 2D projection view for the canonical dataset.
    var activeView: RSMView

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        sourceFileIdentity: String? = nil,
        detectorColumnName: String,
        activeView: RSMView = .hl
    ) {
        self.schemaVersion = schemaVersion
        self.sourceFileIdentity = sourceFileIdentity
        self.detectorColumnName = detectorColumnName
        self.activeView = activeView
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case sourceFileIdentity
        case importedFileReference
        case detectorColumnName
        case activeView
        case view
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        sourceFileIdentity = try c.decodeIfPresent(String.self, forKey: .sourceFileIdentity)
            ?? c.decodeIfPresent(String.self, forKey: .importedFileReference)
        detectorColumnName = try c.decodeIfPresent(String.self, forKey: .detectorColumnName) ?? ""

        let activeViewValue = try c.decodeIfPresent(String.self, forKey: .activeView)
            ?? c.decodeIfPresent(String.self, forKey: .view)
        activeView = RSMPackState.decodeView(activeViewValue)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encodeIfPresent(sourceFileIdentity, forKey: .sourceFileIdentity)
        try c.encode(detectorColumnName, forKey: .detectorColumnName)
        try c.encode(activeView.rawValue, forKey: .activeView)
    }

    private static func decodeView(_ rawValue: String?) -> RSMView {
        guard let rawValue, let view = RSMView(rawValue: rawValue.lowercased()) else {
            return .hl
        }
        return view
    }
}

struct RSMPackConfig: Codable, SearchQueryTextInjectable {
    var packState: RSMPackState
    var displayState: HeatmapTabRenderState
    var cachedSearchResults: [WorkflowMeasurementSearchHit] = []
    var searchQueryText: String = ""
    /// Selected-hit IDs (v5.5.9+). Restored through the same reconciliation path as the other
    /// five workflows. Absent on legacy RSM packs — decodes to `[]`, matching RSM's prior
    /// behavior of never restoring a selection.
    var selectedSearchResultIDs: [String] = []
    /// The hit that was actually analyzed. Title tokens bind to it, never to the search list's
    /// first entry. Additive: packs without it fall back to matching the pack's source file.
    var analyzedHit: WorkflowMeasurementSearchHit? = nil
    /// Numeric template values (#氧压 …) of the analyzed hit, frozen at analysis time so they do
    /// not depend on the search cache. Additive: absent on older packs.
    var analyzedNumericDisplay: [String: String]? = nil

    init(
        packState: RSMPackState,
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
        packState = try c.decode(RSMPackState.self, forKey: .packState)
        displayState = try c.decode(HeatmapTabRenderState.self, forKey: .displayState)
        cachedSearchResults = try c.decodeIfPresent([WorkflowMeasurementSearchHit].self, forKey: .cachedSearchResults) ?? []
        searchQueryText = try c.decodeIfPresent(String.self, forKey: .searchQueryText) ?? ""
        selectedSearchResultIDs = try c.decodeIfPresent([String].self, forKey: .selectedSearchResultIDs) ?? []
        analyzedHit = try c.decodeIfPresent(WorkflowMeasurementSearchHit.self, forKey: .analyzedHit)
        analyzedNumericDisplay = try c.decodeIfPresent([String: String].self, forKey: .analyzedNumericDisplay)
    }
}

struct RSMPackResult: Codable {}
