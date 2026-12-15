import Foundation
import SpinLabDomain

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
    /// Optional analysis variant (for example, 3ω methodID + harmonic order) so plots that share the exact
    /// same Dataset/channel inputs never recommend overwriting one another.
    var variantKey: String? = nil
}

struct PlotFormatDescriptor: Sendable {
    let format: String
    let manifestName: String
    let pngName: String
    let workflowLabel: String
    /// Dataset formats a Plot of this format may depend on.
    let inputDatasetFormats: Set<String>
    /// `true` for whole-file table workflows (such as RSM) that have no confirmed per-channel mapping
    /// and bind to the virtual whole-file channel (`measurementFileChannelID`).
    var acceptsWholeFileChannel: Bool = false
    let decodeSummary: @Sendable (Data) throws -> PlotManifestSummary

    func validateInputChannel(
        _ channelID: String, datasetID: String, datasetChannels: () throws -> [String]
    ) throws {
        if acceptsWholeFileChannel {
            guard channelID == measurementFileChannelID else {
                throw LibraryAssetError.invalidPayload("plot format '\(format)' expects channel '\(measurementFileChannelID)'")
            }
            return
        }
        guard try datasetChannels().contains(channelID) else {
            throw LibraryAssetError.invalidPayload("dataset '\(datasetID)' has no channel '\(channelID)'")
        }
    }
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
                let harmonic = manifest.science.declaredInputs?["harmonic"]
                let variantKey = harmonic.map { "\(manifest.science.methodID)|harmonic=\($0)" }
                return PlotManifestSummary(
                    title: manifest.resolvedTitle.isEmpty ? manifest.title : manifest.resolvedTitle,
                    savedAt: manifest.savedAt, channelSummary: manifest.channelSummary,
                    workflowLabel: manifest.workflowLabel, variantKey: variantKey
                )
            }
        ),
        PlotFormatDescriptor(
            format: RSMPlotCodec.format, manifestName: RSMPlotCodec.manifestName, pngName: RSMPlotCodec.pngName,
            workflowLabel: "RSM", inputDatasetFormats: [MeasurementTableCodec.format],
            acceptsWholeFileChannel: true,
            decodeSummary: { data in
                let manifest = try RSMPlotCodec.decodeManifest(data)
                return PlotManifestSummary(
                    title: manifest.resolvedTitle.isEmpty ? manifest.title : manifest.resolvedTitle,
                    savedAt: manifest.savedAt, channelSummary: manifest.view.uppercased()
                )
            }
        ),
    ]

    static var formats: Set<String> { Set(descriptors.map(\.format)) }

    static func descriptor(for format: String) -> PlotFormatDescriptor? {
        descriptors.first { $0.format == format }
    }
}
