import Foundation

struct SidebarInteractionState: Codable, Equatable {
    var isLibraryTreeExpanded: Bool = true
    var expandedPrefixes: Set<String> = []
    var expandedNodeIDs: Set<String> = []

    init(
        isLibraryTreeExpanded: Bool = true,
        expandedPrefixes: Set<String> = [],
        expandedNodeIDs: Set<String> = []
    ) {
        self.isLibraryTreeExpanded = isLibraryTreeExpanded
        self.expandedPrefixes = expandedPrefixes
        self.expandedNodeIDs = expandedNodeIDs
    }

    private enum CodingKeys: String, CodingKey {
        case isLibraryTreeExpanded
        case expandedPrefixes
        case expandedNodeIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isLibraryTreeExpanded = try container.decodeIfPresent(Bool.self, forKey: .isLibraryTreeExpanded) ?? true
        expandedPrefixes = try container.decodeIfPresent(Set<String>.self, forKey: .expandedPrefixes) ?? []
        expandedNodeIDs = try container.decodeIfPresent(Set<String>.self, forKey: .expandedNodeIDs) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isLibraryTreeExpanded, forKey: .isLibraryTreeExpanded)
        try container.encode(expandedPrefixes, forKey: .expandedPrefixes)
        try container.encode(expandedNodeIDs, forKey: .expandedNodeIDs)
    }
}
struct SpinLabInteractionSnapshot: Codable, Equatable {
    var selectedArea: AppArea = .inbox
    var selectedPendingImportID: UUID?
    var selectedArchivedRecordID: UUID?
    var workbenchResultDraft: String = ""
    var lastSeenRoutingRuleFingerprint: String?
    var libraryActiveSelectionSource: LibrarySelectionSource = .browser
    var librarySelectedPrefix: String?
    var librarySelectedBatchId: String?
    var librarySelectedSampleId: String?
    var libraryBrowserSelectedPrefix: String?
    var libraryBrowserSelectedBatchId: String?
    var libraryBrowserSelectedSampleId: String?
    var inboxWorkspaceByPendingID: [String: InboxPendingWorkspaceState] = [:]
    var sidebar: SidebarInteractionState = SidebarInteractionState()
    var libraryView: LibraryInteractionState = LibraryInteractionState()
    var inboxView: InboxInteractionState = InboxInteractionState()
    var threeOmegaGeometryLxx: Double?
    var threeOmegaGeometryLxy: Double?
    var threeOmegaGeometryDNm: Double?
    var threeOmegaV3Method: String?
    var threeOmegaTitleTemplate: String?
    var threeOmegaMinGapFraction: Double?
    var threeOmegaDisplayUnits: [String: String]?
    var threeOmegaRTSidecarPath: String?
    var threeOmegaFitRanges: [ThreeOmegaFitRange]?
    /// Decode-only: pre-`workbenchPlotLegendPoints` 3ω legend positions. Never written now.
    var threeOmegaPlotLegendPoints: [String: [Double]]?
    var aheTitleTemplate: String?
    var aheMinGapFraction: Double?
    // XY Rotation
    var xyRotationPhiOffsets: [String: Double]?
    /// Decode-only: the pre-`workbenchActiveTabs` XY Rotation tab. Never written now.
    var xyRotationActiveTab: String?
    var xyRotationTitleTemplate: String?
    /// Decode-only: marks an XY Rotation snapshot written before its Gap was persisted. Never written now.
    var xyRotationStackOffset: Double?
    var xyRotationMinGapFraction: Double?
    var xyRotationCenterBaseline: Bool?
    var xyRotationLinearDetrend: Bool?
    /// Decode-only: pre-`workbenchPlotLegendPoints` XY Rotation legend positions. Never written now.
    var xyRotationPlotLegendPoints: [String: [Double]]?

    // IV workspace plot controls.
    var ivTitleTemplate: String?
    var ivMinGapFraction: Double?

    // RT workspace plot controls. Added to bring RT's title/stack/gap persistence in line
    // with AHE/IV/XY — previously RT had no dedicated field group here, so its plot-control
    // edits didn't survive an app relaunch despite the UI wiring a flush on every change.
    var rtTitleTemplate: String?
    var rtMinGapFraction: Double?

    // Legacy shared workbench plot style, retained for decoding older snapshots.
    // Superseded by the per-workflow fields below; new writes no longer set this.
    var workbenchSeriesRenderMode: SeriesRenderMode?

    // Per-workflow render modes (each workflow's plot control is independent).
    var aheSeriesRenderMode: SeriesRenderMode?
    var ivSeriesRenderMode: SeriesRenderMode?
    var threeOmegaSeriesRenderMode: SeriesRenderMode?
    var xyRotationSeriesRenderMode: SeriesRenderMode?
    var rtSeriesRenderMode: SeriesRenderMode?

    // Shared plot defaults (font families, font sizes) across workflows.
    var workbenchPlotDefaults: [String: String]?

    /// Decode-only: the pre-`workbenchLocalStyleOverrides` dictionary that all workflows were
    /// flattened into. Never written now.
    var workbenchChartStyleOverrides: [String: String]?

    /// Workflow-local chart-style overrides (tick density), keyed by `WorkflowKey.rawValue`.
    /// An empty map means "no overrides"; only a missing one falls back to the legacy field.
    var workbenchLocalStyleOverrides: [String: [String: String]]?

    /// Active tab of each multi-tab workflow, keyed by `WorkflowKey.rawValue`.
    var workbenchActiveTabs: [String: String]?

    /// Per-workflow, per-tab legend positions keyed by `WorkflowKey.rawValue` -> `persistedTabID`.
    /// An empty map means "no saved legend positions"; only `nil` falls back to legacy fields.
    var workbenchPlotLegendPoints: [String: [String: [Double]]]?
}
