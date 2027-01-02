import Foundation

/// The evidence numbers of a save (#692): filled by SpinLab before anything is written, and never put under a judgement that was
/// written for other numbers.
extension ResearchTopicService {
    /// Only SpinLab says that SpinLab computed a number.
    static func claimedComputation(_ draft: ResearchDraft) -> [String] {
        draft.evidence.filter { $0.computed != nil }.map {
            "Evidence \($0.id) carries `computed`, which only SpinLab writes; leave it out, and leave value, unit and conditions out as well: SpinLab fills them."
        }
    }

    /// The draft with every number SpinLab can compute filled in, and what stands against it. An item that names a Dataset the
    /// validation already spoke against is left alone, so one mistake is reported once.
    func fill(
        _ draft: ResearchDraft, with filling: any ResearchEvidenceFilling, skipping unusable: Set<String>
    ) throws -> (draft: ResearchDraft, problems: [String]) {
        var draft = draft
        var problems: [String] = []
        let usable = draft.evidence.indices.filter { index in
            let datasets = draft.evidence[index].datasets
            return !datasets.isEmpty && !datasets.contains { unusable.contains($0.id) }
        }
        let outcomes = try filling.outcomes(for: usable.map { draft.evidence[$0] }, rootURL: rootURL, assets: assets)
        guard outcomes.count == usable.count else {
            return (draft, ["SpinLab could not compute the evidence numbers (\(outcomes.count) answers for \(usable.count) items)."])
        }
        for (index, outcome) in zip(usable, outcomes) {
            switch outcome {
            case let .filled(item): draft.evidence[index] = item
            case let .refused(reasons): problems += reasons.map { "Evidence \(draft.evidence[index].id): \($0)" }
            case .notComputable:
                draft.evidence[index].computed = nil
                for ref in draft.evidence[index].datasets where ref.revision == nil {
                    problems.append("Evidence \(draft.evidence[index].id): Dataset \(ref.id) has no revision. SpinLab does not compute this item, so write the revision it was read from.")
                }
            }
        }
        return (draft, problems)
    }

    /// The digests under which this very draft may have been stored before SpinLab filled the numbers. Figures attached to an item
    /// without device or temperature are left out in the second one: they were not attached then.
    static func digestsAsHandedIn(draft: ResearchDraft, prepared: PreparedFigures) throws -> [String] {
        var before = draft
        for index in before.evidence.indices where before.evidence[index].device == nil || before.evidence[index].temperatureK == nil {
            before.evidence[index].figures = []
        }
        let digests = [try digest(draft: draft, prepared: prepared)]
        return before == draft ? digests : digests + [try digest(draft: before, prepared: prepared)]
    }

    // MARK: The same judgement again

    enum Repetition: Equatable {
        /// Another text, another selection, or numbers the agent entered itself.
        case no
        /// The latest update again, figures included.
        case unchanged
        /// The latest update's text and selection, but SpinLab now gives other numbers: one line for each, old and new.
        case otherNumbers([String])
    }

    /// Whether a filled draft says what `stored` says about the same selection. Its text was written for the stored numbers, so
    /// when the data or the calculation moved on it may not be stored again under the new ones without a second look.
    static func repeated(_ draft: ResearchDraft, set: ResearchFigureSet, of stored: ResearchUpdate) -> Repetition {
        guard draft.title == stored.title, draft.summary == stored.summary, draft.screening == stored.screening,
              (draft.toolResults ?? []) == (stored.toolResults ?? []).map(\.id),
              draft.claims.map({ resolving($0, to: stored.id) }) == stored.claims,
              ResearchCarryOver.unmarked(resolving(draft.synthesis, to: stored.id)) == ResearchCarryOver.unmarked(stored.synthesis),
              draft.evidence.count == stored.evidence.count else { return .no }
        var lines: [String] = []
        for (new, old) in zip(draft.evidence, stored.evidence) {
            guard selection(new, filled: new.computed != nil) == selection(old, filled: new.computed != nil) else { return .no }
            lines += differences(new, old)
        }
        guard lines.isEmpty else { return .otherNumbers(lines) }
        let sameRest = draft.kind == stored.kind && draft.author == stored.author && (draft.localOnly != true || stored.localOnly == true)
            && draft.planRevision == stored.planRevision
            && set.figures == stored.figures && set.coverage == stored.coverage && set.inputs == stored.inputs
            && draft.evidence.map(\.figures) == stored.evidence.map(\.figures)
        return sameRest ? .unchanged : .no
    }

    /// Whether the topic holds this very draft as an update without figures: what the agent wrote and what it selected.
    func savedWithoutFigures(_ draft: ResearchDraft) throws -> Bool {
        let known = try draft.topic.id.map { try store.load($0) } ?? topic(withQuestion: draft.topic.question ?? "")
        func chosen(_ evidence: [ResearchEvidence]) -> [String] { evidence.map { "\($0.id) \($0.sampleUID)" } }
        return known?.updates.contains { stored in
            stored.figures.isEmpty && draft.title == stored.title && draft.summary == stored.summary
                && (draft.toolResults ?? []) == (stored.toolResults ?? []).map(\.id) && chosen(draft.evidence) == chosen(stored.evidence)
                && draft.claims.map { Self.resolving($0, to: stored.id) } == stored.claims
                && ResearchCarryOver.unmarked(Self.resolving(draft.synthesis, to: stored.id)) == ResearchCarryOver.unmarked(stored.synthesis)
        } ?? false
    }

    static func staleProblems(_ lines: [String], latest: ResearchUpdate) -> [String] {
        ["This draft repeats update \(latest.id) word for word, but its numbers are not the same any more. Read them again, say in the text what changed, and save that as a new update."] + lines
    }

    /// What the agent chose: the item without its figures and revisions and, when SpinLab fills it, without what SpinLab fills.
    private static func selection(_ item: ResearchEvidence, filled: Bool) -> ResearchEvidence {
        var item = item
        item.figures = []
        item.computed = nil
        item.datasets = item.datasets.map { .init(id: $0.id, revision: nil) }
        if filled {
            (item.value, item.unit, item.device) = (nil, nil, nil)
            (item.temperatureK, item.currentRmsA, item.frequencyHz) = (nil, nil, nil)
        }
        return item
    }

    private static func differences(_ new: ResearchEvidence, _ old: ResearchEvidence) -> [String] {
        var out: [String] = []
        func line(_ what: String, _ before: String, _ now: String) { out.append("Evidence \(new.id): \(what) was \(before), is \(now) now.") }
        for (now, before) in zip(new.datasets, old.datasets) where now.revision != before.revision {
            line("the revision of Dataset \(now.id)", before.revision.map(String.init) ?? "not recorded", now.revision.map(String.init) ?? "not recorded")
        }
        guard new.computed != nil else { return out }
        // An update from before SpinLab filled the numbers holds the conditions as the agent rounded them.
        let exact = old.computed != nil
        func number(_ what: String, _ now: Double?, _ before: Double?, unit: String, same: (Double, Double) -> Bool) {
            guard let before else { return }
            if let now, same(now, before) { return }
            line(what, "\(before) \(unit)", now.map { "\($0) \(unit)" } ?? "not recorded")
        }
        if new.value.flatMap({ a in old.value.map { ResearchEvidenceTolerance.sameValue(a, $0) } }) != true || new.unit != old.unit, old.value != nil {
            line(new.quantity ?? "the value", "\(old.value ?? 0) \(old.unit ?? "(no unit)")", "\(new.value ?? 0) \(new.unit ?? "")")
        }
        func device(_ name: String?) -> String? { name.map { SampleDeviceKey(conditionText: $0)?.canonical ?? $0 } }
        if let before = old.device, device(before) != device(new.device) { line("the device", before, new.device ?? "not recorded") }
        number("the temperature", new.temperatureK, old.temperatureK, unit: "K") { exact ? ResearchEvidenceTolerance.sameValue($0, $1) : ResearchEvidenceTolerance.sameTemperature($0, $1) }
        let condition: (Double, Double) -> Bool = { exact ? ResearchEvidenceTolerance.sameValue($0, $1) : ResearchEvidenceTolerance.sameCondition($0, $1) }
        number("the current", new.currentRmsA, old.currentRmsA, unit: "A", same: condition)
        number("the frequency", new.frequencyHz, old.frequencyHz, unit: "Hz", same: condition)
        return out
    }
}
