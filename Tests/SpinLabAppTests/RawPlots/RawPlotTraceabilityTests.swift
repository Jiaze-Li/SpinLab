import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Stage 7: scoped algorithm-version cache invalidation in RawPlotRun and cleanup of
/// orphaned raw-plot caches on permanent Sample deletion.
@Suite("Raw plot traceability and cache invalidation", .isolatedWriteLease)
struct RawPlotTraceabilityTests {
    private func makeJob(workflowID: String?, format: String? = MeasurementTableCodec.format) -> RawPlotRun.Job {
        let datasets: [MeasurementCatalogEntry] = format.map { fmt in
            [MeasurementCatalogEntry(
                datasetID: "dst_1",
                datasetFormat: fmt,
                revision: 1,
                sourceID: "src_1",
                sampleUID: "smp_1",
                originalFileName: "scan.dat",
                workflowID: workflowID,
                workflowOrigin: workflowID == nil ? .unknown : .manual,
                conditions: [:],
                effectiveChannels: nil,
                datasetChannelIDs: [],
                measuredAt: nil,
                sampleDisplayName: "S1",
                batchID: "PN1",
                substrate: "STO",
                sampleNumericTags: [:]
            )]
        } ?? []
        return RawPlotRun.Job(
            sourceID: "src_1",
            sampleUID: "smp_1",
            sampleName: "S1",
            fileName: "scan.dat",
            workflowID: workflowID,
            conditions: [:],
            channels: nil,
            datasets: datasets
        )
    }

    @Test("ThreeOmegaAlgorithm.version invalidates 3ω/AHE caches without invalidating AFM or RT caches")
    func scopedAlgorithmVersionInFingerprint() {
        let threeOmega = makeJob(workflowID: "3w")
        #expect(threeOmega.usesThreeOmegaAlgorithm)
        #expect(threeOmega.fingerprint(threeOmegaAlgorithmVersion: 1) != threeOmega.fingerprint(threeOmegaAlgorithmVersion: 2))

        let ahe = makeJob(workflowID: "AHE")
        #expect(ahe.usesThreeOmegaAlgorithm)
        #expect(ahe.fingerprint(threeOmegaAlgorithmVersion: 1) != ahe.fingerprint(threeOmegaAlgorithmVersion: 2))

        let unknown = makeJob(workflowID: nil)
        #expect(unknown.usesThreeOmegaAlgorithm)
        #expect(unknown.fingerprint(threeOmegaAlgorithmVersion: 1) != unknown.fingerprint(threeOmegaAlgorithmVersion: 2))

        let afm = makeJob(workflowID: "AFM", format: AFMDatasetCodec.format)
        #expect(!afm.usesThreeOmegaAlgorithm)
        #expect(afm.fingerprint(threeOmegaAlgorithmVersion: 1) == afm.fingerprint(threeOmegaAlgorithmVersion: 2))

        let rt = makeJob(workflowID: "RT")
        #expect(!rt.usesThreeOmegaAlgorithm)
        #expect(rt.fingerprint(threeOmegaAlgorithmVersion: 1) == rt.fingerprint(threeOmegaAlgorithmVersion: 2))
    }

    @Test("Permanent Sample deletion removes that Sample's raw_plots caches while keeping sibling Samples")
    func removeSampleRecordsCleansRawPlots() throws {
        let s = try AssetTestSupport.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }
        LibraryWriteLease.shared.acquire(rootURL: s.root)
        defer { LibraryWriteLease.shared.release() }

        let fm = FileManager.default
        let rawPlots = s.root.appending(path: "_spinlab/raw_plots", directoryHint: .isDirectory)
        for uid in [s.uidA, s.uidB] {
            for sub in ["index/\(uid)", "images/\(uid)/src_1", "curves/\(uid)"] {
                let dir = rawPlots.appending(path: sub, directoryHint: .isDirectory)
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                try Data("{}".utf8).write(to: dir.appending(path: "src_1.json"))
            }
            let groupsDir = rawPlots.appending(path: "groups", directoryHint: .isDirectory)
            try fm.createDirectory(at: groupsDir, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: groupsDir.appending(path: "\(uid).json"))
        }

        try s.service.removeSampleRecords(sampleUIDs: [s.uidA], rootURL: s.root)

        #expect(!fm.fileExists(atPath: rawPlots.appending(path: "index/\(s.uidA)").path))
        #expect(!fm.fileExists(atPath: rawPlots.appending(path: "images/\(s.uidA)").path))
        #expect(!fm.fileExists(atPath: rawPlots.appending(path: "curves/\(s.uidA)").path))
        #expect(!fm.fileExists(atPath: rawPlots.appending(path: "groups/\(s.uidA).json").path))

        #expect(fm.fileExists(atPath: rawPlots.appending(path: "index/\(s.uidB)").path))
        #expect(fm.fileExists(atPath: rawPlots.appending(path: "images/\(s.uidB)").path))
        #expect(fm.fileExists(atPath: rawPlots.appending(path: "curves/\(s.uidB)").path))
        #expect(fm.fileExists(atPath: rawPlots.appending(path: "groups/\(s.uidB).json").path))
    }
}
