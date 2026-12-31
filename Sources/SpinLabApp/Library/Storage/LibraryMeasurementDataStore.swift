import Foundation
import SpinLabCore
import SpinLabDomain

/// Sole owner of `measurement_data.json` codec and canonical path access.
///
/// Strict reads distinguish missing records from corrupt data before deletion.
struct LibraryMeasurementDataStore {
    let layout: LibraryArtifactLayout

    private static let encoder = LibraryJSON.encoder()

    private static let decoder = LibraryJSON.decoder()

    func encode(_ store: WorkbenchMeasurementDataStore) throws -> Data {
        try Self.encoder.encode(store)
    }

    /// Strict destructive load: missing → nil, corrupt → throw.
    func loadStrict(sampleKey: String) throws -> WorkbenchMeasurementDataStore? {
        let url = try layout.measurementDataURL(sampleKey: sampleKey)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard let store = try? Self.decoder.decode(WorkbenchMeasurementDataStore.self, from: data) else {
            throw AppError.io("measurement_data corrupt at \(url.path)")
        }
        guard store.schemaVersion == 1 else {
            throw AppError.io("measurement_data unsupported schema v\(store.schemaVersion) at \(url.path)")
        }
        return store
    }

    /// Fail-soft load (Load*UseCase contract): missing/corrupt/unsupported-schema → nil.
    func loadFailSoft(sampleKey: String) -> WorkbenchMeasurementDataStore? {
        guard let url = try? layout.measurementDataURL(sampleKey: sampleKey) else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            let nsErr = error as NSError
            if nsErr.domain != NSCocoaErrorDomain || nsErr.code != NSFileReadNoSuchFileError {
                fputs("[SpinLab] LibraryMeasurementDataStore: read error for \(sampleKey): \(error)\n", stderr)
            }
            return nil
        }
        guard let store = try? Self.decoder.decode(WorkbenchMeasurementDataStore.self, from: data) else {
            fputs("[SpinLab] LibraryMeasurementDataStore: JSON decode failed for \(sampleKey)\n", stderr)
            return nil
        }
        guard store.schemaVersion == 1 else {
            fputs("[SpinLab] LibraryMeasurementDataStore: unsupported schema v\(store.schemaVersion) for \(sampleKey)\n", stderr)
            return nil
        }
        return store
    }
}
