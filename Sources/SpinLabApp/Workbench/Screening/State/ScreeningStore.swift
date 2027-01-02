import Foundation
import SpinLabCore

/// The saved screening runs: one folder per id under `screenings/` of SpinLab's own data folder, never in the Library.
/// `result.json` is the whole report, `index.html` the same for reading, `figures/` the figures SpinLab drew of the matches.
struct ScreeningStore {
    var folder: URL = AppInternalPaths.userDataDirectory(
        in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    ).appending(path: "screenings", directoryHint: .isDirectory)

    func runFolder(_ id: String) -> URL { folder.appending(path: id, directoryHint: .isDirectory) }

    func figuresFolder(_ id: String) -> URL { runFolder(id).appending(path: "figures", directoryHint: .isDirectory) }

    /// The saved report of an id. An id nobody saved is an error, not an empty list.
    func load(_ id: String) throws -> ScreeningRun.Report {
        let file = runFolder(id).appending(path: "result.json")
        guard id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), FileManager.default.fileExists(atPath: file.path) else {
            throw AppError.validation("There is no screening run \(id) on this Mac. A list without a run is not a screening result")
        }
        return try JSONDecoder().decode(ScreeningRun.Report.self, from: Data(contentsOf: file))
    }

    /// Saves a run with the figures of its matches and returns the report with the figures named. The same result saved
    /// again replaces nothing: it has the same id. `seal` gets the folder of the figures right after SpinLab drew them.
    func save(
        _ report: ScreeningRun.Report, rootURL: URL, service: LibraryAssetService, counting: ((Int, Int) -> Void)? = nil, seal: ((URL) throws -> Void)? = nil
    ) throws -> ScreeningRun.Report {
        let target = runFolder(report.id)
        if FileManager.default.fileExists(atPath: target.appending(path: "result.json").path) { return try load(report.id) }
        // A folder without its result was cut off while it was written.
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var saved = report
        do {
            try draw(&saved, into: target, rootURL: rootURL, service: service, counting: counting)
        } catch {
            saved.notes.append("The figures could not be drawn: \(error.localizedDescription)")
        }
        let figures = figuresFolder(report.id)
        if let seal, FileManager.default.fileExists(atPath: figures.path) {
            // Without the seal they are drawn again when the result is published.
            do { try seal(figures) } catch { AppLogger.shared.warning(.system, "The figures of a screening run could not be sealed", metadata: ["run": report.id, "error": error.localizedDescription]) }
        }
        try Data(ScreeningPage.html(saved).utf8).write(to: target.appending(path: "index.html"), options: .atomic)
        try ScreeningRun.encode(saved).write(to: target.appending(path: "result.json"), options: .atomic)
        return saved
    }

    /// The loops of every group that matches, by SpinLab's standard figure run (`analyze figures`).
    private func draw(
        _ report: inout ScreeningRun.Report, into target: URL, rootURL: URL, service: LibraryAssetService, counting: ((Int, Int) -> Void)?
    ) throws {
        let wanted = Set(report.matches.flatMap(\.groups).filter { $0.verdict == .yes }.flatMap(\.values).map(\.datasetID))
        guard !wanted.isEmpty else { return }
        let drawn = try ThreeOmegaStandardFigureRun.run(
            selection: .init(datasetIDs: wanted.sorted()), request: try ThreeOmegaStandardFigureRun.parseRequest(views: nil, with: nil, offset: nil),
            rootURL: rootURL, service: service, outputFolder: target.appending(path: "figures", directoryHint: .isDirectory), counting: counting
        )
        for sample in report.matches.indices {
            for group in report.matches[sample].groups.indices where report.matches[sample].groups[group].verdict == .yes {
                let datasets = Set(report.matches[sample].groups[group].values.map(\.datasetID))
                report.matches[sample].groups[group].figures = drawn.figures
                    .filter { !$0.datasets.isEmpty && $0.datasets.allSatisfy { datasets.contains($0.id) } }
                    .sorted { ($0.harmonic, $0.id) < ($1.harmonic, $1.id) }.map { "figures/\($0.image)" }
            }
        }
    }
}

/// What changed when a saved run was asked again.
struct ScreeningRepeat: Codable, Sendable {
    struct Change: Codable, Sendable {
        var sample: String
        var sampleUID: String
        var was: String
        var now: String
    }

    var schema = "spinlab.screening-repeat/v1"
    var run: String
    /// "same" (the same list with the same numbers) or "changed".
    var state: String
    /// The id of today's result; the same id when nothing changed.
    var now: String
    var datasetsAdded: [String]
    var datasetsRevised: [String]
    var datasetsGone: [String]
    /// Samples whose answer changed.
    var changes: [Change]
    var page: String

    init(old: ScreeningRun.Report, new: ScreeningRun.Report, page: URL) {
        func answers(_ report: ScreeningRun.Report) -> [String: ScreeningSampleResult] {
            Dictionary((report.matches + report.cannotJudge + report.nonMatches).map { ($0.sampleUID, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let before = answers(old), after = answers(new)
        run = old.id
        now = new.id
        state = old.id == new.id ? "same" : "changed"
        datasetsAdded = new.datasets.keys.filter { old.datasets[$0] == nil }.sorted()
        datasetsGone = old.datasets.keys.filter { new.datasets[$0] == nil }.sorted()
        datasetsRevised = new.datasets.filter { old.datasets[$0.key] != nil && old.datasets[$0.key] != $0.value }.keys.sorted()
        changes = Set(before.keys).union(after.keys).sorted().compactMap { uid in
            let was = before[uid]?.verdict.rawValue ?? "not asked", now = after[uid]?.verdict.rawValue ?? "not there"
            return was == now ? nil : Change(sample: (after[uid] ?? before[uid])?.sample ?? uid, sampleUID: uid, was: was, now: now)
        }
        self.page = page.path
    }
}
