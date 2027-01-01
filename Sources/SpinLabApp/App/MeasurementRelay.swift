import Foundation
import SpinLabCore

/// The relay of a measurement folder (#604): Download folder -> personal archive -> Library -> raw-value plots -> Trash.
/// Each step starts only after the one before was checked by reading back what it wrote, and a folder with any doubt
/// stops as a whole with every reason. Only after all four checks pass with no skipped, left-out or unreadable file are
/// the verified input files moved to the macOS Trash. It adds no import logic: the plan is the Inbox preview, the gate
/// `InboxAgentAutoGate`, the writes and Trash cleanup the confirmed run and the drawing `RawPlotRun`.
///
/// It is off until a folder is chosen with `relay on`. The background run then calls it once a minute.
struct MeasurementRelay {
    var store = Store()
    var archiveClaims = InboxAgentArchiveClaimStore()
    var lease: LibraryWriteLease = .shared
    var leaseHolder: LibraryWriteLease.Holder = .app
    var makeService: () -> InboxAgentPreviewService = InboxAgentCommandLine.serviceLikeTheApp
    var workflowDefinitions: () -> [WorkflowDefinition] = { WorkflowDefinitionStore().loadResult().definitions }
    var configureRules: () -> String = RuleLoader.configureRulesLikeTheApp
    /// Tells the researcher that a folder stopped; false when it could not be shown.
    var notify: @Sendable (_ title: String, _ body: String) async -> Bool = { _, _ in false }
    /// Moves a verified input file to the Trash after all four steps passed; injectable for tests.
    var trashInputFile: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    var logger: AppLogger = .shared

    /// A folder is taken once it has looked the same for this long, so a copy under way is never read.
    static let quietDelay: TimeInterval = 120
    /// A folder that stopped or failed is looked at again after this long: a missing sample may have been added since.
    static let retryDelay: TimeInterval = 600

    struct Batch: Codable, Equatable {
        /// Names, sizes and dates of the files, as last seen.
        var signature: String
        var seenAt: Date
        /// "settling" (still changing or new), "done", "stopped" (a doubt or a failed check), "waiting" (the Library is open elsewhere).
        var state: String
        /// The last step that was checked: "download", "archive", "library", "plots", "cleanupFailed" or "cleaned".
        var checked: String?
        var problems: [String] = []
        var measurements = 0
        var stored = 0
        var alreadyStored = 0
        var plots = 0
        var plotsToReview = 0
        /// Input files moved to the Trash after all four steps passed with no skipped, left-out or unreadable file.
        var movedToTrash: Int?
        /// Files without data, stray logs and files the researcher said to skip: they stay in the input folder and go nowhere.
        var leftOut: [String] = []
        var incompleteReasons: [String]?
        /// Stored measurements that have no plot, and why.
        var withoutPlot: [String] = []
        /// The researcher's answers for this folder as it is now (`relay run --answers`); a changed folder drops them.
        var answers: InboxAgentAnswers?
        var triedAt: Date?
        var notifiedAt: Date?

        func line(_ name: String) -> String {
            let retained = incompleteReasons.map { " Left in place: " + $0.joined(separator: " / ") } ?? ""
            if state == "done" {
                let trashed = (movedToTrash ?? 0) > 0 ? ", \(movedToTrash ?? 0) moved to Trash" : ""
                let cleanupNote = problems.isEmpty ? "" : "; cleanup failed: " + problems.joined(separator: " ")
                return "\(name): done, \(stored) stored, \(alreadyStored) stored before, \(plots) plots (\(plotsToReview) to review)\(trashed)\(cleanupNote)\(retained)"
            }
            return "\(name): \(state) after \(checked ?? "nothing"): " + problems.joined(separator: " ") + retained
        }
    }

    struct Record: Codable, Equatable {
        var schema = "spinlab.measurement-relay/v1"
        /// nil: the relay is off.
        var watchFolder: String?
        var batches: [String: Batch] = [:]
        /// When stored measurements without plots were last drawn, so a failing one is not tried every minute.
        var drewMissingAt: Date?
        var archives: [String: [String: ArchiveEntry]]?
    }

    /// The relay's setting and what became of each folder, beside the app's other internal state.
    struct Store {
        var url: URL = AppInternalPaths().appSupportDirectoryURL.appending(path: "measurement_relay.json")

        /// Throws when the file is there but cannot be read: a lost record must not look like "off".
        func load() throws -> Record {
            guard FileManager.default.fileExists(atPath: url.path) else { return Record() }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Record.self, from: Data(contentsOf: url))
        }

        func save(_ record: Record) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(record).write(to: url, options: .atomic)
        }

        /// Loads, edits, and saves under a cross-process advisory lock so background runs and CLI commands never overwrite each other.
        @discardableResult
        func mutate<T>(_ edit: (inout Record) throws -> T) throws -> T {
            let lockURL = url.appendingPathExtension("lock")
            try FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
            guard fd >= 0 else {
                throw AppError.io("cannot open relay lock file at \(lockURL.path)")
            }
            defer { close(fd) }
            guard flock(fd, LOCK_EX) == 0 else {
                throw AppError.io("cannot lock relay record at \(lockURL.path)")
            }
            defer { _ = flock(fd, LOCK_UN) }
            var record = try load()
            let before = record
            let result = try edit(&record)
            if record != before { try save(record) }
            return result
        }
    }

    // MARK: - Which folders

    /// A measurement folder is a direct subfolder whose name starts with its date (`20260101_…`); everything else in a
    /// Download folder is not looked into.
    static func isBatchName(_ name: String) -> Bool {
        name.range(of: #"^20\d{6}[_ -]"#, options: .regularExpression) != nil
    }

    static func scanBatchFolders(in watch: URL) throws -> (folders: [URL], errors: [(name: String, reason: String)]) {
        let entries = try FileManager.default.contentsOfDirectory(
            at: watch,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        )
        var folders: [URL] = []
        var errors: [(name: String, reason: String)] = []
        for url in entries {
            let name = url.lastPathComponent
            do {
                let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values.isDirectory == true, values.isSymbolicLink != true, isBatchName(name) {
                    folders.append(url)
                }
            } catch {
                if isBatchName(name) {
                    errors.append((name: name, reason: error.localizedDescription))
                }
            }
        }
        folders.sort { $0.lastPathComponent < $1.lastPathComponent }
        errors.sort { $0.name < $1.name }
        return (folders, errors)
    }

    static func batchFolders(in watch: URL) throws -> [URL] {
        try scanBatchFolders(in: watch).folders
    }

    static func signature(of folder: URL) throws -> String {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var problem: Error?
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [], errorHandler: { problem = $1; return false }) else {
            throw AppError.state("\(folder.lastPathComponent) cannot be read")
        }
        var lines: [String] = []
        for case let url as URL in files where url.lastPathComponent != ".DS_Store" {
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true else { continue }
            lines.append("\(url.path)|\(values.fileSize ?? -1)|\(values.contentModificationDate?.timeIntervalSince1970 ?? 0)")
        }
        if let problem { throw problem }
        return AssetHashing.sha256Hex(Data(lines.sorted().joined(separator: "\n").utf8))
    }

    // MARK: - One background run

    @MainActor
    static func checkIntake(in app: SpinLabAppState) async {
        let settings = app.library.librarySettings
        guard let root = settings.rootURL, !app.library.isLibraryReadOnly,
              !app.applyProgressState.isRunning, !app.phonePickupInFlight,
              LibraryWriteLease.shared.holdsWritableLease(for: root) else { return }
        let relay = MeasurementRelay(configureRules: { "Active Rules Book" }, notify: WebPublishHoldNotifier().post)
        let lines = await relay.runInBackground(libraryRoot: root, archiveRoots: ArchiveRootSettings.urls(settings), now: Date()) {
            !app.applyProgressState.isRunning && !app.phonePickupInFlight &&
                app.library.librarySettings.rootURL == root && !app.library.isLibraryReadOnly &&
                ArchiveRootSettings.urls(app.library.librarySettings) == ArchiveRootSettings.urls(settings)
        }
        guard !lines.isEmpty, app.library.librarySettings.rootURL == root else { return }
        app.inbox.lastApplySummary = lines.joined(separator: "\n")
        app.library.syncLibraryFromFiles()
        app.publish.libraryChanged()
    }

    /// Looks at every measurement folder, moves on the ones that are ready, and draws stored measurements that have no
    /// plot yet, however they came into the Library. Returns one line per folder something happened to.
    /// On the main actor, like every agent command: the Rules Book and its loader belong to it.
    @MainActor
    func runInBackground(libraryRoot: URL, archiveRoots: [String: URL], now: Date,
                         canContinue: () -> Bool = { true }) async -> [String] {
        do {
            let initial = try store.load()
            guard let watch = initial.watchFolder else { return [] }
            var session = InboxAgentApplyService.LibraryRun(root: libraryRoot, needed: true, lease: lease, holder: leaseHolder)
            let sessionID = lease.sessionID
            defer { if lease.sessionID == sessionID { session.close() } }
            guard session.canWrite else { return [session.detail ?? "Library unavailable."] }
            let (snapshots, warnings) = try await Task.detached(priority: .utility) {
                try Self.archiveSnapshots(libraryRoot: libraryRoot, roots: archiveRoots)
            }.value
            guard !Task.isCancelled, canContinue(), lease.sessionID == sessionID,
                  lease.holdsWritableLease(for: libraryRoot) else { return [] }
            let current = try store.load()
            guard current.watchFolder == watch else { return [] }
            var lines = try warnings + processArchives(snapshots, libraryRoot: libraryRoot, now: now)
            var batchesSnapshot = current.batches

            func persistBatch(_ name: String, _ batch: Batch) throws {
                try store.mutate { fresh in
                    guard fresh.watchFolder == watch else { return }
                    var updated = batch
                    if let existing = fresh.batches[name],
                       existing.signature == updated.signature,
                       let existingAnswers = existing.answers {
                        updated.answers = existingAnswers
                    }
                    fresh.batches[name] = updated
                    batchesSnapshot[name] = updated
                }
            }

            let scanned = try Self.scanBatchFolders(in: URL(fileURLWithPath: watch, isDirectory: true))
            for err in scanned.errors {
                let known = batchesSnapshot[err.name]
                let problems = ["\(err.name): \(err.reason)"]
                var batch = Batch(signature: known?.signature ?? "", seenAt: known?.seenAt ?? now, state: "stopped", checked: "download", problems: problems, triedAt: now)
                if known?.problems == problems { batch.notifiedAt = known?.notifiedAt }
                if known?.state != batch.state || known?.problems != batch.problems { lines.append(batch.line(err.name)) }
                try persistBatch(err.name, batch)
            }

            for folder in scanned.folders {
                let name = folder.lastPathComponent
                let signature: String
                do {
                    signature = try Self.signature(of: folder)
                } catch {
                    let known = batchesSnapshot[name]
                    let problems = ["\(name): \(error.localizedDescription)"]
                    var batch = Batch(signature: known?.signature ?? "", seenAt: known?.seenAt ?? now, state: "stopped", checked: "download", problems: problems, triedAt: now)
                    if known?.problems == problems { batch.notifiedAt = known?.notifiedAt }
                    if known?.state != batch.state || known?.problems != batch.problems { lines.append(batch.line(name)) }
                    try persistBatch(name, batch)
                    continue
                }
                guard let known = batchesSnapshot[name], known.signature == signature else {
                    let settling = Batch(signature: signature, seenAt: now, state: "settling")
                    try persistBatch(name, settling)
                    continue
                }
                guard Self.isDue(known, now: now) else { continue }
                var batch = move(folder, signature: signature, libraryRoot: libraryRoot, archiveRoots: archiveRoots, answers: known.answers, now: now)
                batch.seenAt = known.seenAt
                if batch.problems == known.problems { batch.notifiedAt = known.notifiedAt }
                if batch.state != known.state || batch.problems != known.problems { lines.append(batch.line(name)) }
                try persistBatch(name, batch)
            }

            let freshForMissing = try store.load()
            if freshForMissing.drewMissingAt.map({ now.timeIntervalSince($0) >= Self.retryDelay }) ?? true {
                do {
                    if let line = try drawMissing(libraryRoot: libraryRoot) {
                        try store.mutate { fresh in fresh.drewMissingAt = now }
                        lines.append(line)
                    }
                } catch {
                    logger.warning(.library, "Measurement relay could not draw missing plots", metadata: ["error": error.localizedDescription])
                    lines.append("Missing plots could not be drawn: \(error.localizedDescription)")
                }
            }
            session.close()
            for (name, batch) in batchesSnapshot where batch.state == "stopped" && batch.notifiedAt == nil && !WebPublishHoldNotifier.isQuiet(now) {
                let body = "\(name): " + (batch.problems.first ?? "") + (batch.problems.count > 1 ? " (\(batch.problems.count - 1) more)" : "")
                if await notify("A measurement folder stopped", body) {
                    try store.mutate { fresh in
                        guard fresh.watchFolder == watch,
                              fresh.batches[name]?.signature == batch.signature else { return }
                        fresh.batches[name]?.notifiedAt = now
                    }
                }
            }
            if !WebPublishHoldNotifier.isQuiet(now) {
                let archives = try store.load().archives ?? [:]
                for key in archives.keys.sorted() {
                    guard let entries = archives[key] else { continue }
                    for path in entries.keys.sorted() {
                        guard let entry = entries[path] else { continue }
                        if let pending = entry.pending, pending.state == "stopped", pending.notifiedAt == nil {
                            let title = entry.warning == "changed" ? "An archive file changed" : "An archive file stopped"
                            let body = "\(path): " + (pending.problems.first ?? "") + (pending.problems.count > 1 ? " (\(pending.problems.count - 1) more)" : "")
                            if await notify(title, body) {
                                try store.mutate { fresh in
                                    guard fresh.archives?[key]?[path]?.pending?.signature == pending.signature,
                                          fresh.archives?[key]?[path]?.pending?.problems == pending.problems else { return }
                                    fresh.archives?[key]?[path]?.pending?.notifiedAt = now
                                    if fresh.archives?[key]?[path]?.warning != nil {
                                        fresh.archives?[key]?[path]?.warningNotifiedAt = now
                                    }
                                }
                            }
                        } else if let warning = entry.warning, entry.warningNotifiedAt == nil {
                            let title = warning == "missing" ? "An archive file is missing" : "An archive file changed"
                            let body = warning == "missing" ? "Archive file missing: \(path)" : "Archive file changed: \(path)"
                            if await notify(title, body) {
                                try store.mutate { fresh in
                                    guard fresh.archives?[key]?[path]?.warning == warning else { return }
                                    fresh.archives?[key]?[path]?.warningNotifiedAt = now
                                }
                            }
                        }
                    }
                }
            }

            for line in lines { logger.info(.library, "Measurement relay", metadata: ["result": line]) }
            return lines
        } catch {
            logger.warning(.library, "Measurement relay could not run", metadata: ["error": error.localizedDescription])
            return ["The relay could not run: \(error.localizedDescription)"]
        }
    }

    static func isDue(_ batch: Batch, now: Date) -> Bool {
        switch batch.state {
        case "done": return false
        case "settling": return now.timeIntervalSince(batch.seenAt) >= quietDelay
        case "waiting": return true
        default: return batch.triedAt.map { now.timeIntervalSince($0) >= retryDelay } ?? true
        }
    }

    // MARK: - One folder

    /// Takes one folder through every step it is ready for. Safe to repeat: finished steps are found and only checked again.
    func move(_ folder: URL, signature: String, libraryRoot: URL, archiveRoots: [String: URL], answers: InboxAgentAnswers? = nil, now: Date) -> Batch {
        var batch = Batch(signature: signature, seenAt: now, state: "stopped", answers: answers, triedAt: now)
        do {
            let request = InboxAgentPreviewService.Request(
                inputRoot: folder, libraryRoot: libraryRoot, archiveRoot: nil, prefixArchiveRoots: archiveRoots,
                answers: answers, rulesBook: configureRules()
            )
            try steps(request, libraryRoot: libraryRoot, batch: &batch)
        } catch {
            batch.problems.append(error.localizedDescription)
        }
        return batch
    }

    func steps(_ request: InboxAgentPreviewService.Request, libraryRoot: URL, batch: inout Batch) throws {
        var applier = InboxAgentApplyService(previewService: makeService(), workflowDefinitions: workflowDefinitions(), lease: lease)
        applier.leaseHolder = leaseHolder
        applier.trashInputFile = trashInputFile
        let plan = applier.previewService.preview(request)
        let incomplete = plan.measurements.filter { $0.status == "incomplete" }
        batch.incompleteReasons = incomplete.isEmpty ? nil : incomplete.map {
            "\($0.analysisInput) — \($0.library.detail ?? "Incomplete measurement")"
        }
        batch.measurements = plan.measurements.count - incomplete.count
        batch.leftOut = plan.otherFiles.filter { $0.discard != nil }.map(\.path)
            + incomplete.flatMap { $0.files.map(\.path) }
            + plan.measurements.filter { $0.status == "skipped" }.map(\.analysisInput)
        if !incomplete.isEmpty && batch.measurements == 0 && plan.unreadable.isEmpty && plan.otherFiles.isEmpty,
           incomplete.allSatisfy({ $0.files.allSatisfy { $0.state == "local" } }) {
            batch.state = "done"
            batch.checked = "incomplete"
            return
        }
        if let path = request.archiveInput {
            guard plan.archive.state == "inputIsArchive", plan.measurements.count == 1,
                  let measurement = plan.measurements.first, measurement.analysisInput == path else {
                batch.problems = ["The archive measurement is no longer available."]
                return
            }
            if measurement.files.contains(where: { $0.state == "notDownloaded" }) {
                batch.state = "waiting"
                batch.problems = ["Waiting for the archive files to download."]
                return
            }
            let missing = applier.filesMissingFromArchive(plan, request: request)
            guard missing.isEmpty, let hash = measurement.files.first(where: { $0.role == "analysisInput" })?.sha256 else {
                batch.problems = ["Archive readback failed: " + missing.joined(separator: ", ")]
                return
            }
            let reader = StoredSourceTableReader(service: LibraryAssetService(libraryStore: applier.previewService.libraryStore))
            let known = try reader.verifiedSourceIDs(sha256: hash, rootURL: libraryRoot)
            if !known.isEmpty {
                batch.measurements = 1
                batch.alreadyStored = known.count
                batch.checked = "library"
                try verifyPlots(known, libraryRoot: libraryRoot, batch: &batch)
                return
            }
        }
        let judgment = InboxAgentAutoGate.judge(plan, keepsInput: true, acceptsAnswers: batch.answers != nil)
        guard judgment.autoApply else {
            batch.problems = judgment.problems.map { "\($0.subject): \($0.detail)" }
            return
        }
        batch.checked = "download"

        // 2–3. One confirmed run verifies the complete archive before ingesting from it.
        let stored = applier.apply(.init(preview: request, confirmedPlan: plan, keepInput: true))
        guard stored.library.state != "notRun", !["refused", "stale"].contains(stored.state) else {
            batch.problems = Self.problems(of: stored, archive: true)
            return
        }
        batch.checked = "archive"
        if stored.library.state == "readOnly" {
            batch.state = "waiting"
            batch.problems = [stored.library.detail ?? "The Library is open elsewhere."]
            return
        }
        guard stored.state == "done" else {
            batch.problems = Self.problems(of: stored, archive: false)
            return
        }
        let known = plan.measurements.filter { $0.decisionForRun == "apply" && $0.library.plan == "reuseExistingSource" }.count
        (batch.stored, batch.alreadyStored) = (stored.library.stored + stored.library.alreadyStored - known, known)
        let service = LibraryAssetService(libraryStore: applier.previewService.libraryStore)
        let reader = StoredSourceTableReader(service: service)
        let hashes = Dictionary(plan.measurements.map { m in (m.id, m.files.first { $0.role == "analysisInput" }?.sha256) }, uniquingKeysWith: { a, _ in a })
        var sourceIDs = Set<String>()
        for measurement in stored.measurements where measurement.decision == "apply" {
            guard let sha = hashes[measurement.id] ?? nil, !measurement.library.sourceIDs.isEmpty else {
                batch.problems.append("\(measurement.analysisInput): the Library names no stored copy.")
                continue
            }
            for id in measurement.library.sourceIDs {
                guard try reader.holds(sha256: sha, sourceID: id, rootURL: libraryRoot) else {
                    batch.problems.append("\(measurement.analysisInput): its Library copy does not read back with the same bytes.")
                    continue
                }
                sourceIDs.insert(id)
            }
        }
        guard batch.problems.isEmpty else { return }
        batch.checked = "library"

        try verifyPlots(sourceIDs, libraryRoot: libraryRoot, batch: &batch)
        guard batch.state == "done" else { return }

        // 5. Safe cleanup: move the input files to the Trash only when all 4 steps passed with no skipped, left-out or unreadable file.
        guard plan.archive.state == "given", batch.leftOut.isEmpty,
              batch.withoutPlot.isEmpty,
              plan.unreadable.isEmpty,
              plan.measurements.allSatisfy({ ["apply", "archiveOnly"].contains($0.decisionForRun) }),
              !plan.inputCleanup.isEmpty,
              plan.inputCleanup.allSatisfy({ $0.action == "clean" })
        else { return }
        let cleaned = applier.trashVerifiedInput(plan, request: request, result: stored)
        batch.movedToTrash = cleaned.movedToTrash
        if cleaned.failed > 0 {
            batch.checked = "cleanupFailed"
            batch.problems = cleaned.files.filter { $0.outcome == "failed" }.map { "\($0.path): could not move to Trash. " + ($0.reason ?? "") }
        } else if cleaned.kept == 0, cleaned.movedToTrash > 0 {
            batch.checked = "cleaned"
        }
    }

    private func verifyPlots(_ sourceIDs: Set<String>, libraryRoot: URL, batch: inout Batch) throws {
        // 4. Plots, then every record and picture looked up.
        let drawn = try RawPlotCommand.draw(.init(sampleUIDs: nil, sourceIDs: sourceIDs), libraryRoot: libraryRoot, lease: lease, holder: leaseHolder)
        if drawn.state == "readOnly" {
            batch.state = "waiting"
            batch.problems = [drawn.detail ?? "The Library is open elsewhere."]
            return
        }
        batch.problems = drawn.failed.map { "\($0.fileName): " + $0.reasons.joined(separator: " ") }
        let store = RawPlotStore(rootURL: libraryRoot)
        let records = try store.records().filter { sourceIDs.contains($0.sourceID) }
        for id in sourceIDs.subtracting(records.map(\.sourceID)).sorted() where drawn.failed.allSatisfy({ $0.sourceID != id }) {
            batch.problems.append("\(id): it has no plot record.")
        }
        for record in records where try !store.hasAllFiles(record) { batch.problems.append("\(record.fileName): a picture or its curve is missing.") }
        guard drawn.state == "done", batch.problems.isEmpty else {
            if batch.problems.isEmpty { batch.problems = ["The plots could not be drawn (\(drawn.state)). " + (drawn.detail ?? "")] }
            return
        }
        (batch.plots, batch.plotsToReview) = (drawn.plots, drawn.plotsToReview)
        batch.withoutPlot = drawn.withoutPlot.map { "\($0.fileName): " + $0.reasons.joined(separator: " ") }
        batch.checked = "plots"
        batch.state = "done"
    }

    private static func problems(of result: InboxAgentApplyResult, archive: Bool) -> [String] {
        var lines = result.changes.map(\.what)
        for m in result.measurements where m.decision != "skip" {
            if archive, !["done", "inputIsArchive"].contains(m.archive.state) {
                let details = m.archive.files.compactMap(\.detail)
                lines.append("\(m.analysisInput): the archive step is \(m.archive.state). " + details.joined(separator: " "))
            } else if !archive, m.decision == "apply", !["stored", "alreadyStored"].contains(m.library.source) || !["standardized", "notStandardized"].contains(m.library.dataset) {
                lines.append("\(m.analysisInput): the Library step is \(m.library.source), \(m.library.dataset). " + (m.library.detail ?? ""))
            }
        }
        lines += result.otherFiles.filter { ["conflict", "failed", "notDownloaded"].contains($0.outcome) }.map { "\($0.path): \($0.detail ?? $0.outcome)" }
        return lines.isEmpty ? ["The step ended as \(result.state). " + (result.detail ?? "")] : lines
    }

    // MARK: - Measurements stored another way

    /// Draws what the app window or an agent command stored since; nil when every stored measurement has its record.
    private func drawMissing(libraryRoot: URL) throws -> String? {
        let store = RawPlotStore(rootURL: libraryRoot)
        let catalog = try LibraryAssetService(libraryStore: LibraryStore()).listMeasurementCatalog(rootURL: libraryRoot)
        let owned = catalog.datasets.map { ($0.sampleUID, $0.sourceID) } + catalog.sourceOnly.map { ($0.sampleUID, $0.sourceID) }
        let missing = Set(owned.filter { !store.hasRecord(sampleUID: $0.0, sourceID: $0.1) }.map(\.1))
        guard !missing.isEmpty else { return nil }
        let report = try RawPlotCommand.draw(.init(sampleUIDs: nil, sourceIDs: missing), libraryRoot: libraryRoot, lease: lease, holder: leaseHolder)
        let failures = report.failed.map { " \($0.fileName): " + $0.reasons.joined(separator: " ") }.joined()
        return "Plots of \(missing.count) stored measurement(s) that had none: \(report.state), \(report.plots) plots.\(failures)"
    }
}
