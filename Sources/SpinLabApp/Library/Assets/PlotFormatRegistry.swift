import Foundation

// MARK: - WP4 — registered formal Plot formats (design-11-wp1-source-ingest §3.5)
//
// A small table instead of a hard-coded set: which formats the Library accepts, which Dataset formats
// each may be built from, what to call its workflow, and how to read its small manifest for lists.
// Publishing, replacing, dependency protection and deletion stay in `LibraryAssetService`.

/// What a Plot list needs from a manifest, without decoding any curve or matrix.
struct PlotManifestSummary: Equatable, Sendable {
    let title: String
    let savedAt: Date
    /// Plain-language channel description for search and display.
    let channelSummary: String
    /// Set when one format serves several workflows: the manifest then names the one it was made by.
    var workflowLabel: String? = nil
}

struct PlotFormatDescriptor: Sendable {
    let format: String
    let manifestName: String
    let pngName: String
    let workflowLabel: String
    /// Dataset formats a Plot of this format may depend on.
    let inputDatasetFormats: Set<String>
    let decodeSummary: @Sendable (Data) throws -> PlotManifestSummary
}

enum PlotFormatRegistry {
    static let descriptors: [PlotFormatDescriptor] = [
        PlotFormatDescriptor(
            format: AFMPlotCodec.format, manifestName: AFMPlotCodec.manifestName, pngName: AFMPlotCodec.pngName,
            workflowLabel: "AFM", inputDatasetFormats: [AFMDatasetCodec.format],
            decodeSummary: { data in
                let manifest = try AFMPlotCodec.decodeManifest(data)
                return PlotManifestSummary(
                    title: manifest.resolvedTitle.isEmpty ? manifest.title : manifest.resolvedTitle,
                    savedAt: manifest.savedAt, channelSummary: manifest.channelLabel
                )
            }
        ),
        PlotFormatDescriptor(
            format: XYCurvesPlotCodec.format, manifestName: XYCurvesPlotCodec.manifestName, pngName: XYCurvesPlotCodec.pngName,
            workflowLabel: "AHE", inputDatasetFormats: [MeasurementTableCodec.format],
            decodeSummary: { data in
                let manifest = try XYCurvesPlotCodec.decodeManifest(data)
                return PlotManifestSummary(
                    title: manifest.resolvedTitle.isEmpty ? manifest.title : manifest.resolvedTitle,
                    savedAt: manifest.savedAt, channelSummary: manifest.channelSummary, workflowLabel: manifest.workflowLabel
                )
            }
        ),
    ]

    static var formats: Set<String> { Set(descriptors.map(\.format)) }

    static func descriptor(for format: String) -> PlotFormatDescriptor? {
        descriptors.first { $0.format == format }
    }
}
