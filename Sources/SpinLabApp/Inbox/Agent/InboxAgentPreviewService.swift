import Foundation
import SpinLabDomain

/// Builds the read-only import plan of a folder for the local Agent (#528 phase 1).
///
/// It reuses what the Inbox page uses for the same files: the import pipeline's file choice and
/// file-name parsing, the shared confirmation draft builder, the routing state's Library matching,
/// the warning presentation and the V2 duplicate-source check. Building a preview reads the input
/// folder, the archive root and the Library, and writes nothing to any of them.
struct InboxAgentPreviewService {
    struct Request {
        var inputRoot: URL
        var libraryRoot: URL?
        var archiveRoot: URL?
        /// Batch prefix -> personal archive folder from the Library settings. Used only when `archiveRoot` is nil.
        var prefixArchiveRoots: [String: URL] = [:]
        /// Whether a folder from the settings may be used (an isolated launch allows only its own folders).
        var archiveRootAllowed: (URL) -> Bool = { _ in true }
        var answers: InboxAgentAnswers?
        var rulesBook: String
    }

    var importPipeline: SpinLabImportPipeline
    var draftBuilder: InboxConfirmationDraftBuilder
    var registrySubstrateRules: any RegistrySubstrateRuleProviding = RegistrySubstrateRuleBook()
    var routingCapabilities: RoutingCapabilities = .live
    var ruleRuntime: any RuleRuntimeCapability = DefaultRuleRuntimeCapability()
    var libraryStore = LibraryStore()
    var scanner = InboxAgentMeasurementScanner()
    var now: () -> Date = Date.init

    func archiveRouter(for request: Request) -> InboxAgentArchiveRouter {
        InboxAgentArchiveRouter(
            inputRoot: request.inputRoot, explicit: request.archiveRoot, libraryRoot: request.libraryRoot,
            byPrefix: request.prefixArchiveRoots, allowed: request.archiveRootAllowed, probe: scanner.probe
        )
    }

    func preview(_ request: Request) -> InboxAgentPreview {
        let library = loadLibrary(request.libraryRoot)
        let routing = InboxRoutingState(routingCapabilities: routingCapabilities, ruleRuntime: ruleRuntime)
        routing.rebuildDrawerMatchCandidates(from: library.samples)
        let resolver = ArchivedRecordResolverService(registrySubstrateRules: registrySubstrateRules)
        let presentationBuilder = PendingRoutePresentationBuilder()
        let router = archiveRouter(for: request)
        // An input folder inside the personal archive holds archived files, which are never trashed.
        let scan = scanner.scan(
            inputRoot: request.inputRoot,
            supportedExtensions: importPipeline.supportedFileExtensions,
            ignoredExtensions: importPipeline.ignoredFileExtensions,
            discardsEmpty: !router.inputIsInsideArchive
        )
        var planners: [String: InboxAgentArchivePlanner] = [:]
        var questions = QuestionBook()
        var measurements: [InboxAgentPreview.Measurement] = []
        var firstPathBySHA: [String: String] = [:]

        for scanned in scan.measurements {
            let files = scanned.files.map(hashedEntry)
            let input = files.first { $0.role == "analysisInput" } ?? hashedEntry(scanned.analysisInput)
            let id = Self.measurementID(for: scanned.analysisInput.relativePath)
            if let reason = scanned.analysisInput.discard {
                // No data: nothing is read, asked, archived or stored; the files are marked and a confirmed run trashes them.
                var empty = InboxAgentPreview.Measurement.placeholder
                (empty.id, empty.folder, empty.analysisInput, empty.files, empty.status) = (id, scanned.folder, scanned.analysisInput.relativePath, files, "discard")
                let detail = "The measurement has no data (\(reason)): it and all its files are discarded, not archived and not stored."
                empty.library = .init(plan: "discard", detail: detail)
                empty.personalArchive = .init(plan: "discard", destination: nil, detail: detail)
                measurements.append(empty)
                continue
            }
            guard let pending = pendingImport(for: scanned.analysisInput.url) else { continue }
            let lookup = draftBuilder.registryLookup(for: pending)
            let draft = draftBuilder.draft(for: pending, suggestedProjectName: nil)
            let snapshot = routing.pendingRoutingSnapshot(for: pending)
            let presentation = presentationBuilder.build(
                pending: pending, routingSnapshot: snapshot,
                substrateWarning: resolver.substrateWarning(for: pending, registryLookup: lookup)
            )
            var measurement = InboxAgentPreview.Measurement(
                id: id, folder: scanned.folder, analysisInput: scanned.analysisInput.relativePath, files: files,
                workflow: workflowValue(draft: draft, hints: pending.parsedHints),
                sample: sampleTarget(draft: draft, hints: pending.parsedHints, lookup: lookup, snapshot: snapshot, library: library, routing: routing),
                measurementName: draft.measurementName,
                conditions: conditionValues(draft: draft, hints: pending.parsedHints),
                routeStatus: presentation.verdict.rawValue,
                warnings: presentation.warningItems.map { .init(message: $0.message, source: $0.source.rawValue, code: $0.reasonCode) },
                library: .init(plan: "notChecked", detail: nil),
                personalArchive: .init(plan: "noArchiveRoot", destination: nil, detail: nil),
                questionIDs: [], status: "ready"
            )
            askAboutTarget(&questions, about: &measurement, snapshot: snapshot, library: library, answers: request.answers)
            // The folder follows the batch of the sample as settled just now (a Library sample's own batch wins).
            let batch = measurement.sample.sampleUID.flatMap { library.sample(uid: $0)?.batchId } ?? measurement.sample.batch
            let route = router.route(batch: batch)
            let archive = route.planner
            planners[id] = archive
            measurement.personalArchive = archive.state == "given" ? Self.pendingPlan : archive.plan(for: files, folder: scanned.folder)
            if archive.archiveRoot == nil, let detail = route.detail { measurement.personalArchive.detail = detail }
            (measurement.personalArchive.prefix, measurement.personalArchive.rootID) = (route.prefix, route.rootID)
            if archive.state == "given", measurement.status != "skipped" {
                placeByRule(&questions, measurement: &measurement, archive: archive, library: library, answers: request.answers)
                (measurement.personalArchive.prefix, measurement.personalArchive.rootID) = (route.prefix, route.rootID)
            }
            askAboutArchive(&questions, about: &measurement, answers: request.answers)

            if measurement.status == "skipped" {
                // A skipped file is not imported, so it never stands in for a later copy of the same bytes.
                measurement.library = .init(plan: "skipped", detail: nil)
            } else if let sha = input.sha256, let first = firstPathBySHA[sha] {
                measurement.library = .init(plan: "duplicateInBatch", detail: "Same content as \(first) in this batch: imported once.")
            } else {
                if let sha = input.sha256 { firstPathBySHA[sha] = input.path }
                measurement.library = libraryPlan(for: measurement, input: input, url: scanned.analysisInput.url, library: library)
            }
            measurement.status = Self.status(of: measurement, input: input)
            measurements.append(measurement)
        }

        // A file of no single measurement goes where the measurements at its nearest folder level go, or stays (#576).
        let otherArchive = router.otherFilesPlanner(measurements: measurements)
        let archiveState = Self.summaryState(measurements: measurements, explicit: router.explicit != nil, other: otherArchive)
        // Stray logs are marked and kept out of the placement: they are not archived.
        let strayLogs = scan.otherFiles.filter { $0.discard != nil }.map(hashedEntry)
        let placement = InboxAgentOtherFilePlacement.place(scan.otherFiles.filter { $0.discard == nil }.map(hashedEntry), measurements: measurements, archiveState: otherArchive.state)
        let otherFiles = placement.files + strayLogs
        let unplaced = placement.unplaced
        for conflict in otherArchive.conflicts(in: placement.files.filter { unplaced[$0.path] == nil }) {
            var unused = InboxAgentPreview.Measurement.placeholder
            _ = questions.ask(
                .init(id: "archive-conflict:\(conflict.path)", kind: "archiveConflict", subject: conflict.path,
                      why: "A file with this name and different content is already in the personal archive. Neither file is changed.",
                      measurementIDs: [], accepts: ["skip"], candidates: []),
                for: &unused, answers: request.answers
            )
        }
        let open = questions.questions
        var preview = InboxAgentPreview(
            planDigest: "", generatedAt: now(), rulesBook: request.rulesBook,
            library: .init(state: library.state, activeSampleCount: library.samples.count, detail: library.detail, libraryID: library.libraryID),
            archive: .init(state: archiveState),
            counts: Self.counts(measurements, otherFiles: otherFiles, fileCount: scan.fileCount, questions: open, unreadable: scan.unreadable),
            measurements: measurements, otherFiles: otherFiles, unplacedFiles: unplaced.keys.sorted(),
            unreadable: scan.unreadable,
            inputCleanup: InboxAgentInputCleanup.plan(
                measurements: measurements, otherFiles: otherFiles, unplaced: unplaced, unreadable: scan.unreadable,
                measurementArchive: { planners[$0.id] ?? InboxAgentArchivePlanner(inputRoot: request.inputRoot, archiveRoot: nil, probe: scanner.probe) },
                otherArchive: otherArchive
            ),
            questions: open,
            unusedAnswers: questions.unusedAnswers(request.answers),
            notes: Self.notes(measurements: measurements, otherFiles: otherFiles, unreadable: scan.unreadable)
                + (router.usesSeveralFolders(measurements: measurements) && !otherFiles.isEmpty
                    ? ["The measurements go to several archive folders, so the files that belong to no single measurement are not archived and stay in the input folder."] : [])
        )
        preview.planDigest = Self.digest(of: preview)
        return preview
    }

    /// The summary of where the run archives: the command line's folder decides alone; with the settings' folders it is
    /// "given" when any measurement has one.
    static func summaryState(measurements: [InboxAgentPreview.Measurement], explicit: Bool, other: InboxAgentArchivePlanner) -> String {
        if explicit { return other.state }
        let placed = measurements.filter { !["noArchiveRoot", "discard"].contains($0.personalArchive.plan) }
        if placed.isEmpty { return "notGiven" }
        if placed.contains(where: { !["blocked", "inputIsArchive"].contains($0.personalArchive.plan) }) { return "given" }
        return placed.allSatisfy { $0.personalArchive.plan == "inputIsArchive" } ? "inputIsArchive" : "given"
    }

    /// The Inbox's own reading of one file, as the Inbox page builds it when the file is dropped in.
    func pendingImport(for url: URL) -> SpinLabDomain.PendingImport? {
        let imported = ImportedMeasurementFile(fileName: url.lastPathComponent, sourceFileURL: url, originalFileURL: url)
        return importPipeline.importFiles([imported]).first
    }

    func sampleList(libraryRoot: URL?, query: String?) -> InboxAgentSampleList {
        let samples = loadLibrary(libraryRoot).samples
        let needle = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let rows = samples.compactMap { sample -> InboxAgentSampleList.Sample? in
            guard let uid = sample.sampleUID else { return nil }
            let row = InboxAgentSampleList.Sample(sampleUID: uid, name: sample.displayName, batch: sample.batchId, substrate: sample.substrateDisplay)
            guard !needle.isEmpty else { return row }
            let haystack = [sample.displayName, sample.id, sample.batchId, uid].joined(separator: " ").lowercased()
            return haystack.contains(needle) ? row : nil
        }
        return InboxAgentSampleList(samples: rows.sorted { ($0.batch, $0.name) < ($1.batch, $1.name) })
    }

    // MARK: - Library

    struct LoadedLibrary {
        var root: URL?
        var state: String
        var detail: String?
        var samples: [LibrarySample]
        var libraryID: String? = nil

        func sample(id: String) -> LibrarySample? { samples.first { $0.id == id } }
        func sample(uid: String) -> LibrarySample? { samples.first { $0.sampleUID == uid } }
    }

    func loadLibrary(_ root: URL?) -> LoadedLibrary {
        guard let root else { return LoadedLibrary(root: nil, state: "notConfigured", detail: "No Library was given.", samples: []) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return LoadedLibrary(root: root, state: "unreadable", detail: "The Library folder does not exist.", samples: [])
        }
        let scan = libraryStore.scanIndexFromFilesystem(rootURL: root)
        let samples = scan.index.samples.filter { !$0.isTrashed }
        let detail = scan.issues.isEmpty ? nil : "\(scan.issues.count) problem(s) while reading the Library index."
        return LoadedLibrary(root: root, state: "ready", detail: detail, samples: samples, libraryID: try? LibraryIdentityService.readLibraryId(rootURL: root))
    }

    private func libraryPlan(
        for measurement: InboxAgentPreview.Measurement, input: InboxAgentPreview.FileEntry, url: URL, library: LoadedLibrary
    ) -> InboxAgentPreview.LibraryPlan {
        guard let root = library.root, library.state == "ready" else { return .init(plan: "notChecked", detail: "No Library to check against.") }
        guard let uid = measurement.sample.sampleUID else { return .init(plan: "notChecked", detail: "The sample is not settled yet.") }
        guard input.state == "local" else { return .init(plan: "notChecked", detail: "The file is not on this Mac yet.") }
        let service = LibraryAssetService(libraryStore: libraryStore)
        switch V2DuplicateSourceCheck.evaluate(fileURL: url, sampleUIDs: [uid], rootURL: root, service: service)[uid] {
        case .noDuplicate?:
            return .init(plan: "newSource", detail: nil)
        case let .duplicate(sources, standardized)?:
            let detail = "Already stored as \(sources.count) Source(s) of this sample" + (standardized ? ", with a standardized Dataset." : ", not standardized yet.")
            return .init(plan: "reuseExistingSource", detail: detail, sourceIDs: sources.map(\.id).sorted(), standardized: standardized)
        case let .unknown(reason)?:
            return .init(plan: "unknown", detail: "Could not check for an existing copy: \(reason)")
        case nil:
            return .init(plan: "unknown", detail: "Could not check for an existing copy.")
        }
    }

    // MARK: - Values and their sources

    private func workflowValue(draft: PendingImportConfirmationDraft, hints: SpinLabDomain.ParsedFilenameHints) -> InboxAgentPreview.Value {
        let id = draft.workflowID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return .init(value: nil, source: "none", rule: nil) }
        if let rule = hints.hintSources["workflowID"] { return .init(value: id, source: "rule", rule: rule) }
        return .init(value: id, source: "default", rule: nil)
    }

    private func sampleTarget(
        draft: PendingImportConfirmationDraft, hints: SpinLabDomain.ParsedFilenameHints,
        lookup: SampleRegistryLookupResult?, snapshot: SpinLabDomain.PendingRoutingSnapshot, library: LoadedLibrary,
        routing: InboxRoutingState
    ) -> InboxAgentPreview.SampleTarget {
        let name = draft.sampleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let batch = draft.batchName.trimmingCharacters(in: .whitespacesAndNewlines)
        let source: String
        var rule: String?
        if let ref = hints.hintSources["sampleID"] {
            source = "rule"
            rule = ref
        } else if !name.isEmpty, hints.folderDerivedSampleKeys.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            source = "folder"
        } else if lookup != nil, !name.isEmpty {
            source = "registry"
        } else {
            source = name.isEmpty ? "none" : "default"
        }
        var target = InboxAgentPreview.SampleTarget(
            name: name.isEmpty ? nil : name, batch: batch.isEmpty ? nil : batch, source: source, rule: rule,
            match: "unknown", sampleUID: nil, libraryDisplayName: nil
        )
        guard library.state == "ready" else {
            target.match = "noLibrary"
            return target
        }
        let matched = Set(snapshot.scopes.compactMap(\.matchedDrawer))
        if matched.count == 1, let drawer = matched.first, let sample = library.sample(id: drawer), let uid = sample.sampleUID {
            target.match = "matched"
            target.sampleUID = uid
            target.libraryDisplayName = sample.displayName
        } else if matched.count > 1 {
            target.match = "ambiguous"
        } else {
            // The Inbox match answers only when exactly one sample fits; several fitting is not "not in the Library".
            let keys = Set(snapshot.scopes.compactMap(\.sampleId))
            let fitting = Set(keys.flatMap { routing.matchingLibraryDrawers(sampleInput: $0) })
                .compactMap { library.sample(id: $0)?.sampleUID }.sorted()
            if fitting.count > 1 {
                target.match = "severalInLibrary"
                target.candidateSampleUIDs = fitting
            } else {
                target.match = name.isEmpty ? "unknown" : "notInLibrary"
            }
        }
        return target
    }

    private func conditionValues(draft: PendingImportConfirmationDraft, hints: SpinLabDomain.ParsedFilenameHints) -> [String: InboxAgentPreview.Value] {
        var values: [String: InboxAgentPreview.Value] = [:]
        for (key, raw) in draft.conditionValues {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            if let rule = hints.hintSources["condition.\(key)"] {
                values[key] = .init(value: value, source: "rule", rule: rule)
            } else if hints.typedConditions[key] != nil || hints.conditionValues[key] != nil {
                values[key] = .init(value: value, source: "rule", rule: nil)
            } else {
                values[key] = .init(value: value, source: "registry", rule: nil)
            }
        }
        return values
    }

    // MARK: - Files

    private func hashedEntry(_ file: InboxAgentMeasurementScanner.ScannedFile) -> InboxAgentPreview.FileEntry {
        var entry = InboxAgentPreview.FileEntry(path: file.relativePath, role: file.role, bytes: file.bytes, state: file.state.rawValue, sha256: nil, discard: file.discard)
        guard file.state == .local else { return entry }
        do {
            entry.sha256 = AssetHashing.sha256Hex(try Data(contentsOf: file.url, options: .mappedIfSafe))
        } catch {
            entry.state = InboxAgentFileProbe.State.unreadable.rawValue
        }
        return entry
    }

    static func measurementID(for relativePath: String) -> String {
        "m-" + String(AssetHashing.sha256Hex(Data(relativePath.utf8)).prefix(12))
    }
}

extension InboxAgentPreview.Measurement {
    /// A throwaway target for questions that belong to no measurement.
    static var placeholder: Self {
        .init(
            id: "", folder: "", analysisInput: "", files: [], workflow: .init(value: nil, source: "none", rule: nil),
            sample: .init(name: nil, batch: nil, source: "none", rule: nil, match: "unknown", sampleUID: nil, libraryDisplayName: nil),
            measurementName: "", conditions: [:], routeStatus: "", warnings: [], library: .init(plan: "notChecked", detail: nil),
            personalArchive: .init(plan: "noArchiveRoot", destination: nil, detail: nil), questionIDs: [], status: ""
        )
    }
}
