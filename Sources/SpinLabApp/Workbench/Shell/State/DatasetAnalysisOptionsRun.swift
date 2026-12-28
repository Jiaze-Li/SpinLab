import Foundation

/// #644: which analyses the selected stored Datasets can be used for, and what each one lacks, as JSON for a local Agent.
/// Read-only; reached as `--inbox-agent analyze options`. The answer comes from the columns of the Dataset, never from its
/// workflow name, and each analysis answers with the needs of its own reader.
enum DatasetAnalysisOptionsRun {
    static let schemaName = "spinlab.inbox-agent.analyze-options/v1"

    struct Report: Codable, Equatable, Sendable {
        var schema = DatasetAnalysisOptionsRun.schemaName
        /// "done", "partial" (something selected could not be read or found) or "nothingRead".
        var state = "done"
        var datasets: [Item] = []
        /// Selected Sources and Samples without a Dataset, and IDs that are not listed: nothing can be judged for them.
        var notJudged: [NotJudged] = []
        var notes = [
            "XY Rotation, IV, RSM and AFM are not judged here yet.",
            "α/β needs more than one Dataset (a 3ω field sweep with 1ω and an RT curve) and the device's dimensions.",
        ]
    }

    struct Item: Codable, Equatable, Sendable {
        var datasetID: String
        var sourceID: String
        var sampleUID: String
        var sample: String
        var fileName: String
        /// The confirmed name, for finding the file again. It decides nothing here.
        var workflowName: String?
        var analyses: [DatasetAnalysisOption] = []
        /// Why its columns could not be read; nil when they were.
        var problem: String?
    }

    struct NotJudged: Codable, Equatable, Sendable {
        var id: String
        var reason: String
    }

    static func options(of resolved: ResolvedMeasurement) -> [DatasetAnalysisOption] {
        [ThreeOmegaStandardReader.option(resolved), IngestAHESelectionsUseCase.option(resolved), AnalyzeRTWorkflowUseCase.option(resolved)]
    }

    static func run(datasetIDs: [String], sourceIDs: [String], sampleUIDs: [String], rootURL: URL, service: LibraryAssetService) throws -> Report {
        let catalog = try service.listMeasurementCatalog(rootURL: rootURL)
        var report = Report()
        var seen = Set<String>()
        var unread = false
        func add(_ entry: MeasurementCatalogEntry) {
            guard seen.insert(entry.datasetID).inserted else { return }
            var item = Item(
                datasetID: entry.datasetID, sourceID: entry.sourceID, sampleUID: entry.sampleUID, sample: entry.sampleDisplayName,
                fileName: entry.originalFileName, workflowName: entry.workflowOrigin.isConfirmed ? entry.workflowID : nil
            )
            if entry.datasetFormat != MeasurementTableCodec.format {
                item.problem = "not a measurement table (\(entry.datasetFormat)); its analyses are not judged here"
            } else {
                do {
                    let resolved = try service.resolveMeasurementInput(datasetID: entry.datasetID, expectedSampleUID: entry.sampleUID, rootURL: rootURL)
                    if !resolved.isSemanticallyMapped, let reason = ThreeOmegaReadOnlyAnalysis.otherTypeReason(
                        entry, SemanticColumnLookupError.unmappedDataset(datasetID: entry.datasetID)
                    ) {
                        item.problem = reason
                    } else {
                        item.analyses = options(of: resolved)
                    }
                } catch {
                    item.problem = error.localizedDescription
                    unread = true
                }
            }
            report.datasets.append(item)
        }
        func addSource(_ source: MeasurementCatalogSourceOnlyEntry) {
            guard seen.insert(source.sourceID).inserted else { return }
            report.notJudged.append(NotJudged(id: source.sourceID, reason: "\(source.originalFileName) has no standardized Dataset, so its columns are not known"))
        }
        func unknown(_ id: String, _ kind: String) {
            guard seen.insert(id).inserted else { return }
            report.notJudged.append(NotJudged(id: id, reason: "no such \(kind) is listed for an active Sample"))
            unread = true
        }
        for id in datasetIDs {
            if let entry = catalog.datasets.first(where: { $0.datasetID == id }) { add(entry) } else { unknown(id, "Dataset") }
        }
        for (ids, kind, isOf, isSourceOf) in [
            (sourceIDs, "Source", { $0.sourceID == $1 }, { $0.sourceID == $1 }),
            (sampleUIDs, "Sample", { $0.sampleUID == $1 }, { $0.sampleUID == $1 }),
        ] as [([String], String, (MeasurementCatalogEntry, String) -> Bool, (MeasurementCatalogSourceOnlyEntry, String) -> Bool)] {
            for id in ids {
                let datasets = catalog.datasets.filter { isOf($0, id) }
                let sources = catalog.sourceOnly.filter { isSourceOf($0, id) }
                datasets.forEach(add)
                sources.forEach(addSource)
                if datasets.isEmpty, sources.isEmpty { unknown(id, kind) }
            }
        }
        if unread { report.state = "partial" } else if !report.datasets.contains(where: { !$0.analyses.isEmpty }) { report.state = "nothingRead" }
        return report
    }

    static func exitCode(_ report: Report) -> Int32 { report.state == "done" ? 0 : report.state == "partial" ? 1 : 3 }
}
