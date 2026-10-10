import Foundation

// MARK: - ReconcileThreeOmegaScalingDataUseCase
//
// Cleans up derived 3ω Scaling Law data left behind by measurements the user
// has already deleted. This closes a gap from before cascade-delete existed:
// deleting an Applied Measurement did not used to remove its derived α/β/R²
// records, so old libraries can carry orphaned Scaling runs.
//
// Rule (user-specified): if the source measurement still exists, keep its
// valid runs — including every non-latest one. If the source measurement was
// deleted, its derived Scaling data should be removed. Records with no
// `sourcemeasurement` provenance are NEVER touched here — they are not
// provably linked to anything and stay visible in Library's Legacy /
// Unlinked / Incomplete bucket for the user to manage explicitly.
//
// Deterministic, idempotent (a second run over unchanged disk state removes
// nothing further), and atomic/fail-safe (a load or write failure leaves the
// prior on-disk state completely untouched and reports failure rather than a
// partial rewrite).
struct ReconcileThreeOmegaScalingDataUseCase {

    @discardableResult
    nonisolated func execute(sampleKey: String, rootURL: URL) -> Bool {
        let resolver = LibraryPathResolver(libraryRootURL: rootURL)
        let layout = LibraryArtifactLayout(pathResolver: resolver)
        let dataStore = LibraryMeasurementDataStore(layout: layout)

        guard let absURL = try? layout.measurementDataURL(sampleKey: sampleKey) else {
            // No measurement_data.json path resolvable — nothing to reconcile.
            return true
        }

        var store: WorkbenchMeasurementDataStore
        do {
            guard let loaded = try dataStore.loadStrict(sampleKey: sampleKey) else {
                return true // File doesn't exist — nothing to reconcile.
            }
            store = loaded
        } catch {
            fputs("[SpinLab] reconcileThreeOmegaScalingData: measurement_data.json unreadable for \(sampleKey), leaving intact: \(error)\n", stderr)
            return false
        }

        let catalog = BuildThreeOmegaScalingRunCatalogUseCase().execute(records: store.records)

        func sourceIsProvablyGone(_ sourceMeasurement: String?) -> Bool {
            guard let sourceMeasurement, !sourceMeasurement.isEmpty else {
                // No provenance: never guessed away. Stays visible as legacy.
                return false
            }
            return !Self.measurementSourceExists(sourceFileName: sourceMeasurement, sampleKey: sampleKey, layout: layout)
        }

        var recordIDsToRemove: Set<String> = []
        for run in catalog.runs where sourceIsProvablyGone(run.sourceMeasurement) {
            recordIDsToRemove.formUnion(run.recordIDs)
        }
        for legacy in catalog.legacy where sourceIsProvablyGone(legacy.sourceMeasurement) {
            recordIDsToRemove.formUnion(legacy.recordIDs)
        }

        guard !recordIDsToRemove.isEmpty else {
            return true // Idempotent no-op: nothing provably orphaned.
        }

        store.records.removeAll { recordIDsToRemove.contains($0.recordID) }
        let removedKeys = store.latestIndex.filter { recordIDsToRemove.contains($0.value.recordID) }.map(\.key)
        for key in removedKeys {
            store.latestIndex.removeValue(forKey: key)
        }

        let encoded: Data
        do {
            encoded = try dataStore.encode(store)
        } catch {
            fputs("[SpinLab] reconcileThreeOmegaScalingData: encode failed for \(sampleKey), leaving intact: \(error)\n", stderr)
            return false
        }

        let writer = AtomicFileWriter()
        do {
            try writer.commit([AtomicWriteEntry(destinationURL: absURL, data: encoded)])
        } catch {
            fputs("[SpinLab] reconcileThreeOmegaScalingData: write failed for \(sampleKey), leaving intact: \(error)\n", stderr)
            return false
        }

        return true
    }

    /// A measurement's source file is considered to still exist when its
    /// `.spinlab.json` sidecar is present under
    /// `batches/<prefix>/<batchID>/samples/<sampleKey>/measurements/<workflow>/`
    /// — the same location `LibraryDiskCleanupService.deleteAppliedMeasurementOnDisk`
    /// removes it from. Neither the batch/prefix nor the workflow subdirectory
    /// is known from a measurement_data.json record alone (measurement_data.json
    /// lives at the flat, batch-independent `samples/<sampleKey>/_spinlab/`
    /// path), so every batch directory is checked for the exact sidecar file
    /// name — never a substring/heuristic match.
    private static func measurementSourceExists(sourceFileName: String, sampleKey: String, layout: LibraryArtifactLayout) -> Bool {
        let fm = FileManager.default
        let batchesRootURL = layout.pathResolver.libraryRootURL.appending(path: "batches", directoryHint: .isDirectory)
        guard let prefixDirs = try? fm.contentsOfDirectory(
            at: batchesRootURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) else {
            return false
        }
        let sidecarName = "\(sourceFileName).spinlab.json"
        for prefixDir in prefixDirs {
            guard let batchDirs = try? fm.contentsOfDirectory(
                at: prefixDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
            ) else { continue }
            for batchDir in batchDirs {
                let measurementsDirURL = batchDir
                    .appending(path: "samples/\(sampleKey)/measurements", directoryHint: .isDirectory)
                guard let workflowDirs = try? fm.contentsOfDirectory(
                    at: measurementsDirURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
                ) else { continue }
                for workflowDir in workflowDirs {
                    if fm.fileExists(atPath: workflowDir.appending(path: sidecarName).path) {
                        return true
                    }
                }
            }
        }
        return false
    }
}
