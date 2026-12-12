import Foundation
import Testing
@testable import SpinLabApp

/// A synthetic standard Library of the size and shape of the WP9 rehearsal copy (377 Samples, 1390 Sources,
/// 1194 Datasets: 32 RT tables, AFM images and Sources that have no Dataset). Every number is invented; the
/// Library is a temporary directory. `scale` shrinks it proportionally for fast regression runs.
enum RealSizeLibraryFixture {
    struct Shape {
        var samples = 377
        var rtSources = 32
        var afmSources = 1162
        var sourceOnly = 196
        var rtRows = 200

        func scaled(by divisor: Int) -> Shape {
            Shape(samples: max(2, samples / divisor), rtSources: rtSources, afmSources: afmSources / divisor,
                  sourceOnly: sourceOnly / divisor, rtRows: rtRows)
        }
    }

    struct Built {
        let env: P2a.Env
        var root: URL { env.root }
        let rtDatasetIDs: [String]
        let afmDatasetIDs: [String]
    }

    static let full = Shape()

    /// Set to a directory to keep a copy of the full-size Library there (for the isolated GUI check); empty otherwise.
    static let exportEnvironmentKey = "SPINLAB_REAL_SIZE_EXPORT_DIR"

    static func build(_ shape: Shape) throws -> Built {
        let env = try RTFixtures.makeEnv()
        // The two scenario Samples are not part of the shape; the shape's Samples are added below.
        var uids: [String] = []
        for index in 0..<shape.samples {
            let sample = try AssetTestSupport.makeSample(store: env.s.store, root: env.root, batch: "PN\(700 + index / 5)")
            uids.append(sample.sampleUID ?? sample.id)
        }
        var rtIDs: [String] = []
        var afmIDs: [String] = []
        for index in 0..<shape.rtSources {
            let name = "synthetic_\(index)_RT.dat"
            let sourceID = try P2a.ingest(env, name: name, bytes: rtFile(index, rows: shape.rtRows), uid: uids[index % uids.count])
            if let id = try P2a.standardize(env, sourceID, name: name).datasetIDs.first { rtIDs.append(id) }
        }
        for index in 0..<shape.afmSources {
            let url = try AssetTestSupport.writeFixture(seed: Float(index), name: "synthetic_\(index).ibw")
            let result = try env.service.ingestAsset(
                sourceFileURL: url, adapter: AFMIBWStandardizationAdapter(), targetSampleUID: uids[(index * 7) % uids.count],
                operationID: UUID().uuidString, rootURL: env.root
            )
            afmIDs.append(contentsOf: result.datasetIDs)
        }
        for index in 0..<shape.sourceOnly {
            _ = try P2a.ingest(env, name: "unmapped_\(index).dat", bytes: rtFile(shape.rtSources + index, rows: 5), uid: uids[index % uids.count])
        }
        // A real Library carries its saved index (Samples and Batches with their display values).
        _ = try env.s.store.syncIndexFromFilesystem(rootURL: env.root)
        if let export = ProcessInfo.processInfo.environment[exportEnvironmentKey], !export.isEmpty {
            try FileManager.default.copyItem(at: env.root, to: URL(fileURLWithPath: export, isDirectory: true))
        }
        return Built(env: env, rtDatasetIDs: rtIDs, afmDatasetIDs: afmIDs)
    }

    /// One RT temperature sweep whose values differ per file (so no two files share content).
    static func rtFile(_ index: Int, rows: Int) -> Data {
        let temperature = (0..<rows).map { String(format: "%.3f", 300.0 - Double($0) * 0.5 + Double(index) * 1e-4) }
        let resistance = (0..<rows).map { String(format: "%.4f", 100.0 + Double($0) * 0.01 + Double(index) * 1e-3) }
        return RTFixtures.ppms(temperature: temperature, resistance: [2: resistance], excitation: [2: resistance.map { _ in "99.9" }])
    }
}
