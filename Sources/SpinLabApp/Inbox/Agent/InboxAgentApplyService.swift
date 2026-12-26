import Foundation
import SpinLabCore
import SpinLabDomain

/// Runs a confirmed import plan (#528 phase 2): the personal archive copy first, then the SpinLab
/// Source and Dataset through the Inbox's own apply path.
///
/// A plan runs only when a fresh preview of the same inputs, answers, archive and Library still has
/// the confirmed digest, so a file changed or added after the confirmation is never written under the
/// old plan. Every step can be run again: the archive writer keeps a file that is already there, and
/// the Library ingest uses an operation ID derived from the plan, which answers from its stored receipt.
struct InboxAgentApplyService {
    struct Request {
        var preview: InboxAgentPreviewService.Request
        var confirmedPlan: InboxAgentPreview
        /// Delete the input files that the archive and the Library now hold (the plan's `inputCleanup`).
        var cleanInput = false
        /// With `cleanInput`: move those files to the Trash instead of deleting them (the one-step run, #601).
        var moveInputToTrash = false
        /// Leave the input folder exactly as it is: files the plan discards are not moved to the Trash either (the relay).
        var keepInput = false
        /// false: only the personal archive copy, so it can be checked before anything is stored (the relay).
        var storesInLibrary = true
    }

    var previewService: InboxAgentPreviewService
    var workflowDefinitions: [WorkflowDefinition]
    var applyService = InboxArchiveApplyService()
    var lease: LibraryWriteLease = .shared
    var leaseHolder: LibraryWriteLease.Holder = .app
    var now: () -> Date = Date.init
    var removeInputFile: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    var trashInputFile: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    func apply(_ request: Request) -> InboxAgentApplyResult {
        let fresh = previewService.preview(request.preview)
        var result = InboxAgentApplyResult(
            state: "done", planDigest: fresh.planDigest, finishedAt: now(), detail: nil, changes: [],
            archive: .init(state: fresh.archive.state), library: .init(state: "notNeeded"),
            measurements: [], otherFiles: [], notes: []
        )
        if request.confirmedPlan.schema != InboxAgentPreview.schemaName {
            return refused(result, "The plan is not a \(InboxAgentPreview.schemaName) file.")
        }
        if request.cleanInput, fresh.measurements.isEmpty, fresh.otherFiles.isEmpty, fresh.unreadable.isEmpty,
           !request.confirmedPlan.measurements.isEmpty,
           earlierRunVerified(request) {
            // An earlier run archived, stored and cleaned everything, and the archive and Library still hold it:
            // there is nothing left to do, and nothing to redo.
            result.detail = "Nothing is left in the input folder: an earlier run finished and cleaned it. Nothing was written."
            result.cleanup = .init(requested: true, files: [])
            return finish(result)
        }
        if fresh.planDigest != request.confirmedPlan.planDigest {
            result.state = "stale"
            result.changes = Self.changes(from: request.confirmedPlan, to: fresh)
            result.detail = "The files, answers or Library changed since the plan was confirmed. Nothing was written. Preview again and confirm the new plan."
            return finish(result)
        }
        if fresh.archive.state == "archiveInsideInput" {
            return refused(result, "The personal archive root is inside the input folder.")
        }

        let inputRoot = InboxAgentArchivePlanner.canonical(request.preview.inputRoot)
        let router = previewService.archiveRouter(for: request.preview)
        let writers = Self.writers(of: fresh, router: router)
        let otherArchive = router.otherFilesPlanner(measurements: fresh.measurements)
        let otherWriter = otherArchive.archiveRoot.map { InboxAgentArchiveWriter(archiveRoot: $0) }
        let toStore = request.storesInLibrary ? fresh.measurements.filter { $0.decisionForRun == "apply" } : []
        var libraryWriter = LibraryRun(root: request.preview.libraryRoot, needed: !toStore.isEmpty, lease: lease, holder: leaseHolder)
        result.library.state = request.storesInLibrary ? libraryWriter.state : "notRun"
        result.library.detail = libraryWriter.detail
        defer { libraryWriter.close() }

        for measurement in fresh.measurements {
            let decision = measurement.decisionForRun
            var archive = InboxAgentApplyResult.ArchiveStep(state: "notRun", files: [])
            if !["skip", "discard"].contains(decision) {
                archive = archiveStep(measurement, inputRoot: inputRoot, writer: writers.measurement[measurement.id], summary: &result.archive)
            }
            var library = InboxAgentApplyResult.LibraryStep(source: "notRun", sourceIDs: [], sampleUID: measurement.sample.sampleUID, dataset: "notReached")
            if decision == "apply", request.storesInLibrary {
                library = librarySteps(measurement, plan: fresh, inputRoot: inputRoot, run: libraryWriter, summary: &result.library)
            } else if decision == "archiveOnly" {
                // Why it is not stored: the same bytes come from another file of this batch, or the file is empty.
                library.detail = measurement.library.detail
            }
            result.measurements.append(.init(id: measurement.id, analysisInput: measurement.analysisInput, decision: decision, archive: archive, library: library))
        }
        if let otherWriter, otherArchive.state == "given" {
            let unplaced = Set(fresh.unplacedFiles)
            let reasons = Dictionary(fresh.inputCleanup.map { ($0.path, $0.reason) }, uniquingKeysWith: { a, _ in a })
            result.otherFiles = fresh.otherFiles.filter { $0.discard == nil }.map { file in
                unplaced.contains(file.path)
                    ? .init(path: file.path, outcome: "notPlaced", detail: (reasons[file.path] ?? nil) ?? "It has no archive destination: it stays in the input folder.")
                    : add(file, inputRoot: inputRoot, writer: otherWriter, summary: &result.archive)
            }
        }
        // Discarded files go to the Trash on every confirmed run, whether or not input cleaning was asked for.
        let discarded = (fresh.measurements.flatMap(\.files) + fresh.otherFiles).filter { $0.discard != nil }
        var discard = discarded.isEmpty || request.keepInput ? nil : InboxAgentDiscardRunner(inputRoot: inputRoot, trash: trashInputFile).run(discarded)
        let trashed = discard?.files.filter { $0.outcome == "movedToTrash" }.map(\.path) ?? []
        if request.cleanInput, !request.keepInput, fresh.archive.state == "given" {
            result.cleanup = InboxAgentInputCleanup.Runner(
                inputRoot: inputRoot, writers: writers.byPath,
                remove: request.moveInputToTrash ? trashInputFile : removeInputFile, movesToTrash: request.moveInputToTrash
            ).run(plan: fresh, result: result, alsoEmptied: trashed)
        } else {
            result.cleanup = .init(requested: false, files: [])
            if !trashed.isEmpty {
                discard?.removedFolders = InboxAgentEmptyInputFolders(inputRoot: inputRoot).removeEmptied(after: trashed, unreadable: fresh.unreadable)
            }
        }
        result.discard = discard
        return finish(result)
    }

    /// An empty input folder only means "already done" when the confirmed plan's files are still in the archive
    /// with the same bytes and its stored measurements still have their Source; otherwise the plan is stale.
    private func earlierRunVerified(_ request: Request) -> Bool {
        let plan = request.confirmedPlan
        guard plan.archive.state == "given" else { return false }
        let writers = Self.writers(of: plan, router: previewService.archiveRouter(for: request.preview)).byPath
        let files = Dictionary((plan.measurements.flatMap(\.files) + plan.otherFiles).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let cleaned = plan.inputCleanup.filter { $0.action == "clean" }
        guard !cleaned.isEmpty else { return false }
        for entry in cleaned {
            guard let file = files[entry.path], let sha = file.sha256, let writer = writers[entry.path], writer.holdsSameBytes(at: file.archivedAs, sha256: sha) else { return false }
        }
        for measurement in plan.measurements where measurement.decisionForRun == "apply" {
            guard let root = request.preview.libraryRoot, let uid = measurement.sample.sampleUID,
                  let sha = measurement.files.first(where: { $0.role == "analysisInput" })?.sha256 else { return false }
            let operationID = Self.ingestOperationID(libraryID: plan.library.libraryID, measurement: measurement, sampleUID: uid, sha256: sha)
            let service = LibraryAssetService(libraryStore: previewService.libraryStore)
            let stored = (try? service.operationExists(operationID, rootURL: root)) ?? false
            guard stored || measurement.library.plan == "reuseExistingSource" else { return false }
        }
        return true
    }

    // MARK: - Personal archive

    /// The archive writer of each measurement (by its ID) and of each input path: a measurement's files go to the
    /// folder its plan recorded, the files of no single measurement to the one folder all of them share.
    private static func writers(
        of plan: InboxAgentPreview, router: InboxAgentArchiveRouter
    ) -> (measurement: [String: InboxAgentArchiveWriter], byPath: [String: InboxAgentArchiveWriter]) {
        var byMeasurement: [String: InboxAgentArchiveWriter] = [:]
        var byPath: [String: InboxAgentArchiveWriter] = [:]
        for measurement in plan.measurements {
            guard let root = router.planner(prefix: measurement.personalArchive.prefix).archiveRoot else { continue }
            let writer = InboxAgentArchiveWriter(archiveRoot: root)
            byMeasurement[measurement.id] = writer
            for file in measurement.files { byPath[file.path] = writer }
        }
        if let root = router.otherFilesPlanner(measurements: plan.measurements).archiveRoot {
            let writer = InboxAgentArchiveWriter(archiveRoot: root)
            for file in plan.otherFiles where byPath[file.path] == nil { byPath[file.path] = writer }
        }
        return (byMeasurement, byPath)
    }

    private func archiveStep(
        _ measurement: InboxAgentPreview.Measurement, inputRoot: URL, writer: InboxAgentArchiveWriter?,
        summary: inout InboxAgentApplyResult.ArchiveSummary
    ) -> InboxAgentApplyResult.ArchiveStep {
        switch measurement.personalArchive.plan {
        case "inputIsArchive":
            return .init(state: "inputIsArchive", files: [])
        case "copy", "alreadyArchived", "copySkippingConflicts":
            guard let writer else { return .init(state: "notRun", files: []) }
            let files = measurement.files.map { add($0, inputRoot: inputRoot, writer: writer, summary: &summary) }
            let outcomes = Set(files.map(\.outcome))
            let state: String
            if outcomes.isSubset(of: ["added", "alreadyPresent"]) {
                state = "done"
            } else if outcomes.contains("failed") {
                state = "failed"
            } else if outcomes.contains("conflict"), measurement.personalArchive.plan != "copySkippingConflicts" {
                state = "conflict"
            } else if outcomes.isSubset(of: ["added", "alreadyPresent", "conflict"]) {
                // The researcher chose to keep both: the conflicting names stay as they are, which a rerun never changes.
                state = "doneSkippingConflicts"
            } else {
                state = "partial"
            }
            return .init(state: state, files: files)
        case "conflict":
            // Not answered yet: nothing of this measurement is added, so its folder is never half copied.
            return .init(state: "conflict", files: measurement.files.map { .init(path: $0.path, outcome: "notRun", detail: nil) })
        default:
            return .init(state: "notRun", files: [])
        }
    }

    private func add(
        _ file: InboxAgentPreview.FileEntry, inputRoot: URL, writer: InboxAgentArchiveWriter,
        summary: inout InboxAgentApplyResult.ArchiveSummary
    ) -> InboxAgentApplyResult.ArchivedFile {
        guard file.state == "local", let sha = file.sha256 else {
            summary.notDownloaded += file.state == "notDownloaded" ? 1 : 0
            summary.failed += file.state == "notDownloaded" ? 0 : 1
            return .init(path: file.path, outcome: file.state == "notDownloaded" ? "notDownloaded" : "failed",
                         detail: file.state == "notDownloaded" ? "A cloud placeholder: download it, then run again." : "The file could not be read.")
        }
        let placed = file.archivePath
        switch writer.add(source: inputRoot.appending(path: file.path, directoryHint: .notDirectory), expectedSHA256: sha, at: file.archivedAs) {
        case .added:
            summary.added += 1
            return .init(path: file.path, outcome: "added", detail: nil, archivedAs: placed)
        case .alreadyPresent:
            summary.alreadyPresent += 1
            return .init(path: file.path, outcome: "alreadyPresent", detail: nil, archivedAs: placed)
        case .conflict:
            summary.conflicts += 1
            return .init(path: file.path, outcome: "conflict", detail: "The archive holds a file of this name with other content. Both are left as they are.", archivedAs: placed)
        case let .failed(reason):
            summary.failed += 1
            return .init(path: file.path, outcome: "failed", detail: reason, archivedAs: placed)
        }
    }

    /// The files of the plan that the archive does not hold with the planned bytes, read back from the archive now.
    func filesMissingFromArchive(_ plan: InboxAgentPreview, request: InboxAgentPreviewService.Request) -> [String] {
        let writers = Self.writers(of: plan, router: previewService.archiveRouter(for: request)).byPath
        let unplaced = Set(plan.unplacedFiles)
        let files = plan.measurements.filter { !["skip", "discard"].contains($0.decisionForRun) }.flatMap(\.files)
            + plan.otherFiles.filter { $0.discard == nil && !unplaced.contains($0.path) }
        return files.filter { file in
            guard let sha = file.sha256, let writer = writers[file.path] else { return true }
            return !writer.holdsSameBytes(at: file.archivedAs, sha256: sha)
        }.map(\.path)
    }

    /// Moves verified input files to the Trash after archive, Library and plots have all been checked (the relay).
    /// Reuses `InboxAgentInputCleanup.Runner` so every file's archive bytes, Library Source and local SHA-256 are
    /// checked again immediately before moving it to the Trash.
    func trashVerifiedInput(
        _ plan: InboxAgentPreview, request: InboxAgentPreviewService.Request, result: InboxAgentApplyResult
    ) -> InboxAgentApplyResult.Cleanup {
        let inputRoot = InboxAgentArchivePlanner.canonical(request.inputRoot)
        let writers = Self.writers(of: plan, router: previewService.archiveRouter(for: request)).byPath
        return InboxAgentInputCleanup.Runner(
            inputRoot: inputRoot, writers: writers, remove: trashInputFile, movesToTrash: true
        ).run(plan: plan, result: result)
    }

    // MARK: - SpinLab Library

    /// The Library side of one run: the write lease is held from the first write to the end of the run.
    struct LibraryRun {
        var root: URL?
        var state: String
        var detail: String?
        let lease: LibraryWriteLease
        private var holds = false

        init(root: URL?, needed: Bool, lease: LibraryWriteLease, holder: LibraryWriteLease.Holder) {
            self.root = root
            self.lease = lease
            guard needed else { state = "notNeeded"; return }
            guard let root else { state = "notConfigured"; detail = "No Library was given."; return }
            guard case .v2 = LibraryLayoutRouter.resolve(rootURL: root) else {
                state = "refused"
                detail = "Only a SpinLab V2 Library can be written by a confirmed run."
                return
            }
            switch LibraryMigrationGuard.acquire(lease, rootURL: root, as: holder) {
            case .writable:
                state = "written"
                holds = true
            case let .readOnly(reason):
                state = "readOnly"
                detail = "\(reason). Close SpinLab, or open another Library in it, then run again."
                lease.release()
            default:
                state = "readOnly"
                detail = "The Library could not be opened for writing."
                lease.release()
            }
        }

        var canWrite: Bool { holds }

        mutating func close() {
            guard holds else { return }
            lease.release()
            holds = false
        }
    }

    /// One step per sample of a file that holds several, reported together: the first one that is not finished decides.
    private func librarySteps(
        _ measurement: InboxAgentPreview.Measurement, plan: InboxAgentPreview, inputRoot: URL, run: LibraryRun,
        summary: inout InboxAgentApplyResult.LibrarySummary
    ) -> InboxAgentApplyResult.LibraryStep {
        guard let targets = measurement.sample.channelTargets, !targets.isEmpty else {
            return libraryStep(measurement, channels: nil, plan: plan, inputRoot: inputRoot, run: run, summary: &summary)
        }
        let steps = targets.map { target in
            var one = measurement
            (one.sample.sampleUID, one.library) = (target.sampleUID, target.library)
            return libraryStep(one, channels: target.channels, plan: plan, inputRoot: inputRoot, run: run, summary: &summary)
        }
        var all = steps.first { !["stored", "alreadyStored"].contains($0.source) } ?? steps.first { $0.source == "stored" } ?? steps[0]
        all.sampleUID = measurement.sample.sampleUID
        all.sourceIDs = steps.flatMap(\.sourceIDs)
        all.dataset = steps.map(\.dataset).first { !["standardized", "notStandardized"].contains($0) }
            ?? steps.map(\.dataset).first { $0 != "standardized" } ?? "standardized"
        let details = zip(targets, steps).compactMap { target, step in step.detail.map { "\(target.libraryDisplayName): \($0)" } }
        all.detail = details.isEmpty ? nil : details.joined(separator: " ")
        return all
    }

    private func libraryStep(
        _ measurement: InboxAgentPreview.Measurement, channels: [String]?, plan: InboxAgentPreview, inputRoot: URL, run: LibraryRun,
        summary: inout InboxAgentApplyResult.LibrarySummary
    ) -> InboxAgentApplyResult.LibraryStep {
        var step = InboxAgentApplyResult.LibraryStep(source: "notRun", sourceIDs: [], sampleUID: measurement.sample.sampleUID, dataset: "notReached")
        guard run.canWrite, let root = run.root else {
            // "readOnly", "refused" or "notConfigured", as the run's Library part says.
            step.source = run.state
            step.detail = run.detail
            return step
        }
        guard let uid = measurement.sample.sampleUID,
              let input = measurement.files.first(where: { $0.role == "analysisInput" }), let sha = input.sha256 else {
            summary.failed += 1
            step.source = "failed"
            step.detail = "The sample or the file's bytes are not settled in the plan."
            return step
        }
        let service = LibraryAssetService(libraryStore: previewService.libraryStore)
        let operationID = Self.ingestOperationID(libraryID: plan.library.libraryID, measurement: measurement, sampleUID: uid, sha256: sha)
        let ownRunStarted = (try? service.operationExists(operationID, rootURL: root)) ?? false
        if !ownRunStarted, measurement.library.plan == "reuseExistingSource" {
            // Stored before, by the Inbox page or another plan: nothing is stored twice.
            summary.alreadyStored += 1
            step.source = "alreadyStored"
            step.sourceIDs = measurement.library.sourceIDs ?? []
            step.dataset = measurement.library.standardized == true ? "standardized" : "notStandardized"
            step.detail = measurement.library.standardized == true ? nil : "Stored before without a Dataset. Open it under the sample in the Library to standardize it."
            return step
        }
        guard ownRunStarted || measurement.library.plan == "newSource" else {
            summary.failed += 1
            step.source = "failed"
            step.detail = measurement.library.detail ?? "The Library could not be checked for an existing copy."
            return step
        }
        let url = inputRoot.appending(path: measurement.analysisInput, directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), AssetHashing.sha256Hex(data) == sha else {
            summary.failed += 1
            step.source = "failed"
            step.detail = "The original file changed or cannot be read since the plan was confirmed. Nothing was stored."
            return step
        }
        let answered = measurement.workflow.source == "answer" ? measurement.workflow.value : nil
        guard let pending = previewService.pendingImport(for: url, answeredWorkflow: answered) else {
            summary.failed += 1
            step.source = "failed"
            step.detail = "The Inbox no longer reads this file."
            return step
        }
        var draft = previewService.draftBuilder.draft(for: pending, suggestedProjectName: nil)
        if let workflow = measurement.workflow.value { draft.workflowID = workflow }
        draft.originalOnly = measurement.originalOnly == true
        draft.v2Targets = [V2IngestTarget(sampleUID: uid, ingestOperationID: operationID, effectiveChannelIDs: channels)]
        do {
            let applied = try applyService.apply(
                pending: pending, targets: [], libraryIndex: Self.unusedV1Index, libraryStore: previewService.libraryStore,
                libraryRootURL: root, draft: draft, workflowDefinitions: workflowDefinitions
            )
            guard let target = applied.v2TargetResults.first else {
                summary.failed += 1
                step.source = "failed"
                step.detail = "The Library gave no result for this file."
                return step
            }
            return Self.step(from: target, summary: &summary)
        } catch {
            summary.failed += 1
            step.source = "failed"
            step.detail = error.localizedDescription
            return step
        }
    }

    /// The V2 apply reads its targets from the draft; the V1 index argument is not used.
    private static let unusedV1Index = LibraryIndex(
        createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0), registryInternalPath: nil,
        registrySourcePath: nil, metadataColumnOrder: [], batches: [], samples: []
    )

    static func step(from target: V2TargetApplyResult, summary: inout InboxAgentApplyResult.LibrarySummary) -> InboxAgentApplyResult.LibraryStep {
        var step = InboxAgentApplyResult.LibraryStep(source: "failed", sourceIDs: [], sampleUID: target.sampleUID, dataset: "notReached")
        switch target.ingest {
        case let .applied(sourceID):
            summary.stored += 1
            step.source = "stored"
            step.sourceIDs = [sourceID]
        case let .failed(message):
            summary.failed += 1
            step.detail = message
            return step
        }
        switch target.standardize {
        case .standardized:
            summary.standardized += 1
            step.dataset = "standardized"
        case let .notStandardized(code):
            summary.notStandardized += 1
            step.dataset = "notStandardized"
            step.detail = "No Dataset was made (\(StandardizationRefusalText.reason(code)))."
        case let .pending(message):
            step.dataset = "pending"
            step.detail = message
        case let .sourceUnavailable(message):
            step.dataset = "sourceUnavailable"
            step.detail = message
        case let .conflict(message):
            step.dataset = "conflict"
            step.detail = message
        case .notReached:
            step.dataset = "notReached"
        }
        if let notice = target.notice { step.detail = [step.detail, notice].compactMap { $0 }.joined(separator: " ") }
        if target.plot == .queued { step.plot = "queued" }
        return step
    }

    /// Stable for the same Library, measurement, sample, bytes and confirmed reading, so running the
    /// same plan again answers from the stored receipt instead of storing the file a second time.
    static func ingestOperationID(libraryID: String?, measurement: InboxAgentPreview.Measurement, sampleUID: String, sha256: String) -> String {
        let conditions = measurement.conditions.compactMapValues(\.value).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        let key = (["inbox-agent", libraryID ?? "", measurement.id, sampleUID, sha256, measurement.workflow.value ?? "", measurement.measurementName] + conditions)
            .joined(separator: "\u{1F}")
        return "agent-" + String(AssetHashing.sha256Hex(Data(key.utf8)).prefix(40))
    }

    // MARK: - Result

    private func refused(_ result: InboxAgentApplyResult, _ reason: String) -> InboxAgentApplyResult {
        var result = result
        result.state = "refused"
        result.detail = reason + " Nothing was written."
        return finish(result)
    }

    private func finish(_ result: InboxAgentApplyResult) -> InboxAgentApplyResult {
        var result = result
        result.finishedAt = now()
        if result.state == "done" {
            let unfinished = result.measurements.contains { m in
                (m.decision != "skip" && !["done", "doneSkippingConflicts", "inputIsArchive", "notRun"].contains(m.archive.state))
                    || (m.decision == "apply" && result.library.state != "notRun" && !(["stored", "alreadyStored"].contains(m.library.source) && ["standardized", "notStandardized"].contains(m.library.dataset)))
            } || result.otherFiles.contains { !["added", "alreadyPresent", "notPlaced"].contains($0.outcome) }
                || (result.cleanup?.failed ?? 0) > 0
                || (result.discard?.failed ?? 0) > 0
            if unfinished { result.state = "partial" }
        }
        result.notes = [
            "Personal archive: files were only added. Nothing in the archive was changed, replaced, moved or deleted.",
            result.cleanup?.requested == true
                ? "Input folder: only files whose archive copy and Library Source were checked in this run were "
                    + ((result.cleanup?.movedToTrash ?? 0) > 0 ? "moved to the Trash" : "deleted") + "; see cleanup."
                : "Input folder: only read. Run again with --clean-input to delete the files the archive and the Library now hold.",
            "A file added to a synced folder (OneDrive, iCloud) is on this Mac now; whether the cloud copy has finished syncing is not checked.",
            "Measurements that still wait for an answer were not stored in SpinLab. Answer them, preview again, and run the new plan.",
        ]
        if result.discard != nil {
            result.notes.append("Discarded files (empty measurements, stray logs) were only moved to the Trash if they still had the planned bytes; the personal archive and the Library are never changed by it.")
        }
        if result.state == "partial", (result.cleanup.map { $0.deleted + $0.movedToTrash } ?? 0) + (result.discard?.movedToTrash ?? 0) > 0 {
            // Input files are gone now, so this plan's digest no longer matches the input folder (#587).
            result.detail = "Some input files were deleted and others were not. The input folder changed, so this plan no longer fits it: preview again and confirm the new plan. Running this plan again only reports it as stale."
            result.notes.append("Preview the input folder again and confirm the new plan to finish. Finished steps are not redone: nothing is archived or stored twice.")
        } else if result.state == "partial" {
            result.notes.append("Run the same plan again to finish what is missing. Finished steps are not redone.")
        }
        return result
    }

    /// The differences a person needs to re-confirm, measurement by measurement.
    static func changes(from old: InboxAgentPreview, to new: InboxAgentPreview) -> [InboxAgentApplyResult.Change] {
        var changes: [InboxAgentApplyResult.Change] = []
        if old.library.libraryID != new.library.libraryID || old.library.state != new.library.state {
            changes.append(.init(measurementID: "batch", what: "The Library is not the one the plan was made for."))
        }
        if old.archive.state != new.archive.state {
            changes.append(.init(measurementID: "batch", what: "The personal archive root is different."))
        }
        if old.rulesBook != new.rulesBook {
            changes.append(.init(measurementID: "batch", what: "The Rules Book changed."))
        }
        let oldByID = Dictionary(old.measurements.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let newByID = Dictionary(new.measurements.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in Set(oldByID.keys).subtracting(newByID.keys).sorted() {
            changes.append(.init(measurementID: id, what: "This measurement is no longer in the input folder."))
        }
        for m in new.measurements {
            guard let before = oldByID[m.id] else {
                changes.append(.init(measurementID: m.id, what: "A new measurement appeared: \(m.analysisInput)."))
                continue
            }
            if before.files.map(\.path) != m.files.map(\.path) || before.files.map(\.sha256) != m.files.map(\.sha256) || before.files.map(\.state) != m.files.map(\.state) {
                changes.append(.init(measurementID: m.id, what: "Its files or their content changed."))
            }
            if before.sample.sampleUID != m.sample.sampleUID || before.sample.name != m.sample.name {
                changes.append(.init(measurementID: m.id, what: "Its sample is different now."))
            }
            if before.workflow.value != m.workflow.value || before.conditions.mapValues(\.value) != m.conditions.mapValues(\.value) || before.measurementName != m.measurementName {
                changes.append(.init(measurementID: m.id, what: "Its measurement type or conditions read differently now."))
            }
            if before.decisionForRun != m.decisionForRun {
                changes.append(.init(measurementID: m.id, what: "It was \(before.decisionForRun) and is \(m.decisionForRun) now."))
            }
        }
        if old.otherFiles.map(\.path) != new.otherFiles.map(\.path) || old.otherFiles.map(\.sha256) != new.otherFiles.map(\.sha256) {
            changes.append(.init(measurementID: "batch", what: "Files outside any measurement changed."))
        }
        if changes.isEmpty {
            changes.append(.init(measurementID: "batch", what: "The open questions or the archive plan changed."))
        }
        return changes
    }
}

extension InboxAgentPreview.Measurement {
    var decisionForRun: String { InboxAgentPreviewService.decision(of: self) }
}
