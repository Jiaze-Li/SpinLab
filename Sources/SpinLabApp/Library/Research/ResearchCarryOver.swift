import Foundation

/// What an update takes over from the one before it. Every item that nobody looked at again carries a mark, which SpinLab sets
/// when it saves: an agent can only replace it by saying what it looked at, and a copied conclusion never passes for a checked one.
///
/// A claim of an earlier update (`known`, `uncertain`) has the mark in its `note`, a conflict and an experiment at the end of the text,
/// where the topic page shows it. An item counts as looked at again when this update has a claim against it, when it changed, or
/// when it says `已复查：<what was looked at>`.
enum ResearchCarryOver {
    static let mark = "沿用上次，未复查"
    static let checked = "已复查："

    // MARK: The start of a draft

    /// The synthesis as the next draft starts with it, every item marked.
    static func carried(_ synthesis: ResearchSynthesis) -> ResearchSynthesis {
        func refs(_ refs: [ResearchClaimRef]) -> [ResearchClaimRef] { refs.map { .init(updateID: $0.updateID, claimID: $0.claimID, note: mark) } }
        return .init(
            known: refs(synthesis.known), uncertain: refs(synthesis.uncertain),
            conflicts: synthesis.conflicts.map { .init(text: marked(core($0.text)), claims: plain($0.claims)) },
            next: synthesis.next.filter { !isClosed($0) }.map { marked(core($0)) }
        )
    }

    // MARK: Saving

    /// The synthesis as it is stored. `before` is that of the topic's latest update, `own` the id of the one being saved.
    static func marking(_ synthesis: ResearchSynthesis, claims: [ResearchClaim], before: ResearchSynthesis?, own: String) -> ResearchSynthesis {
        let judged = Set(claims.flatMap(\.against).map { plain($0) })
        let notes = Dictionary(((before?.known ?? []) + (before?.uncertain ?? [])).map { (plain($0), $0.note) }, uniquingKeysWith: { first, _ in first })
        func refs(_ refs: [ResearchClaimRef]) -> [ResearchClaimRef] {
            refs.map { ref in
                var out = plain(ref)
                guard let id = ref.updateID, id != own, !judged.contains(out) else { return out }
                let said = ref.note.flatMap { saysChecked($0) && $0 != (notes[out] ?? nil) ? $0 : nil }
                out.note = said ?? mark
                return out
            }
        }
        /// `earlier` are the texts of the update before; the same text again was copied, also with what it said about a check then.
        func text(_ text: String, earlier: [String]) -> String {
            let bare = unmarked(text)
            if earlier.contains(bare) { return marked(core(bare)) }
            return bare != core(bare) || !earlier.map(core).contains(bare) ? bare : marked(bare)
        }
        let conflicts = Dictionary(grouping: before?.conflicts ?? [], by: { Set(plain($0.claims)) })
        return .init(
            known: refs(synthesis.known), uncertain: refs(synthesis.uncertain),
            conflicts: synthesis.conflicts.map { conflict in
                let claims = plain(conflict.claims)
                return .init(text: text(conflict.text, earlier: (conflicts[Set(claims)] ?? []).map { unmarked($0.text) }), claims: claims)
            },
            next: synthesis.next.map { text($0, earlier: (before?.next ?? []).map(unmarked)) }
        )
    }

    /// The synthesis without any mark: what the agent wrote. The identity of an update rests on this, because the mark depends on
    /// what the topic held when it was saved.
    static func unmarked(_ synthesis: ResearchSynthesis) -> ResearchSynthesis {
        func refs(_ refs: [ResearchClaimRef]) -> [ResearchClaimRef] { refs.map { .init(updateID: $0.updateID, claimID: $0.claimID, note: $0.note == mark ? nil : $0.note) } }
        return .init(
            known: refs(synthesis.known), uncertain: refs(synthesis.uncertain),
            conflicts: synthesis.conflicts.map { .init(text: unmarked($0.text), claims: refs($0.claims)) }, next: synthesis.next.map(unmarked)
        )
    }

    // MARK: What the save reports

    /// The items of a stored synthesis that carry the mark.
    static func markedItems(_ synthesis: ResearchSynthesis) -> [String] {
        synthesis.known.filter { $0.note == mark }.map { "known \(name($0))" } + synthesis.uncertain.filter { $0.note == mark }.map { "uncertain \(name($0))" }
            + synthesis.conflicts.map(\.text).filter { $0 != unmarked($0) }.map { "conflict: \(short($0))" }
            + synthesis.next.filter { $0 != unmarked($0) }.map { experiment($0) ?? short($0) }
    }

    /// What stood in the update before and is nowhere in this one: open experiments, and claims that no list and no claim names.
    static func leftOut(_ synthesis: ResearchSynthesis, claims: [ResearchClaim], before: ResearchSynthesis?) -> [String] {
        guard let before else { return [] }
        let named = Set((synthesis.known + synthesis.uncertain + synthesis.conflicts.flatMap(\.claims) + claims.flatMap(\.against)).map { plain($0) })
        let experiments = Set(synthesis.next.compactMap(experiment))
        func refs(_ list: String, _ refs: [ResearchClaimRef]) -> [String] { refs.filter { !named.contains(plain($0)) }.map { "\(list) \(name($0))" } }
        return refs("known", before.known) + refs("uncertain", before.uncertain)
            + before.next.filter { line in !isClosed(line) && experiment(line).map { !experiments.contains($0) } ?? false }.map { short($0) }
    }

    // MARK: Words

    private static func marked(_ text: String) -> String { "\(text)（\(mark)）" }

    static func unmarked(_ text: String) -> String {
        var text = text
        while let at = text.range(of: #"\s*（\#(mark)）\s*$"#, options: .regularExpression) { text.removeSubrange(at) }
        return text
    }

    /// The text without the mark and without what an earlier round said about its check.
    private static func core(_ text: String) -> String {
        var text = unmarked(text)
        while let at = text.range(of: #"\s*（\#(checked)[^（）]*）\s*$"#, options: .regularExpression) { text = unmarked(text.replacingCharacters(in: at, with: "")) }
        return text
    }

    private static func saysChecked(_ note: String) -> Bool {
        note.hasPrefix(checked) && !note.dropFirst(checked.count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func plain(_ ref: ResearchClaimRef) -> ResearchClaimRef { .init(updateID: ref.updateID, claimID: ref.claimID) }
    private static func plain(_ refs: [ResearchClaimRef]) -> [ResearchClaimRef] { refs.map { plain($0) } }
    private static func name(_ ref: ResearchClaimRef) -> String { "\(ref.updateID ?? "")/\(ref.claimID)" }

    private static func short(_ text: String) -> String {
        let text = unmarked(text)
        return text.count > 90 ? "\(text.prefix(90))…" : text
    }

    /// `M01` of an experiment in the form of the guide; nil for another line.
    private static func experiment(_ line: String) -> String? {
        line.range(of: #"^[MG]\d{2,}(?= )"#, options: .regularExpression).map { String(line[$0]) }
    }

    /// A finished or cancelled experiment is listed once more and then left out.
    private static func isClosed(_ line: String) -> Bool {
        line.range(of: #"^[MG]\d{2,} \[[a-z]+, (done|cancelled)\]"#, options: .regularExpression) != nil
    }
}
