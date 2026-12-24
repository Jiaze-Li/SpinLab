// Test-only chart persistence helpers: saving for one Sample and reading the saved artifact back from
// disk. The app saves through `SaveActiveChartToLibraryUseCase` and lists charts through the Library
// (unused-code rule 6a: code only tests call is not product code).
import Foundation
@testable import SpinLabApp
@testable import SpinLabCore

extension PersistChartArtifactUseCase {
    /// Convenience wrapper for single-sample callers.
    func execute(
        sampleKey: String,
        payload: WorkbenchPlotPayload,
        imageData: Data,
        runID: String = UUID().uuidString,
        generatedAt: Date = Date(),
        appVersion: String = AppVersion.current
    ) throws -> WorkbenchRunManifest {
        try execute(
            sampleKeys: [sampleKey],
            payload: payload,
            imageData: imageData,
            runID: runID,
            generatedAt: generatedAt,
            appVersion: appVersion
        )
    }
}

/// Every chart is saved as `<name>.png` with `<name>.manifest.json` beside it.
private func savedManifestPath(besideImage imagePath: String) -> String {
    (imagePath as NSString).deletingPathExtension + ".manifest.json"
}

extension WorkbenchRunManifest {
    /// Library-relative path of the saved image.
    var imagePath: String { outputImagePath }
    /// Library-relative path of this manifest on disk.
    var manifestPath: String { savedManifestPath(besideImage: outputImagePath) }
}

extension WorkbenchRunTraceProjection {
    /// Library-relative path of the manifest saved beside the traced image.
    var manifestPath: String { savedManifestPath(besideImage: outputImagePath) }
}

struct LoadedChartArtifact: Sendable {
    var imageData: Data
    var manifest: WorkbenchRunManifest
    var manifestPath: String
}

/// Loads the newest chart saved for a Sample straight from its saved index and files.
struct LoadLatestChartArtifactUseCase {
    let pathResolver: LibraryPathResolver

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Returns the most recently generated artifact for the given sampleKey,
    /// or nil if no index exists, the index is unreadable, or the files are missing.
    func execute(sampleKey: String) -> LoadedChartArtifact? {
        let layout = LibraryArtifactLayout(pathResolver: pathResolver)
        let store = LibraryChartIndexStore(layout: layout)
        guard let index = store.loadResultsIndexFailSoft(sampleKey: sampleKey),
              !index.references.isEmpty,
              let latest = index.references.max(by: { $0.generatedAt < $1.generatedAt }) else {
            return nil
        }

        let imageURL: URL
        let manifestURL: URL
        do {
            imageURL = try pathResolver.absoluteURL(for: latest.chartImagePath)
            manifestURL = try pathResolver.absoluteURL(for: latest.manifestPath)
        } catch {
            AppLogger.shared.error(.library, "Latest chart: path could not be resolved", metadata: ["reason": "\(error)"])
            return nil
        }

        let imageData: Data
        let manifestData: Data
        do {
            imageData = try Data(contentsOf: imageURL)
            manifestData = try Data(contentsOf: manifestURL)
        } catch let nsErr as NSError where nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileReadNoSuchFileError {
            return nil
        } catch {
            AppLogger.shared.error(.library, "Latest chart: files could not be read", metadata: ["path": imageURL.path, "reason": "\(error)"])
            return nil
        }

        do {
            let manifest = try Self.decoder.decode(WorkbenchRunManifest.self, from: manifestData)
            return LoadedChartArtifact(
                imageData: imageData,
                manifest: manifest,
                manifestPath: latest.manifestPath
            )
        } catch {
            AppLogger.shared.error(.library, "Latest chart: manifest could not be decoded", metadata: ["path": manifestURL.path, "reason": "\(error)"])
            return nil
        }
    }
}
