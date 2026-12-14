import Foundation

/// File encoding of a formal RSM Live Plot (`rsm_plot_v1`): the rendered PNG, the binned 2D
/// reciprocal-space grid as lossless Float64 little-endian (so numbers never depend on the PNG),
/// and a manifest with coordinates, view, labels, display configuration and input identity.
/// PDF is never stored; it is redrawn from the stored grid on export.
///
/// The format (manifest, files, decoding) is Library data; encoding from a computed candidate and
/// redrawing live in the Workbench (`RSMPlotCodec+Rendering.swift`).
struct RSMPlotCodec {
    static let format = "rsm_plot_v1"
    static let pngName = "plot.png"
    static let matrixName = "matrix.bin"
    static let manifestName = "manifest.json"
    static let scienceMethodID = "rsm_heatmap@1"

    struct Manifest: Codable, Equatable {
        struct Input: Codable, Equatable {
            let datasetID: String
            let datasetRevision: Int
            let channelID: String
        }

        let schemaVersion: Int
        let format: String
        let title: String
        let savedAt: Date
        let appVersion: String
        let scienceMethodID: String
        let input: Input
        let sampleUIDs: [String]
        /// Raw value of `RSMView` (`"hl"`, `"kl"`, `"hk"`).
        let view: String
        let detectorColumnName: String
        let xLabel: String
        let yLabel: String
        let zLabel: String
        let colormapKey: String
        let nX: Int
        let nY: Int
        let xValues: [Double]
        let yValues: [Double]
        let warnings: [String]
        let displayState: HeatmapTabRenderState
        /// Effective title drawn on the figure (template resolved), kept for reading back without a Dataset.
        let resolvedTitle: String
        let matrixSHA256: String
        let matrixByteLength: Int
        /// Global plot style values actually used, frozen so read-back and PDF export reproduce the figure.
        var globalPlotDefaults: [String: String]? = nil
    }

    struct StoredPlot {
        let manifest: Manifest
        let zMatrix: [[Double]]
    }

    enum CodecError: Error, Equatable {
        case missingFile(String)
        case unsupportedManifest(String)
        case matrixMismatch
    }

    static func decodeManifest(_ data: Data) throws -> Manifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(Manifest.self, from: data)
        guard manifest.format == format, manifest.schemaVersion == 1 else {
            throw CodecError.unsupportedManifest("\(manifest.format) v\(manifest.schemaVersion)")
        }
        return manifest
    }

    static func decode(files: [String: Data]) throws -> StoredPlot {
        guard let manifestData = files[manifestName] else { throw CodecError.missingFile(manifestName) }
        guard let blob = files[matrixName] else { throw CodecError.missingFile(matrixName) }
        guard files[pngName] != nil else { throw CodecError.missingFile(pngName) }
        let manifest = try decodeManifest(manifestData)
        guard manifest.nX > 0, manifest.nY > 0,
              manifest.xValues.count == manifest.nX, manifest.yValues.count == manifest.nY,
              blob.count == manifest.matrixByteLength, blob.count == manifest.nX * manifest.nY * 8,
              AssetHashing.sha256Hex(blob) == manifest.matrixSHA256 else {
            throw CodecError.matrixMismatch
        }
        var values: [[Double]] = []
        values.reserveCapacity(manifest.nY)
        blob.withUnsafeBytes { raw in
            for y in 0..<manifest.nY {
                var row: [Double] = []
                row.reserveCapacity(manifest.nX)
                for x in 0..<manifest.nX {
                    let bits = raw.loadUnaligned(fromByteOffset: (y * manifest.nX + x) * 8, as: UInt64.self)
                    row.append(Double(bitPattern: UInt64(littleEndian: bits)))
                }
                values.append(row)
            }
        }
        return StoredPlot(manifest: manifest, zMatrix: values)
    }
}
