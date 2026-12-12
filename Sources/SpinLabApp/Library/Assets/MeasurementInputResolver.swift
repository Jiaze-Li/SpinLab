import Foundation
import SpinLabDomain

// MARK: - WP3 — the single read seam for Workbench inputs (design-11-wp1-source-ingest §3.4)
//
// `resolveMeasurementInput` gives an analysis everything it may read about one standard table
// Dataset: its table (faithful version 1 or mapped version 2), the Dataset/Source/Sample identity,
// and the confirmed context. It reads the Dataset through `loadDataset` only — it never parses Source bytes and never
// calls ingest or standardization. File paths are not identity.

struct ResolvedMeasurementIdentity: Equatable, Sendable {
    let datasetID: String
    let revision: Int
    let sourceID: String
    let sampleUID: String
    let originalFileName: String
}

struct ResolvedMeasurement: Sendable {
    let table: DecodedMeasurementTable
    let identity: ResolvedMeasurementIdentity
    /// Confirmed workflow of the Source; `nil` = unknown. A mapped Dataset answers workflow and
    /// conditions from its saved context snapshot, which holds no `fallback` guess.
    let workflowID: String?
    let conditions: [String: String]
    /// Channels confirmed for the owning Sample; `nil` = unconfirmed (an analysis that needs them must refuse).
    let effectiveChannels: [EffectiveChannel]?
    let measuredAt: String?
    let isSampleTrashed: Bool
    /// Independent of Dataset readability: a missing Source payload does not block analysis.
    let sourceAvailability: SourceAvailability

    /// The raw-unit interface: only a version 1 table. A mapped Dataset is refused so that its
    /// already converted values can never be converted again.
    var loaded: LoadedMeasurement {
        get throws {
            guard case let .legacyUnmapped(measurement) = table else { throw MeasurementTableCodec.CodecError.requiresSemanticConsumer }
            return measurement
        }
    }
}

extension LibraryAssetService {

    /// Reads one table Dataset for analysis.
    /// - Parameter expectedSampleUID: when given, the Dataset must belong to exactly this Sample
    ///   (a different owner is `ownershipViolation`, never a silent read of another Sample's signal).
    /// - Parameter expectedRevision: when given, a changed Dataset revision is `staleRevision`.
    func resolveMeasurementInput(
        datasetID: String, expectedSampleUID: String? = nil, expectedRevision: Int? = nil, rootURL: URL
    ) throws -> ResolvedMeasurement {
        try requireV2(rootURL)
        Self.commitLock.lock()
        defer { Self.commitLock.unlock() }
        let context = try loadDatasetForAnalysis(datasetID: datasetID, codec: VersionedMeasurementTableCodec(), rootURL: rootURL)
        if let expectedSampleUID, context.sampleUID != expectedSampleUID {
            throw LibraryAssetError.ownershipViolation("dataset '\(datasetID)' does not belong to the selected Sample")
        }
        if let expectedRevision, context.revision != expectedRevision {
            throw LibraryAssetError.staleRevision(datasetID: datasetID, expected: expectedRevision, current: context.revision)
        }
        let catalog = try listMeasurementCatalog(query: MeasurementCatalogQuery(datasetID: datasetID), includeSourceOnly: false, rootURL: rootURL)
        guard let entry = catalog.datasets.first, entry.revision == context.revision, entry.sourceID == context.sourceID else {
            throw LibraryAssetError.ownershipViolation("dataset '\(datasetID)' is no longer listed for an active Sample")
        }
        var workflowID = entry.workflowOrigin.isConfirmed ? entry.workflowID : nil
        var conditions = entry.conditions.filter { $0.value.origin.isConfirmed }.mapValues(\.value)
        if case let .standardized(dataset) = context.dataset {
            workflowID = dataset.effectiveContext.workflowID
            conditions = dataset.effectiveContext.conditions.mapValues(\.value)
        }
        return ResolvedMeasurement(
            table: context.dataset,
            identity: ResolvedMeasurementIdentity(
                datasetID: datasetID, revision: context.revision, sourceID: context.sourceID,
                sampleUID: context.sampleUID, originalFileName: context.originalFileName
            ),
            workflowID: workflowID,
            conditions: conditions,
            effectiveChannels: entry.effectiveChannels,
            measuredAt: entry.measuredAt,
            isSampleTrashed: context.isSampleTrashed,
            sourceAvailability: context.sourceAvailability
        )
    }
}
