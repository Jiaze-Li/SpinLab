import Foundation
import SpinLabCore

/// What `topics submit` prints (#666 part G): one answer for the whole request, from figures to the page.
struct ResearchSubmitResult: Codable, Equatable {
    struct Figures: Codable, Equatable {
        var state: String
        var images = 0
        var imageBytes = 0
        var dataBytes = 0
        var seconds = 0.0
    }
    struct Inputs: Codable, Equatable {
        var selected = 0
        var analyzed = 0
        var excluded = 0
        var failed = 0
        /// Every input that was not analysed, with the reason.
        var notAnalyzed: [ResearchInputItem] = []
    }
    struct Row: Codable, Equatable {
        var sample: String
        var sampleUID: String
        var temperatureK: Double?
        var harmonic: Int?
        var device: String?
        var state: String
        var reason: String?
    }
    struct Coverage: Codable, Equatable {
        var total = 0
        var byState: [String: Int] = [:]
        /// Every combination that has no figure, with why. A `readFailure` or `ambiguous` row is not a missing measurement.
        var notDrawn: [Row] = []
    }
    struct Save: Codable, Equatable {
        var state: String
        var writer: String?
        var topicCreated = false
        var filesWritten = 0
        var problems: [String] = []
    }

    var schema = "spinlab.research-submit/v1"
    /// `pageVerified`, `pushed`, `savedLocally` (the Library has it, sending is unfinished), `localOnly` (kept on this
    /// machine; `reason` says why) or `notSaved` (nothing was written).
    var state: String
    /// Where it stopped: `figures`, `save`, `publish`, or `done`.
    var step: String
    var reason: String?
    var topicID: String?
    var updateID: String?
    var topicLink: String?
    var updateLink: String?
    var figures: Figures?
    var inputs: Inputs?
    var coverage: Coverage?
    var save: Save?
    var publish: ResearchPublishResult?

    /// 0: finished as far as the authorization goes (`pageVerified`, or `localOnly` because nothing allows sending);
    /// 1: saved but the rest is unfinished, run the same command again (`pushed`, `savedLocally`); 3: nothing saved.
    var exitCode: Int32 { ["pageVerified", "localOnly"].contains(state) ? 0 : ["pushed", "savedLocally"].contains(state) ? 1 : 3 }
}

/// The command behind `topics submit`; a type of its own so the agent command line stays small.
enum ResearchSubmitCommand {
    /// `topics submit --draft <draft.json> [--dataset|--source|--sample …] [--views …]`: the one entry for a research
    /// request. It draws the standard figures of the selection and lists the coverage (`analyze figures`), saves the update
    /// (`topics save`, directly or through the open app) and publishes the topic when an authorization matches
    /// (`topics publish`). It adds no calculation, store or publish path of its own, so each step is the command of the same
    /// name, and running it again with the same content finishes what is unfinished and adds nothing twice.
    static func run(arguments: [String], index: Int, environment: InboxAgentCommandLine.Environment) throws -> (output: String?, exitCode: Int32) {
        let words = try InboxAgentArguments.parse(
            arguments, after: index, values: ["--draft", "--dataset", "--source", "--sample", "--views", "--with", "--offset", "--library", "--out"], usage: InboxAgentCommandLine.topicsUsage
        )
        guard let draftPath = words["--draft"] else { throw AppError.validation("topics submit needs --draft <draft.json>. Usage: \(InboxAgentCommandLine.topicsUsage)") }
        func ids(_ name: String) -> [String] {
            (words[name] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let selection = ThreeOmegaReadOnlyAnalysis.Selection(datasetIDs: ids("--dataset"), sourceIDs: ids("--source"), sampleUIDs: ids("--sample"))
        let request = try ThreeOmegaStandardFigureRun.parseRequest(views: words["--views"], with: words["--with"], offset: words["--offset"])
        var draft = try InboxAgentCommandLine.readDraft(draftPath)
        let (libraryRoot, output) = try InboxAgentCommandLine.topicsLibraryAndOutput(words: words, environment: environment)
        let service = ResearchTopicService(rootURL: libraryRoot, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: environment.lease)
        if let reason = service.layoutRefusal() { throw AppError.validation(reason) }

        var result = ResearchSubmitResult(state: "notSaved", step: "figures")
        var figuresFolder: URL?
        let work = FileManager.default.temporaryDirectory.appending(path: "spinlab-research-submit-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: work) }

        // 1. Figures and coverage. Without a selection the update is judgement only: nothing is analysed for the agent.
        if !selection.isEmpty {
            do {
                let folder = work.appending(path: "figures-run", directoryHint: .isDirectory)
                let report = try ThreeOmegaStandardFigureRun.run(
                    selection: selection, request: request, rootURL: libraryRoot, service: service.assets, outputFolder: folder
                )
                let reportData = try Data(contentsOf: folder.appending(path: ThreeOmegaStandardFigureRun.reportFileName))
                var set = try JSONDecoder().decode(ResearchFigureSet.self, from: reportData)
                set.schema = ResearchContract.figureSetSchema
                try ResearchTopicStore.makeEncoder().encode(set).write(to: folder.appending(path: "figures.json"))
                draft.evidence = attachingFigures(to: draft.evidence, from: set.figures)
                figuresFolder = folder
                result.figures = .init(
                    state: report.state, images: report.budget.actual.images, imageBytes: report.budget.actual.imageBytes,
                    dataBytes: report.budget.actual.dataBytes, seconds: report.elapsedSeconds
                )
                result.inputs = .init(
                    selected: set.inputs.selected, analyzed: set.inputs.analyzed, excluded: set.inputs.excluded, failed: set.inputs.failed,
                    notAnalyzed: set.inputs.items.filter { $0.status != .analyzed }
                )
                result.coverage = coverage(of: set.coverage, samples: report.samples)
            } catch {
                result.reason = "The standard figures could not be drawn: \(error.localizedDescription). Nothing was saved."
                return try finish(result, output: output)
            }
        }

        // 2. Save: directly, or through the app that holds the Library.
        result.step = "save"
        let saved = try InboxAgentCommandLine.saveResearch(draft: draft, figures: figuresFolder, libraryRoot: libraryRoot, service: service, environment: environment)
        result.save = .init(
            state: saved.state, writer: saved.writer, topicCreated: saved.topicCreated, filesWritten: saved.written.count, problems: saved.problems
        )
        result.topicID = saved.topicID
        result.updateID = saved.updateID
        guard ["saved", "alreadyStored"].contains(saved.state), let topicID = saved.topicID else {
            result.reason = saved.problems.first ?? "The update was not saved (\(saved.state))."
            return try finish(result, output: output)
        }

        // 3. Publish when a matching authorization exists; otherwise the update stays here with the reason.
        result.step = "publish"
        let published = try InboxAgentCommandLine.topicPublisher(library: libraryRoot, service: service, environment: environment).publish(topicID: topicID)
        result.publish = published
        result.state = published.state == "refused" ? "savedLocally" : published.state
        result.reason = published.reason
        if let link = published.topicLink, let updateID = saved.updateID {
            result.topicLink = link
            result.updateLink = "\(link)&update=\(updateID)"
        }
        if ["pageVerified", "localOnly"].contains(result.state) { result.step = "done" }
        return try finish(result, output: output)
    }

    private static func finish(_ result: ResearchSubmitResult, output: URL?) throws -> (output: String?, exitCode: Int32) {
        let data = try ResearchTopicStore.makeEncoder().encode(result)
        guard let output else { return (String(decoding: data, as: UTF8.self), result.exitCode) }
        try data.write(to: output, options: .atomic)
        return (nil, result.exitCode)
    }

    /// Evidence that names no figure gets the loop figures of the same Sample, harmonic and temperature that show its device, so the draft
    /// needs no figure id (the ids exist only once SpinLab has drawn them). Evidence that names figures keeps its own.
    static func attachingFigures(to evidence: [ResearchEvidence], from figures: [ResearchFigure]) -> [ResearchEvidence] {
        evidence.map { item in
            guard item.figures.isEmpty, let harmonic = item.harmonic, let temperature = item.temperatureK, let device = item.device else { return item }
            var item = item
            item.figures = figures.filter {
                $0.kind == .loopOverlay && $0.sampleUID == item.sampleUID && $0.harmonic == harmonic && ($0.device == device || $0.devices?.contains(device) == true)
                    && abs(($0.temperatureK ?? -1e9) - temperature) < 0.2
            }.map(\.id)
            return item
        }
    }

    private static func coverage(of rows: [ResearchCoverage], samples: [ThreeOmegaStandardFigureContract.SampleInfo]) -> ResearchSubmitResult.Coverage {
        var out = ResearchSubmitResult.Coverage(total: rows.count)
        let names = Dictionary(samples.map { ($0.uid, $0.name) }, uniquingKeysWith: { first, _ in first })
        for row in rows {
            out.byState[row.state.rawValue, default: 0] += 1
            if row.state != .drawn {
                out.notDrawn.append(.init(
                    sample: names[row.sampleUID] ?? row.sampleUID, sampleUID: row.sampleUID, temperatureK: row.temperatureK,
                    harmonic: row.harmonic, device: row.device, state: row.state.rawValue, reason: row.reason
                ))
            }
        }
        return out
    }
}
