import Foundation
import SpinLabDomain

// MARK: - Reads the Library for the 3ω coverage facts
//
// One batched catalog read plus, for each 3ω Dataset, a read of its constant excitation columns. Read-only:
// it never writes, and a Dataset that cannot be read only leaves its current and frequency unrecorded.

struct ThreeOmegaCoverageLoader {
    let service: LibraryAssetService

    init(service: LibraryAssetService = LibraryAssetService(libraryStore: LibraryStore())) {
        self.service = service
    }

    /// Excitation values already read, by Dataset ID and revision (a new revision is read again). Memory only:
    /// reading a whole Library's tables takes seconds, so a refresh reads only Datasets it has not seen.
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (currentMA: Double?, frequencyHz: Double?)] = [:]

    /// Facts of the Library the settings point to; empty when it is not a standard Library or cannot be read
    /// (the overview never fails because of them).
    static func facts(settings: LibrarySettings) async -> [ThreeOmegaCoverageFacts] {
        guard let rootPath = settings.rootPath, !rootPath.isEmpty else { return [] }
        return await Task.detached(priority: .utility) {
            (try? LibraryRootAccess().withAccess(settings: settings) { rootURL in
                guard case .v2 = LibraryLayoutRouter.resolve(rootURL: rootURL) else { return [] }
                return try ThreeOmegaCoverageLoader().facts(rootURL: rootURL)
            }) ?? []
        }.value
    }

    func facts(rootURL: URL) throws -> [ThreeOmegaCoverageFacts] {
        let catalog = try service.listMeasurementCatalog(includeSourceOnly: false, rootURL: rootURL)
        return ThreeOmegaCoverage.facts(for: Self.measurements(in: catalog) { entry in
            let key = "\(rootURL.path)|\(entry.datasetID)|\(entry.revision)"
            Self.cacheLock.lock()
            let known = Self.cache[key]
            Self.cacheLock.unlock()
            if let known { return known }
            // A Dataset that cannot be read now is not cached, so a later refresh tries again.
            guard let resolved = try? service.resolveMeasurementInput(datasetID: entry.datasetID, rootURL: rootURL) else { return (nil, nil) }
            let read = Self.excitation(of: resolved)
            Self.cacheLock.lock()
            Self.cache[key] = read
            Self.cacheLock.unlock()
            return read
        })
    }

    /// 3ω field sweeps and RT files of the catalog; a workflow is used only when its origin is confirmed.
    static func measurements(
        in catalog: MeasurementCatalog, excitation: (MeasurementCatalogEntry) -> (currentMA: Double?, frequencyHz: Double?)
    ) -> [ThreeOmegaCoverageMeasurement] {
        catalog.datasets.compactMap { entry -> ThreeOmegaCoverageMeasurement? in
            guard entry.workflowOrigin.isConfirmed, let workflow = entry.workflowID else { return nil }
            let kind: ThreeOmegaCoverageMeasurement.Kind
            if WorkflowKey.threeOmega.matches(workflow) {
                kind = .fieldSweep
            } else if WorkflowKey.rt.matches(workflow) {
                kind = .rt
            } else {
                return nil
            }
            let confirmed = entry.conditions.filter { $0.value.origin.isConfirmed }.mapValues(\.value)
            let named = TypedConditionAccessor.deviceName(conditions: confirmed).map { [$0] }
            let devices = named ?? Array(Set((entry.effectiveChannels ?? []).compactMap(\.device))).sorted()
            let read = kind == .fieldSweep ? excitation(entry) : (nil, nil)
            return ThreeOmegaCoverageMeasurement(
                datasetID: entry.datasetID, sampleKey: entry.sampleKey.isEmpty ? entry.sampleDisplayName : entry.sampleKey,
                sampleName: entry.sampleDisplayName, batchID: entry.batchID, kind: kind, devices: devices,
                temperatureK: TypedConditionAccessor.temperatureK(conditions: confirmed),
                excitationCurrentRmsMA: read.0, excitationFrequencyHz: read.1,
                measuredAt: entry.measuredAtDate, geometry: entry.deviceGeometry
            )
        }
    }

    /// I_rms in mA and the frequency in Hz, as the 3ω fit reads them (peak amplitude is converted to rms).
    static func excitation(of resolved: ResolvedMeasurement) -> (currentMA: Double?, frequencyHz: Double?) {
        func mean(_ values: [Double]) -> Double? {
            let finite = values.filter { $0.isFinite && $0 > 0 }
            return finite.isEmpty ? nil : finite.reduce(0, +) / Double(finite.count)
        }
        var current: Double?
        if let column = try? resolved.matchingColumns(SemanticColumnQuery(quantity: .current, role: .excitation)).first,
           column.canonicalUnit == .current(.milliampere), let value = mean(column.values) {
            current = column.semantics.amplitudeBasis == .peak ? value / 2.0.squareRoot() : value
        }
        var frequency: Double?
        if let column = try? resolved.matchingColumns(SemanticColumnQuery(quantity: .frequency)).first, let value = mean(column.values) {
            switch column.canonicalUnit {
            case .frequency(.hertz): frequency = value
            case .frequency(.kilohertz): frequency = value * 1000
            default: break
            }
        }
        return (current, frequency)
    }
}
