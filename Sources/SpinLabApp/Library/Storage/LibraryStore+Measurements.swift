import Foundation
import SpinLabCore

extension LibraryStore {
    /// Changes whenever a sidecar of the sample is added, removed or rewritten; empty when it has none.
    func sidecarFingerprint(for sample: LibrarySample, rootURL: URL) -> String {
        let sampleDirectory = sampleDirectoryURL(rootURL, batchID: sample.batchId, sampleKey: sample.id)
        return sidecarSignatures(in: sampleDirectory).joined(separator: "\n")
    }

    func loadAppliedMeasurements(for sample: LibrarySample, rootURL: URL) -> [AppliedMeasurement] {
        let sampleDirectory = sampleDirectoryURL(rootURL, batchID: sample.batchId, sampleKey: sample.id)
        return scanAppliedMeasurements(in: sampleDirectory)
    }
}
