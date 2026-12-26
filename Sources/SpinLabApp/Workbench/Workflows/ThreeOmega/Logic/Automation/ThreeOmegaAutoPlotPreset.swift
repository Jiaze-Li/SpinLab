import Foundation
import SpinLabDomain

/// The 3ω automatic-plot preset (#452): which plot each device gets, how the Sample comparison is drawn,
/// and the plot style, all taken from the 3ω Workbench when the user applies it. Nothing here is a
/// built-in research default; automation is off until the user applies a preset and switches it on.
struct ThreeOmegaAutoPlotPreset: AutoPlotPresetContent {
    static let workflowID = WorkflowKey.threeOmega.rawValue
    static let currentSchemaVersion = 1

    /// The per-device figure: all field sweeps of one device, stacked.
    enum DevicePlot: String, Codable, CaseIterable, Sendable {
        case fieldSweep1omega
        case fieldSweepNomega

        var label: String { self == .fieldSweep1omega ? "R(1ω) field sweeps" : "R(nω) field sweeps" }
    }

    /// The fitted quantity the Sample comparison compares across devices.
    enum ComparisonQuantity: String, Codable, CaseIterable, Sendable {
        case rahe1omega
        case rahe3omega

        var label: String { self == .rahe1omega ? "R_AHE(1ω)" : "R_AHE(nω)" }
    }

    var schemaVersion: Int = Self.currentSchemaVersion
    var enabled: Bool
    var presetVersionID: String
    /// The analysed harmonic n (2 or higher; the 1ω signal always takes part).
    var harmonic: Int
    var devicePlot: DevicePlot
    var comparisonQuantity: ComparisonQuantity
    var comparisonMethod: ThreeOmegaV3Method
    /// Stacking gap of the field-sweep figures.
    var minGapFraction: Double
    /// Display units by quantity key (`WorkbenchDisplayUnitSettings.persisted()`).
    var displayUnits: [String: String]
    var titleTemplate: String
    var showGrid: Bool
    var seriesRenderMode: SeriesRenderMode
    var legendAnchor: String
    var chartStyleOverrides: [String: String]
    /// Global plot style values frozen at Apply time, so a later change of global defaults cannot make
    /// an automatic figure irreproducible.
    var globalPlotDefaults: [String: String]

    var enableBlocker: String? { harmonic >= 2 ? nil : "the analysed harmonic must be 2 or higher" }

    /// Plain-language lines that describe what the preset draws.
    var summaryLines: [String] {
        [
            "Per device: \(devicePlot.label), harmonic \(harmonic)ω.",
            "Per Sample: \(comparisonQuantity.label) compared across crystal directions by temperature (\(comparisonMethod.rawValue)), "
                + "only where two or more devices with a readable angle were measured at the same temperature.",
            "Plot style: gap \(minGapFraction), grid \(showGrid ? "on" : "off")"
                + (displayUnits.isEmpty ? "." : ", units " + displayUnits.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + "."),
        ]
    }
}
