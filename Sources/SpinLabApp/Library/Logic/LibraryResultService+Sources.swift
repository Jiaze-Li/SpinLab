import Foundation
import SpinLabDomain

// MARK: - The Datasets behind a Workbench-written value (K8)

extension LibraryResultService {

    /// Every source must still be in the Library, under the Sample its record names, at exactly its recorded
    /// revision (the Library, not the UI, is asked), and at least one must be the target Sample's own: a value
    /// is about the Sample it was measured on. One failure refuses the whole write.
    func verifyV2Binding(_ binding: ResultWriteGuard.V2Binding, rootURL: URL) throws {
        guard !binding.sources.isEmpty else {
            throw LibraryResultError.targetUnavailable("The value names no source measurement; nothing was written. Run the analysis again.")
        }
        guard binding.sources.contains(where: { $0.sampleUID == binding.sampleUID }) else {
            throw LibraryResultError.targetUnavailable("No measurement behind this value belongs to the target Sample; nothing was written. Run the analysis again.")
        }
        for source in binding.sources {
            let entry = try catalogEntry(datasetID: source.datasetID, rootURL: rootURL)
            guard let entry else {
                throw LibraryResultError.targetUnavailable(
                    "A measurement behind this value is no longer available for an active Sample; nothing was written. Run the analysis again.")
            }
            // A source may belong to another Sample (an RT borrowed from a sister Sample, specs/03 K8): the user chose
            // it and was warned. What must hold is that the record names the Sample the Dataset really belongs to.
            guard entry.sampleUID == source.sampleUID else {
                throw LibraryResultError.targetUnavailable(
                    "\(entry.originalFileName) is recorded for another Sample than the one that holds it; nothing was written. Run the analysis again.")
            }
            guard entry.revision == source.revision else {
                throw LibraryResultError.targetUnavailable(
                    "\(entry.originalFileName) changed after this value was computed; nothing was written. Run the analysis again.")
            }
        }
    }

    /// One readable line per source file of a stored value, for the Sample detail.
    func sourceDescriptions(_ sources: [SampleResultSource], rootURL: URL) -> [String] {
        sources.map { source in
            do {
                guard let entry = try catalogEntry(datasetID: source.datasetID, rootURL: rootURL) else {
                    return "A measurement that is no longer in the Library"
                }
                return entry.revision == source.revision
                    ? entry.originalFileName
                    : "\(entry.originalFileName) (changed since this value was written)"
            } catch {
                return "A measurement that could not be read: \(error.localizedDescription)"
            }
        }
    }

    private func catalogEntry(datasetID: String, rootURL: URL) throws -> MeasurementCatalogEntry? {
        do {
            return try LibraryAssetService(libraryStore: libraryStore).listMeasurementCatalog(
                query: MeasurementCatalogQuery(datasetID: datasetID), rootURL: rootURL
            ).datasets.first
        } catch {
            throw LibraryResultError.libraryChanged(error.localizedDescription)
        }
    }
}
