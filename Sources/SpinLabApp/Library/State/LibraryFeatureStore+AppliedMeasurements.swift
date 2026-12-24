import Foundation
import SpinLabCore
import SpinLabDomain

@MainActor extension LibraryFeatureStore {

    func selectedExistingDrawerSample() -> LibrarySample? {
        guard let prefix = librarySelectedPrefix,
              let batchId = librarySelectedBatchId,
              let sampleId = librarySelectedSampleId else {
            return nil
        }
        let groups = libraryExistingGroups[prefix] ?? []
        guard let group = groups.first(where: { $0.batchId == batchId }) else {
            return nil
        }
        return group.samples.first(where: { $0.id == sampleId })
    }

    func refreshSelectedDrawerAppliedMeasurementsIfNeeded() {
        guard libraryActiveSelectionSource == .drawer,
              let rootPath = librarySettings.rootPath,
              let prefix = librarySelectedPrefix,
              let batchId = librarySelectedBatchId,
              let sample = selectedExistingDrawerSample() else {
            return
        }

        let rootURL = URL(fileURLWithPath: rootPath)
        let fingerprint = libraryStore.sidecarFingerprint(for: sample, rootURL: rootURL)
        let measurements: [AppliedMeasurement]
        if let cached = appliedMeasurementsCacheBySampleID[sample.id], cached.sidecarFingerprint == fingerprint {
            measurements = cached.measurements
        } else {
            measurements = libraryStore.loadAppliedMeasurements(for: sample, rootURL: rootURL)
            appliedMeasurementsCacheBySampleID[sample.id] = AppliedMeasurementsCacheEntry(
                sidecarFingerprint: fingerprint,
                measurements: measurements
            )
        }

        let sets = libraryStore.loadMeasurementSets(for: sample, rootURL: rootURL)

        guard sample.appliedMeasurements != measurements || sample.measurementSets != sets else {
            return
        }
        updateSampleAppliedMeasurements(
            prefix: prefix,
            batchId: batchId,
            sampleId: sample.id,
            measurements: measurements
        )
        if sample.measurementSets != sets {
            updateSampleMeasurementSets(
                prefix: prefix,
                batchId: batchId,
                sampleId: sample.id,
                sets: sets
            )
        }
    }

    /// The Sample's history, or why it cannot be read.
    func sampleChangeLog(for sample: LibrarySample) -> (entries: [LibrarySampleChangeLogEntry], error: String?) {
        guard let rootPath = librarySettings.rootPath else { return ([], nil) }
        do { return (try libraryStore.sampleChangeLog(for: sample, rootURL: URL(fileURLWithPath: rootPath)), nil) } catch {
            return ([], error.localizedDescription)
        }
    }

    func loadSidecar(for measurement: AppliedMeasurement) -> SpinLabFileSidecar? {
        librarySidecarService.loadSidecar(atPath: measurement.id)
    }

    func saveConditionOverride(measurement: AppliedMeasurement, conditionId: String, value: String) {
        saveOverride(of: measurement) {
            try librarySidecarService.saveConditionOverride(sidecarPath: measurement.id, conditionId: conditionId, value: value)
        }
    }

    func removeConditionOverride(measurement: AppliedMeasurement, conditionId: String) {
        saveOverride(of: measurement) {
            try librarySidecarService.removeConditionOverride(sidecarPath: measurement.id, conditionId: conditionId)
        }
    }

    func saveWorkflowOverride(measurement: AppliedMeasurement, workflowOverride: String) {
        saveOverride(of: measurement) {
            try librarySidecarService.saveWorkflowOverride(sidecarPath: measurement.id, workflowOverride: workflowOverride)
        }
    }

    func clearWorkflowOverride(measurement: AppliedMeasurement) {
        saveOverride(of: measurement) { try librarySidecarService.clearWorkflowOverride(sidecarPath: measurement.id) }
    }

    private func saveOverride(of measurement: AppliedMeasurement, _ save: () throws -> Void) {
        guard canMutateLibraryDetailSelection else { return }
        do {
            try save()
            appliedMeasurementsCacheBySampleID.removeAll()
            refreshSelectedDrawerAppliedMeasurementsIfNeeded()
        } catch {
            facadeLogger?.error(.library, "Measurement override not saved", metadata: [
                "path": measurement.id, "reason": error.localizedDescription
            ])
            onPresentError?(AppError.from(error, fallback: "The change could not be saved."), "Save Failed")
        }
    }

    private func updateSampleAppliedMeasurements(
        prefix: String,
        batchId: String,
        sampleId: String,
        measurements: [AppliedMeasurement]
    ) {
        guard var groups = libraryExistingGroups[prefix],
              let groupIndex = groups.firstIndex(where: { $0.batchId == batchId }) else {
            return
        }
        var group = groups[groupIndex]
        guard let sampleIndex = group.samples.firstIndex(where: { $0.id == sampleId }) else {
            return
        }
        var sample = group.samples[sampleIndex]
        sample.appliedMeasurements = measurements
        group.samples[sampleIndex] = sample
        groups[groupIndex] = group
        libraryExistingGroups[prefix] = groups
    }
}
