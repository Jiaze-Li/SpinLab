import Foundation
import SpinLabCore

/// `analyze list`: which 3ω measurements the Library holds. It prints counts and one line for each Batch; with `--sample`,
/// `--temperature` or `--harmonic` the Datasets asked for. The whole list of every Dataset goes to `--out`, for a program.
/// `--topic` adds what no update of that topic used or screened. Read-only.
enum AnalyzeListCommand {
    static let usage = "--inbox-agent analyze list [--sample <name, uid or batch,…>] [--temperature <K>] [--harmonic <n>] [--topic <id>] [--library <folder>] [--out <file>]"

    static func run(arguments: [String], environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let words = try StrictArguments.parse(
            arguments, after: InboxAgentCommandLine.commandIndex(arguments) + 1,
            values: ["--sample", "--temperature", "--harmonic", "--topic", "--library", "--out"], usage: usage
        )
        let filter = try selection(words)
        let (libraryRoot, output) = try InboxAgentCommandLine.libraryAndOutput(of: "analyze", words: words, environment: environment)
        guard case .v2 = LibraryLayoutRouter.resolve(rootURL: libraryRoot) else {
            throw AppError.validation("analyze reads a SpinLab V2 Library only")
        }
        let service = LibraryAssetService(libraryStore: LibraryStore())
        let listing = try ThreeOmegaReadOnlyAnalysis.list(rootURL: libraryRoot, service: service)
        if filter.isEmpty {
            if let output { try ScreeningRun.encode(listing).write(to: output, options: .atomic) }
            let new = try words["--topic"].map { id -> ThreeOmegaListingDigest.NewToTopic in
                let topics = ResearchTopicService(rootURL: libraryRoot, assets: service, lease: environment.lease)
                guard let topic = try topics.show(topicID: id) else { throw AppError.validation("Topic \(id) does not exist in this Library") }
                return .init(topicID: id, latestUpdateID: topic.updates.last?.id, known: topic.usedDatasetIDs, listing: listing)
            }
            let digest = ThreeOmegaListingDigest(
                listing, newToTopic: new,
                more: "analyze list --sample <name, uid or batch,…> [--temperature <K>] [--harmonic <n>] gives single Datasets; --out <file> writes all of them."
            )
            return (String(decoding: try ScreeningRun.encode(digest), as: UTF8.self), 0)
        }
        guard words["--topic"] == nil else { throw AppError.validation("--topic goes with the whole list, not with a selection. Usage: \(usage)") }
        var chosen = listing
        chosen.datasets = listing.datasets.filter(filter.includes)
        // A Source without a Dataset has no confirmed temperature or harmonic to go by, so it shows for its Sample alone.
        chosen.sourcesWithoutDataset = filter.samples.isEmpty ? [] : listing.sourcesWithoutDataset.filter { filter.names($0.sample, $0.sampleUID, $0.batchID) }
        var rows: [ThreeOmegaListedRows.Row] = []
        for (index, dataset) in chosen.datasets.enumerated() {
            var row = ThreeOmegaListedRows.Row(
                datasetID: dataset.datasetID, sample: dataset.sample, sampleUID: dataset.sampleUID, fileName: dataset.fileName,
                measuredAt: dataset.measuredAt, conditions: dataset.conditions
            )
            // The columns are read for what is shown, and for every one only when a harmonic decides.
            if index < ThreeOmegaListedRows.limit || filter.harmonic != nil {
                do {
                    row.harmonics = try ThreeOmegaStandardReader.availableHarmonics(
                        service.resolveMeasurementInput(datasetID: dataset.datasetID, expectedSampleUID: dataset.sampleUID, rootURL: libraryRoot)
                    )
                } catch { row.unread = error.localizedDescription }
            }
            // One that cannot be read is shown with the reason, not left out as if it had not been measured.
            if let harmonic = filter.harmonic, let found = row.harmonics, !found.contains(harmonic) { continue }
            rows.append(row)
        }
        if let output {
            let kept = Set(rows.map(\.datasetID))
            chosen.datasets = chosen.datasets.filter { kept.contains($0.datasetID) }
            try ScreeningRun.encode(chosen).write(to: output, options: .atomic)
        }
        return (String(decoding: try ScreeningRun.encode(ThreeOmegaListedRows(rows, sources: chosen.sourcesWithoutDataset)), as: UTF8.self), 0)
    }

    private static func selection(_ words: StrictArguments) throws -> ThreeOmegaListedRows.Filter {
        var filter = ThreeOmegaListedRows.Filter()
        filter.samples = (words["--sample"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let text = words["--temperature"] {
            guard let kelvin = Double(text), kelvin.isFinite else { throw AppError.validation("--temperature takes a number in K, for example 70. Usage: \(usage)") }
            filter.temperatureK = kelvin
        }
        if let text = words["--harmonic"] {
            guard let n = Int(text), n > 0 else { throw AppError.validation("--harmonic takes a number, for example 3. Usage: \(usage)") }
            guard !filter.samples.isEmpty || filter.temperatureK != nil else { throw AppError.validation("--harmonic reads the columns of every Dataset, so name Samples or a temperature too. Usage: \(usage)") }
            filter.harmonic = n
        }
        return filter
    }
}
