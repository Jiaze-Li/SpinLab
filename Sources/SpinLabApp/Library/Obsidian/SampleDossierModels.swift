import Foundation

// MARK: - Reconciliation projection
//
// `SampleDossierIndex` is a pure join of `LibraryIndex` and
// `ObsidianVaultIndex`. It is not a third source of truth — see Phase 4 spec
// §12. Authority is per-record, per-claim (§15): a field is "Library-owned"
// or "Obsidian-owned" only insofar as one side actually carries evidence for
// it, never as a global precedence rule.

enum DossierFieldReconciliation<Value: Hashable & Sendable>: Hashable, Sendable {
    /// Only the Library side has a value for this field.
    case libraryOnly(Value)
    /// Only Obsidian has a value for this field.
    case obsidianOnly(Value)
    /// Both sides have a value and it agrees after light normalization.
    case agreement(Value)
    /// Both sides have a value and they disagree. Never silently resolved —
    /// must be surfaced to the caller.
    case conflict(library: Value, obsidian: Value)
    /// Two or more Obsidian notes disagree with each other on this field,
    /// independent of what Library says. `libraryValue` is carried alongside
    /// (present or nil) rather than forced into `.conflict`/`.agreement`,
    /// since the disagreement's source is Obsidian-internal, not
    /// Library-vs-Obsidian — collapsing it into `.obsidianOnly` with a
    /// first-wins value would silently discard the disagreement.
    case obsidianInternalConflict(claims: [ObsidianFieldClaim], libraryValue: Value?)
}

/// One Batch's growth-field reconciliation between Library and Obsidian.
struct BatchDossier: Hashable, Sendable {
    var batchId: String
    var growthFields: [ObsidianGrowthField: DossierFieldReconciliation<String>]
}

/// Runtime-rebuildable join result. Never persisted as a source of truth
/// (Phase 4 spec §19) — callers rebuild it from `LibraryIndex` +
/// `ObsidianVaultIndex` whenever needed.
struct SampleDossierIndex: Sendable {
    var batches: [BatchDossier]
}
