import Foundation
import SpinLabDomain

protocol LibrarySidecarCapability {
    func loadSidecar(atPath path: String) -> SpinLabFileSidecar?
    func saveConditionOverride(sidecarPath: String, conditionId: String, value: String) throws
    func removeConditionOverride(sidecarPath: String, conditionId: String) throws
    func saveWorkflowOverride(sidecarPath: String, workflowOverride: String) throws
    func clearWorkflowOverride(sidecarPath: String) throws
    func recomputeAllMeasurementSidecars(rootURL: URL) -> LibraryStore.BackfillSidecarsResult
    func computeStaleCount(rootURL: URL, currentFingerprint: String) -> Int
    func computeRecomputeDiff(rootURL: URL) -> [RecomputeDiffItem]
}

extension LibrarySidecarService: LibrarySidecarCapability {}
