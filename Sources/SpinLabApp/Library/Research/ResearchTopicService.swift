import CryptoKit
import Foundation
import SpinLabCore

/// Saves, lists and reads Research Topics (#666). `save` validates the whole draft against the Library first and writes
/// nothing when anything is wrong; an update that is stored is never changed; the same content saved again returns the
/// stored update. The evidence numbers SpinLab can compute are filled in here, before anything is written, by the `filling` the
/// caller passes (`ResearchEvidenceFilling`). It never writes a Note, Result, Source, Dataset or Plot.
struct ResearchTopicService {
    let rootURL: URL
    let assets: LibraryAssetService
    var lease: LibraryWriteLease = .shared
    var writer: String = "command"
    var now: () -> Date = { Date() }
    var faultHook: ((ResearchStoreFaultPoint) throws -> Void)?
    var fileManager: FileManager = .default
    /// Where the key of the figure seal is kept; nil is SpinLab's own data folder (`ResearchFigureSeal.defaultKeyURL`).
    var sealKeyURL: URL?

    var figureSealKeyURL: URL { sealKeyURL ?? ResearchFigureSeal.defaultKeyURL(fileManager: fileManager) }

    var store: ResearchTopicStore { ResearchTopicStore(rootURL: rootURL, fileManager: fileManager, faultHook: faultHook) }

    /// nil when the Library can hold topics; otherwise why not.
    func layoutRefusal() -> String? {
        switch LibraryLayoutRouter.resolve(rootURL: rootURL, fileManager: fileManager) {
        case .v2: return nil
        case .uninitialized: return "There is no SpinLab Library at this folder."
        case let .invalid(error): return error.localizedDescription
        }
    }

    // MARK: list / show

    func list() throws -> ResearchTopicList { try store.list() }

    /// Where a stored update and its figures are, for showing them.
    func updateFolder(topicID: String, updateID: String) -> URL { store.updateURL(topicID: topicID, updateID: updateID) }

    func show(topicID: String) throws -> ResearchTopicShow? {
        guard fileManager.fileExists(atPath: store.topicURL(topicID).path) else { return nil }
        let (topic, updates) = try store.load(topicID)
        return ResearchTopicShow(topic: topic, updates: updates, datasets: try datasetStatuses(of: updates), screenings: try screeningStatuses(of: updates))
    }

    /// Whether each Dataset an update used is still at that revision. A Dataset that cannot be found, or whose Sample is
    /// in the Trash or gone, is `missing`; nothing is repaired or hidden.
    func datasetStatuses(of updates: [ResearchUpdate]) throws -> [ResearchDatasetStatus] {
        var current: [String: Int?] = [:]
        var rows: [ResearchDatasetStatus] = []
        for update in updates {
            let used = update.evidence.map { ($0.id, $0.datasets) } + (update.toolResults ?? []).map { ($0.id, $0.datasets ?? []) }
            for (owner, datasets) in used {
                for dataset in datasets {
                    if current[dataset.id] == nil {
                        current[dataset.id] = .some(try assets.listMeasurementCatalog(
                            query: .init(datasetID: dataset.id), includeSourceOnly: false, rootURL: rootURL
                        ).datasets.first?.revision)
                    }
                    let now = current[dataset.id] ?? nil
                    rows.append(.init(
                        state: now == nil ? "missing" : now == dataset.revision ? "current" : "revised",
                        updateID: update.id, evidenceID: owner, datasetID: dataset.id,
                        usedRevision: dataset.revision, currentRevision: now
                    ))
                }
            }
        }
        return rows
    }

    /// Figures of stored updates that no longer are what SpinLab drew: the picture or its data differs from the recorded hash, or
    /// the description from its seal. A figure without an origin is not one SpinLab drew and is a problem too. Publishing refuses on any.
    func figureProblems(of updates: [ResearchUpdate]) throws -> [String] {
        let key = try ResearchFigureSeal.key(at: figureSealKeyURL, create: false, fileManager: fileManager)
        var problems: [String] = []
        for update in updates {
            let folder = store.updateURL(topicID: update.topicID, updateID: update.id)
            for figure in update.figures {
                guard figure.origin != nil else {
                    problems.append("Update \(update.id): figure \(figure.id) was not drawn by SpinLab (it has no origin), so it is not published.")
                    continue
                }
                let image: Data, data: Data
                do {
                    image = try Data(contentsOf: folder.appending(path: figure.image))
                    data = try Data(contentsOf: folder.appending(path: figure.data))
                } catch {
                    problems.append("Update \(update.id): figure \(figure.id) cannot be read (\(error.localizedDescription)).")
                    continue
                }
                if let problem = ResearchFigureSeal.problem(for: figure, image: image, data: data, key: key, requireSeal: false) {
                    problems.append("Update \(update.id): \(problem)")
                }
            }
        }
        return problems
    }

    // MARK: save

    /// With a `screening` the topic gets two updates, the approved result and then the draft: both or neither.
    func save(
        draft: ResearchDraft, figuresFolder: URL?, screening: ResearchScreeningSave? = nil, keepLocal: Bool? = nil, filling: any ResearchEvidenceFilling
    ) throws -> ResearchSaveResult {
        if let reason = layoutRefusal() { return .init(state: "refused", problems: [reason]) }
        guard lease.holdsWritableLease(for: rootURL) else {
            var reason = "The Library is open in another SpinLab or cannot be opened for writing"
            if case let .readOnly(why) = lease.state { reason = why }
            return .init(state: "readOnly", problems: ["\(reason). Nothing was written. Close SpinLab, or open another Library in it, then run again."])
        }

        var problems: [String] = []
        var notes: [String] = []
        let prepared = try prepareFigures(figuresFolder, problems: &problems)
        var existing: (topic: ResearchTopic, updates: [ResearchUpdate])?
        var sameQuestion: (topic: ResearchTopic, updates: [ResearchUpdate])?
        if let id = draft.topic.id {
            guard fileManager.fileExists(atPath: store.topicURL(id).path) else {
                return .init(state: "refused", problems: ["Topic \(id) does not exist."])
            }
            if (draft.topic.title ?? "").isEmpty == false || (draft.topic.question ?? "").isEmpty == false {
                problems.append("topic.id adds to an existing topic; do not also give topic.title or topic.question.")
            }
            let recovered = try store.recover(topicID: id)
            notes += recovered.foreign.map { Self.foreignNote($0, topicID: id) }
            notes += recovered.relisted.map { "Note: records/research/\(id)/updates/\($0) was complete but not listed (an earlier save was interrupted); it is listed now." }
            notes += recovered.unchained.map { "Note: records/research/\(id)/updates/\($0) is a complete update that does not follow this topic's updates; it was left alone and is not shown." }
            existing = try store.load(id)
        } else if (draft.topic.title ?? "").trimmed.isEmpty || (draft.topic.question ?? "").trimmed.isEmpty {
            problems.append("A new topic needs topic.title and topic.question; to add to a topic give topic.id.")
        } else {
            sameQuestion = try topic(withQuestion: draft.topic.question ?? "")
        }

        problems += Self.claimedComputation(draft)
        let validation = try validate(draft: draft, set: prepared?.set, earlier: existing?.updates ?? [])
        problems += validation.problems
        // Where the same content may already be: the topic named, or the one with this question and title.
        let sameTopic = sameQuestion.flatMap { (draft.topic.title ?? "").trimmed == $0.topic.title.trimmed ? $0 : nil }
        let known = existing ?? sameTopic
        let effectiveLocalOnly = (draft.localOnly == true) || (keepLocal == true)
        /// Called only once the draft itself is known to be in order, so a refused draft leaves no screening behind.
        func saveScreening() throws -> ResearchSaveResult? {
            try screening.map { try save(draft: $0.draft, figuresFolder: $0.figuresFolder, keepLocal: effectiveLocalOnly, filling: filling) }
        }
        func alreadyStored(_ stored: ResearchUpdate) throws -> ResearchSaveResult {
            let first = try saveScreening()
            if var first, first.state != "alreadyStored" {
                if first.state == "saved" {
                    first.screeningUpdateID = first.updateID
                    first.problems.append("Note: the draft was stored before as \(stored.id); only the screening result is new.")
                }
                return first
            }
            return .init(state: "alreadyStored", topicID: stored.topicID, updateID: stored.id, screeningUpdateID: first?.updateID, writer: writer, problems: notes)
        }
        // Same content, saved again, is the stored update; but only a draft that is itself valid gets that answer. The draft as
        // it was handed in comes first, before anything is computed: an update from before SpinLab filled the numbers is found so.
        // An update SpinLab filled is not: its numbers are computed again, so a change of data or calculation is noticed.
        if problems.isEmpty, let prepared, let known {
            let asHandedIn = Set(try Self.digestsAsHandedIn(draft: draft, prepared: prepared))
            if let stored = known.updates.first(where: { asHandedIn.contains($0.contentDigest) && $0.evidence.allSatisfy { $0.computed == nil } && $0.toolResults?.isEmpty != false }) { return try alreadyStored(stored) }
        }
        let filled = draft.schema == ResearchContract.draftSchema
            ? try fill(draft, with: filling, skipping: validation.unusableDatasets) : (draft: draft, problems: [])
        problems += filled.problems
        let toolIDs = draft.toolResults ?? []
        let toolResults = toolIDs.isEmpty ? (results: [], problems: []) : try filling.toolResults(toolIDs, rootURL: rootURL, assets: assets)
        problems += toolResults.problems
        let digest = try prepared.map { try Self.digest(draft: filled.draft, prepared: $0) }
        if problems.isEmpty, let prepared, let known {
            if let stored = known.updates.first(where: { $0.contentDigest == digest }) { return try alreadyStored(stored) }
            if let latest = known.updates.last {
                switch Self.repeated(filled.draft, set: prepared.set, of: latest) {
                case .no: break
                case .unchanged: return try alreadyStored(latest)
                case let .otherNumbers(lines): problems += Self.staleProblems(lines, latest: latest)
                }
            }
        }
        if let found = sameQuestion {
            problems.append("A topic with this question already exists: \(found.topic.id) (\"\(found.topic.title)\"). Add the update to it with topic.id, or ask before starting a second topic.")
        }
        if screening != nil, existing == nil { problems.append("A screening result belongs to an existing topic; give topic.id.") }
        guard problems.isEmpty, let prepared, let digest else {
            return .init(state: "refused", topicID: draft.topic.id, problems: problems + notes)
        }
        var previousUpdateID = existing?.updates.last?.id
        let first = try saveScreening()
        if let first {
            guard ["saved", "alreadyStored"].contains(first.state), let id = first.topicID else { return first }
            previousUpdateID = try store.load(id).updates.last?.id
        }

        let updateID = Self.newID("upd")
        // A screening result and added tool results take the synthesis over as it stands; they judge nothing.
        let judges = draft.screening == nil && !draft.onlyAddsResults
        // Of the topic as it is now: an update stored since the draft was made is not undone.
        let synthesis = draft.onlyAddsResults ? existing?.updates.last?.synthesis ?? draft.synthesis : draft.synthesis
        let topicID = existing?.topic.id ?? Self.newID("top")
        let stamp = ISO8601DateFormatter().string(from: now())
        let update = ResearchUpdate(
            id: updateID, topicID: topicID, previousUpdateID: previousUpdateID, createdAt: stamp,
            contentDigest: digest,
            kind: draft.kind, title: draft.title, summary: draft.summary, author: draft.author, appVersion: AppVersion.current,
            claims: draft.claims.map { Self.resolving($0, to: updateID) },
            synthesis: judges
                ? ResearchCarryOver.marking(Self.resolving(draft.synthesis, to: updateID), claims: draft.claims, before: existing?.updates.last?.synthesis, own: updateID)
                : Self.resolving(synthesis, to: updateID),
            evidence: filled.draft.evidence, samples: samples(validation.samples, of: toolResults.results), inputs: prepared.set.inputs,
            figures: prepared.set.figures, coverage: prepared.set.coverage,
            localOnly: effectiveLocalOnly ? true : nil, planRevision: draft.planRevision,
            screening: draft.screening, toolResults: toolResults.results.isEmpty ? nil : toolResults.results
        )
        var topic: ResearchTopic?
        if existing == nil {
            topic = ResearchTopic(
                id: topicID, title: draft.topic.title ?? "", question: draft.topic.question ?? "", createdAt: stamp, updateIDs: [updateID]
            )
        }
        ResearchAssetLock.lock()
        defer { ResearchAssetLock.unlock() }
        let written = try store.commit(update: update, newTopic: topic, files: prepared.files)
        return .init(
            state: "saved", topicID: topicID, updateID: updateID, screeningUpdateID: first?.updateID, topicCreated: topic != nil,
            writer: writer, written: (first?.written ?? []) + written, problems: notes,
            carriedOver: judges ? ResearchCarryOver.markedItems(update.synthesis) : nil,
            leftOut: judges ? ResearchCarryOver.leftOut(update.synthesis, claims: update.claims, before: existing?.updates.last?.synthesis) : nil
        )
    }

    // MARK: pieces

    func topic(withQuestion question: String) throws -> (topic: ResearchTopic, updates: [ResearchUpdate])? {
        for id in try store.topicIDs() {
            let loaded = try store.load(id)
            if loaded.topic.question.trimmed == question.trimmed { return loaded }
        }
        return nil
    }

    /// The Samples of the draft with those only a tool result names.
    private func samples(_ named: [ResearchSample], of results: [ResearchToolResult]) -> [ResearchSample] {
        let missing = Set(results.flatMap { $0.sampleUIDs ?? [$0.sampleUID] }).subtracting(named.map(\.uid)).sorted()
        return named + missing.compactMap { uid in assets.activeSample(uid, rootURL: rootURL).map { ResearchSample($0, uid: uid) } }
    }

    static func foreignNote(_ name: String, topicID: String) -> String {
        "Note: records/research/\(topicID)/updates/\(name) is not an update folder; it was left alone."
    }

    /// The figure set with its files read once: paths inside the update become `figures/<id>.png|json`.
    struct PreparedFigures {
        var set: ResearchFigureSet
        var files: [String: Data]
    }

    private func prepareFigures(_ folder: URL?, problems: inout [String]) throws -> PreparedFigures? {
        guard let folder else { return PreparedFigures(set: ResearchFigureSet(), files: [:]) }
        let manifest = folder.appending(path: "figures.json")
        guard fileManager.fileExists(atPath: manifest.path) else {
            problems.append("The figures folder has no figures.json.")
            return nil
        }
        var set: ResearchFigureSet
        do {
            set = try JSONDecoder().decode(ResearchFigureSet.self, from: Data(contentsOf: manifest))
        } catch {
            problems.append("figures.json cannot be read: \(error.localizedDescription)")
            return nil
        }
        guard set.schema == ResearchContract.figureSetSchema else {
            problems.append("figures.json is not a \(ResearchContract.figureSetSchema) file.")
            return nil
        }
        var files: [String: Data] = [:]
        var failed = false
        let sealKey = try ResearchFigureSeal.key(at: figureSealKeyURL, create: false, fileManager: fileManager)
        for index in set.figures.indices {
            let figure = set.figures[index]
            guard figure.id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else {
                problems.append("Figure id \(figure.id) may use only letters, digits, _ and -.")
                failed = true
                continue
            }
            var bytes: [Data] = []
            for name in [figure.image, figure.data] {
                let url = folder.appending(path: name)
                guard ResearchTopicStore.isInside(url, of: folder) else {
                    problems.append("Figure \(figure.id): file \(name) is outside the figures folder.")
                    failed = true
                    continue
                }
                do { bytes.append(try Data(contentsOf: url)) } catch {
                    problems.append("Figure \(figure.id): file \(name) cannot be read (\(error.localizedDescription)).")
                    failed = true
                }
            }
            guard bytes.count == 2 else { continue }
            if !bytes[0].starts(with: [0x89, 0x50, 0x4E, 0x47]) {
                problems.append("Figure \(figure.id): \(figure.image) is not a PNG image.")
                failed = true
            }
            do { _ = try JSONSerialization.jsonObject(with: bytes[1]) } catch {
                problems.append("Figure \(figure.id): \(figure.data) is not valid JSON.")
                failed = true
            }
            // Only SpinLab's own figures are standard figures: the seal ties the picture, its data and its description together.
            if let problem = ResearchFigureSeal.problem(for: figure, image: bytes[0], data: bytes[1], key: sealKey, requireSeal: true) {
                problems.append(problem)
                failed = true
            }
            set.figures[index].image = "figures/\(figure.id).png"
            set.figures[index].data = "figures/\(figure.id).json"
            files[set.figures[index].image] = bytes[0]
            files[set.figures[index].data] = bytes[1]
        }
        return failed ? nil : PreparedFigures(set: set, files: files)
    }

    static func newID(_ prefix: String) -> String {
        "\(prefix)_" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16)
    }

    static func resolving(_ claim: ResearchClaim, to updateID: String) -> ResearchClaim {
        var claim = claim
        claim.against = claim.against.map { .init(updateID: $0.updateID ?? updateID, claimID: $0.claimID) }
        return claim
    }

    static func resolving(_ synthesis: ResearchSynthesis, to updateID: String) -> ResearchSynthesis {
        func fix(_ refs: [ResearchClaimRef]) -> [ResearchClaimRef] { refs.map { .init(updateID: $0.updateID ?? updateID, claimID: $0.claimID, note: $0.note) } }
        return .init(
            known: fix(synthesis.known), uncertain: fix(synthesis.uncertain),
            conflicts: synthesis.conflicts.map { .init(text: $0.text, claims: fix($0.claims)) }, next: synthesis.next
        )
    }

    /// SHA-256 over the draft's content (not the topic target, time, IDs or version, nor how SpinLab computed a number or marked what was carried over) and the
    /// figure set with its file bytes.
    static func digest(draft: ResearchDraft, prepared: PreparedFigures) throws -> String {
        var body = draft
        for index in body.evidence.indices { body.evidence[index].computed = nil }
        body.topic = .init(id: nil, title: nil, question: nil)
        body.synthesis = ResearchCarryOver.unmarked(body.synthesis)
        let encoder = ResearchTopicStore.makeEncoder()
        var hasher = SHA256()
        hasher.update(data: try encoder.encode(body))
        hasher.update(data: try encoder.encode(prepared.set))
        for name in prepared.files.keys.sorted() {
            hasher.update(data: Data(name.utf8))
            hasher.update(data: Data(SHA256.hash(data: prepared.files[name]!)))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// The lock a save holds while it writes, shared with backup (a snapshot never sees a half-written update).
enum ResearchAssetLock {
    static func lock() { LibraryAssetService.commitLock.lock() }
    static func unlock() { LibraryAssetService.commitLock.unlock() }
}
