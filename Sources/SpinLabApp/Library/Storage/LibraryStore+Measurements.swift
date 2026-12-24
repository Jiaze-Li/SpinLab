import Foundation
import SpinLabCore

extension LibraryStore {
    func sidecarSnapshot(for sample: LibrarySample, rootURL: URL) -> SidecarSnapshot {
        let sampleDirectory = sampleDirectoryURL(rootURL, batchID: sample.batchId, sampleKey: sample.id)
        let signatures = sidecarSignatures(in: sampleDirectory)
        guard !signatures.isEmpty else {
            return .empty
        }
        return SidecarSnapshot(fileCount: signatures.count, fingerprint: signatures.joined(separator: "\n"))
    }

    func loadAppliedMeasurements(for sample: LibrarySample, rootURL: URL) -> [AppliedMeasurement] {
        let sampleDirectory = sampleDirectoryURL(rootURL, batchID: sample.batchId, sampleKey: sample.id)
        return scanAppliedMeasurements(in: sampleDirectory)
    }
}
