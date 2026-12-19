import Foundation
import SpinLabDomain

/// File encoding of a formal XY-curves Live Plot (`xy_curves_plot_v1`; AHE and RT).
///
/// `curves.bin` holds every curve's x then y as lossless Float64 little-endian, so the numbers never depend
/// on the PNG. `manifest.json` carries the title, curve identities and their Dataset/channel/Sample, the
/// science parameters, the effective display configuration and the input revisions. `plot.png` is only a
/// thumbnail; the PDF is never stored but redrawn from `curves.bin` with the current renderer.
///
/// The format (manifest and its parts) is Library data; encoding, decoding into plot series and
/// redrawing live in the Workbench (`XYCurvesPlotCodec+Rendering.swift`).
struct XYCurvesPlotCodec {
    static let format = "xy_curves_plot_v1"
    static let pngName = "plot.png"
    static let curvesName = "curves.bin"
    static let manifestName = "manifest.json"
    static let schemaVersion = 1

    struct Curve: Codable, Equatable {
        let identityKey: String
        let label: String
        let sampleKey: String
        let sampleUID: String
        let datasetID: String
        let channelID: String
        let pointCount: Int
        let metadata: [String: String]
    }

    struct Input: Codable, Equatable {
        let datasetID: String
        let datasetRevision: Int
        let channelID: String
        let sampleUID: String
    }

    /// Settings that change the *numbers* (a change means re-read and recompute, never a redraw).
    struct ScienceParameters: Codable, Equatable {
        let methodID: String
        /// Only for a figure whose x axis is a magnetic field (AHE).
        let fieldUnit: MagneticFieldUnit?
        let minGapFraction: Double
        /// Inputs the figure used that are not Datasets (3ω: harmonic, device dimensions, the RT curve), as
        /// `key → value`. A change of one makes the Plot out of date; nil/absent for AHE and RT.
        var declaredInputs: [String: String]? = nil
    }

    struct Manifest: Codable, Equatable {
        let schemaVersion: Int
        let format: String
        let title: String
        let resolvedTitle: String
        let savedAt: Date
        let appVersion: String
        let workflowID: String
        let workflowLabel: String
        let xAxisLabel: String
        let yAxisLabel: String
        let channelSummary: String
        let inputs: [Input]
        let sampleUIDs: [String]
        let curves: [Curve]
        let science: ScienceParameters
        let display: TabRenderState
        let showPlotGrid: Bool
        let legendAnchor: String
        let chartStyleOverrides: [String: String]
        let globalPlotDefaults: [String: String]
        let curvesSHA256: String
        let curvesByteLength: Int
        /// True when the legend position was set by the automatic rule (`PlotLegendPlacement`) when the
        /// Plot was saved, so a redraw runs the same rule on the same data. Absent in a Plot saved before
        /// the rule: that one is redrawn with the legend top-right, as it was saved. Never rewritten.
        var legendAutoPlaced: Bool? = nil

        /// The legend anchor a redraw of this Plot uses ("" = the automatic rule decides).
        var redrawLegendAnchor: String {
            if !legendAnchor.isEmpty || legendAutoPlaced == true { return legendAnchor }
            return display.legendPoint == nil ? "top-right" : ""
        }
    }

    enum CodecError: Error, Equatable, LocalizedError {
        case missingFile(String)
        case unsupportedManifest(String)
        case curvesMismatch
        case invalidCurves(String)

        var errorDescription: String? {
            switch self {
            case let .missingFile(name): return "The stored plot is missing \(name)."
            case let .unsupportedManifest(what): return "The stored plot has an unsupported manifest (\(what))."
            case .curvesMismatch: return "The stored plot's curve data failed verification."
            case let .invalidCurves(why): return "The plot cannot be saved: \(why)."
            }
        }
    }

    /// One curve with the Dataset/channel/Sample it was made from.
    struct CurveBinding: Equatable, Sendable {
        let identityKey: String
        let sampleUID: String
        let datasetID: String
        let channelID: String
    }

    static func decodeManifest(_ data: Data) throws -> Manifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(Manifest.self, from: data)
        guard manifest.format == format, manifest.schemaVersion == schemaVersion else {
            throw CodecError.unsupportedManifest("\(manifest.format) v\(manifest.schemaVersion)")
        }
        return manifest
    }
}
