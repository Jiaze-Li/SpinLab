import Foundation

// MARK: - Read-only Obsidian source projection
//
// Describes only what an Obsidian note actually says. This is not application
// state (see `LibraryIndex`) and not a reconciliation result (see
// `SampleDossierIndex`) — see the Library architecture audit (docs/HISTORY.md) Phase 4 scope
// notes for the three-layer separation this type family exists to preserve.

/// Where one field's value came from: which note, which raw frontmatter key,
/// and its raw (pre-normalization) string. Lets `SampleDossierBuilder` answer
/// "where did this Obsidian value come from" when it surfaces a conflict.
struct ObsidianProvenance: Hashable, Sendable {
    var notePath: String
    var rawKey: String
    var rawValue: String
}

/// One field value as claimed by a single note, with its provenance attached.
struct ObsidianFieldClaim: Hashable, Sendable {
    var value: String
    var provenance: ObsidianProvenance
}

/// The Batch-owned growth fields this phase normalizes, per
/// the historical experiment data contract (docs/HISTORY.md) §3.1 and the Phase 3A ownership boundary.
/// Deliberately does not include `core`/`purpose`/`note`/growth-film
/// `material` — those stay as raw, uninterpreted fields (see
/// `ObsidianNoteRecord.rawFields`) because their semantics are not yet stable
/// evidence.
enum ObsidianGrowthField: String, Hashable, Sendable, CaseIterable {
    case growthDate
    case growthTemperature
    case oxygenPressure
    case laserEnergy
    case pulseCount
    case targetSubstrateDistance
    case growthEnvironment

    /// Case-insensitive frontmatter key aliases observed in the real vault
    /// (see Phase 4 audit fixtures). Not exhaustive by design — an
    /// unrecognized key is left in `rawFields` rather than guessed into one
    /// of these.
    static func matching(rawKey: String) -> ObsidianGrowthField? {
        switch rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "date": return .growthDate
        case "lab": return .growthEnvironment
        case "temperature": return .growthTemperature
        case "pressure": return .oxygenPressure
        case "energy": return .laserEnergy
        case "pulse": return .pulseCount
        case "sample height": return .targetSubstrateDistance
        default: return nil
        }
    }
}

/// One substrate entry as written in a note (scalar or list form), before
/// classification. `raw` is the untouched string (e.g. "STO 110").
struct ObsidianSubstrateEntry: Hashable, Sendable {
    var raw: String
    var provenance: ObsidianProvenance
}

enum ObsidianDiagnosticKind: String, Hashable, Sendable {
    case unresolvedBatchIdentity
    case ambiguousBatchIdentity
    case missingGrowthDate
    case noFrontmatter
}

struct ObsidianDiagnostic: Hashable, Sendable {
    var kind: ObsidianDiagnosticKind
    var notePath: String
    var message: String
}

/// One parsed Obsidian note and the Batch growth claims it contributes.
struct ObsidianNoteRecord: Hashable, Sendable {
    var notePath: String
    var batchId: String?

    /// Batch-owned growth field claims found on this note. Per Phase 3A
    /// ownership, a growth field written on a sample-tracking note is still a
    /// *candidate Batch* claim, never a Sample-owned field.
    var growthClaims: [ObsidianGrowthField: ObsidianFieldClaim]

    /// Raw, non-normalized fields (growth-film `material` and any unrecognized
    /// key). Test-status and free-text observation keys are left out.
    var rawFields: [ObsidianFieldClaim]

    var substrateEntries: [ObsidianSubstrateEntry]
}

/// Pure, read-only projection of an Obsidian vault. Aggregates
/// `ObsidianNoteRecord`s by batch identity; carries no application
/// state and performs no mutation.
struct ObsidianVaultIndex: Sendable {
    struct BatchRecord: Hashable, Sendable {
        var batchId: String
        /// Every growth-field claim from every contributing note, so the
        /// Dossier builder can detect agreement vs. conflict across notes
        /// rather than silently picking one.
        var growthClaims: [ObsidianGrowthField: [ObsidianFieldClaim]]
    }

    var batches: [BatchRecord]
    var diagnostics: [ObsidianDiagnostic]
    /// Every parsed note, unaggregated.
    var notes: [ObsidianNoteRecord]
}
