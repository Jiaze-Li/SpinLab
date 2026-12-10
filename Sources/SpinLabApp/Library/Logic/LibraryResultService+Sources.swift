import Foundation
import SpinLabDomain

// MARK: - The Datasets behind a Workbench-written value (K8)

extension LibraryResultService {

    /// Every source must be listed for exactly the target Sample at exactly its recorded revision
    /// (the Library, not the UI, is asked). One failure refuses the whole write.
    func verifyV2Binding(_ binding: ResultWriteGuard.V2Binding, rootURL: URL) throws {
        guard !binding.sources.isEmpty else {
            throw LibraryResultError.targetUnavailable("The value names no source measurement; nothing was written. Run the analysis again.")
        }
        for source in binding.sources {
            let entry = try catalogEntry(datasetID: source.datasetID, rootURL: rootURL)
            guard let entry else {
                throw LibraryResultError.targetUnavailable(
                    "A measurement behind this value is no longer available for an active Sample; nothing was written. Run the analysis again.")
            }
            guard source.sampleUID == binding.sampleUID, entry.sampleUID == binding.sampleUID else {
                throw LibraryResultError.targetUnavailable(
                    "\(entry.originalFileName) belongs to a different Sample; nothing was written. Run the analysis again.")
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
