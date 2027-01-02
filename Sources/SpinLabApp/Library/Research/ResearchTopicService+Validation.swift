import Foundation

extension ResearchTopicService {
    struct Validation {
        var problems: [String] = []
        var samples: [ResearchSample] = []
        /// Datasets the Library facts already spoke against (gone, or of another Sample): nothing is computed from them.
        var unusableDatasets: Set<String> = []
    }

    /// What is wrong with a draft as far as it shows without a figure and a calculation, so that a submission is refused before
    /// both. The save checks everything again.
    func earlyProblems(of draft: ResearchDraft) throws -> [String] {
        var draft = draft
        for index in draft.evidence.indices { draft.evidence[index].figures = [] }
        var earlier: [ResearchUpdate] = []
        if let id = draft.topic.id {
            guard let topic = try show(topicID: id) else { return ["Topic \(id) does not exist."] }
            earlier = topic.updates
        }
        return Self.claimedComputation(draft) + (try validate(draft: draft, set: nil, earlier: earlier)).problems
    }

    /// Everything a save must check before it writes: schema-level rules, every reference, and the Library facts behind
    /// the evidence (each Dataset exists, belongs to the stated Sample, and is at the stated revision).
    func validate(draft: ResearchDraft, set: ResearchFigureSet?, earlier: [ResearchUpdate]) throws -> Validation {
        var out = Validation()
        func problem(_ text: String) { out.problems.append(text) }
        func duplicates(_ ids: [String]) -> [String] { Dictionary(grouping: ids, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted() }

        guard draft.schema == ResearchContract.draftSchema else {
            problem("The draft is not a \(ResearchContract.draftSchema) file.")
            return out
        }
        if let revision = draft.planRevision {
            let plan = try ResearchPlanStore(rootURL: rootURL).read(revision: revision)
            if revision <= 0 || plan.revision != revision { problem("Unknown Research Plan revision.") }
        }
        if draft.title.trimmingCharacters(in: .whitespaces).isEmpty { problem("title is empty.") }
        if draft.summary.trimmingCharacters(in: .whitespaces).isEmpty { problem("summary is empty.") }
        if draft.author.name.trimmingCharacters(in: .whitespaces).isEmpty { problem("author.name is empty.") }

        if let screening = draft.screening {
            out.problems += Self.screeningProblems(screening, draft: draft, set: set)
        } else if draft.onlyAddsResults {
            if earlier.isEmpty { problem("Results of analysis tools are added to an existing topic. A new topic starts with a judgement: write a draft.") }
        } else if draft.claims.isEmpty {
            problem("An update needs at least one claim. If nothing can be decided yet, state that as an uncertain claim with its limit in limits.")
        }
        let synthesis = draft.synthesis
        if !draft.claims.isEmpty, synthesis.known.isEmpty, synthesis.uncertain.isEmpty, synthesis.conflicts.isEmpty {
            problem("synthesis is empty although the update has claims; place each claim in synthesis.known, synthesis.uncertain or synthesis.conflicts.")
        }
        let claimIDs = Set(draft.claims.map(\.id))
        let evidenceIDs = Set(draft.evidence.map(\.id) + (draft.toolResults ?? []))
        let figureIDs = Set((set?.figures ?? []).map(\.id))
        for id in duplicates(draft.claims.map(\.id)) { problem("Claim id \(id) is used more than once.") }
        for id in duplicates(draft.evidence.map(\.id)) { problem("Evidence id \(id) is used more than once.") }
        for id in duplicates((set?.figures ?? []).map(\.id)) { problem("Figure id \(id) is used more than once.") }

        func resolves(_ ref: ResearchClaimRef) -> Bool {
            guard let updateID = ref.updateID else { return claimIDs.contains(ref.claimID) }
            return earlier.first { $0.id == updateID }?.claims.contains { $0.id == ref.claimID } == true
        }
        for claim in draft.claims {
            if claim.text.trimmingCharacters(in: .whitespaces).isEmpty { problem("Claim \(claim.id) has no text.") }
            for id in claim.evidence where !evidenceIDs.contains(id) { problem("Claim \(claim.id) cites evidence \(id), which is not in evidence.") }
            for id in claim.counterEvidence where !evidenceIDs.contains(id) {
                problem("Claim \(claim.id) cites counter-evidence \(id), which is not in evidence.")
            }
            switch claim.state {
            case .supported, .conflicting:
                if claim.evidence.isEmpty { problem("Claim \(claim.id) is \(claim.state.rawValue) but cites no evidence.") }
            case .uncertain, .withdrawn:
                if claim.evidence.isEmpty && claim.limits.isEmpty { problem("Claim \(claim.id) is \(claim.state.rawValue) with no evidence, so it must state its limit in limits.") }
            }
            if claim.change != .new && claim.against.isEmpty { problem("Claim \(claim.id) says it \(claim.change.rawValue) earlier claims but names none in against.") }
            for ref in claim.against {
                guard let updateID = ref.updateID, earlier.contains(where: { $0.id == updateID }) else {
                    problem("Claim \(claim.id) is against \(ref.updateID ?? "this update"), which is not an earlier update of this topic.")
                    continue
                }
                if !resolves(ref) { problem("Claim \(claim.id) is against \(updateID)/\(ref.claimID), which does not exist.") }
            }
        }
        for (name, refs) in [("known", draft.synthesis.known), ("uncertain", draft.synthesis.uncertain)] + [("conflicts", draft.synthesis.conflicts.flatMap(\.claims))] {
            for ref in refs where !resolves(ref) { problem("synthesis.\(name) names claim \(ref.updateID ?? "this update")/\(ref.claimID), which does not exist.") }
        }

        var datasetsToCheck: [(owner: String, sampleUID: String?, ref: ResearchDatasetRef)] = []
        for evidence in draft.evidence {
            if evidence.datasets.isEmpty { problem("Evidence \(evidence.id) names no Dataset.") }
            for ref in evidence.datasets { datasetsToCheck.append(("Evidence \(evidence.id)", evidence.sampleUID, ref)) }
            for id in evidence.figures where !figureIDs.contains(id) { problem("Evidence \(evidence.id) names figure \(id), which is not in the figure set.") }
        }
        for figure in set?.figures ?? [] {
            for ref in figure.datasets where ref.revision == nil { problem("Figure \(figure.id): Dataset \(ref.id) has no revision.") }
            for ref in figure.datasets { datasetsToCheck.append(("Figure \(figure.id)", figure.sampleUID, ref)) }
        }
        for coverage in set?.coverage ?? [] {
            for id in coverage.figures where !figureIDs.contains(id) {
                problem("Coverage of \(coverage.sampleUID) names figure \(id), which is not in the figure set.")
            }
            if coverage.state == .drawn && coverage.figures.isEmpty { problem("Coverage of \(coverage.sampleUID) says drawn but names no figure.") }
        }
        if let inputs = set?.inputs {
            let counts = Dictionary(grouping: inputs.items, by: \.status).mapValues(\.count)
            if inputs.selected != inputs.analyzed + inputs.excluded + inputs.failed {
                problem("inputs: selected is not analyzed + excluded + failed.")
            }
            if !inputs.items.isEmpty,
               (counts[.analyzed] ?? 0, counts[.excluded] ?? 0, counts[.failed] ?? 0) != (inputs.analyzed, inputs.excluded, inputs.failed) {
                problem("inputs: the item list does not match the counts.")
            }
        }

        // Library facts: one catalog lookup per Dataset.
        var checked: [String: MeasurementCatalogEntry?] = [:]
        for item in datasetsToCheck {
            if checked[item.ref.id] == nil {
                checked[item.ref.id] = .some(try assets.listMeasurementCatalog(
                    query: .init(datasetID: item.ref.id), includeSourceOnly: false, rootURL: rootURL
                ).datasets.first)
            }
            guard let entry = checked[item.ref.id] ?? nil else {
                problem("\(item.owner): Dataset \(item.ref.id) does not exist in this Library (or its Sample is in the Trash).")
                out.unusableDatasets.insert(item.ref.id)
                continue
            }
            if let uid = item.sampleUID, entry.sampleUID != uid {
                out.unusableDatasets.insert(item.ref.id)
                problem("\(item.owner): Dataset \(item.ref.id) belongs to Sample \(entry.sampleUID), not \(uid).")
            }
            // A revision left out is not wrong yet: the save writes it when SpinLab computes the number, and refuses otherwise.
            if let revision = item.ref.revision, entry.revision != revision {
                problem("\(item.owner): Dataset \(item.ref.id) is at revision \(entry.revision), not \(revision).")
            }
        }

        var uids: [String] = draft.evidence.map(\.sampleUID)
        uids += (set?.figures ?? []).compactMap(\.sampleUID)
        uids += (set?.coverage ?? []).map(\.sampleUID)
        uids += (set?.inputs.items ?? []).compactMap(\.sampleUID)
        for uid in Set(uids).sorted() {
            guard let sample = assets.activeSample(uid, rootURL: rootURL) else {
                problem("Sample \(uid) does not exist in this Library (or it is in the Trash).")
                continue
            }
            out.samples.append(ResearchSample(sample, uid: uid))
        }
        return out
    }
}
