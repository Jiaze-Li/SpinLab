import Foundation

/// Classifies a Sample metadata field as owned by the Batch, owned by the Sample, or Unknown (no classification
/// evidence yet).
///
/// Growth-condition fields (e.g. growth temperature, pressure) belong to the Batch per the historical experiment data
/// contract (docs/HISTORY.md) §3.1. The raw substrate cell of an old spreadsheet row (e.g. `STO(110), STO(111)`)
/// describes the whole Batch and is itself Batch-owned; the parsed per-Sample substrate (`LibrarySample
/// .substrateDisplay`/`.substrateTags`/`.substrateTokens`) lives outside the `metadata` dict. A field with no
/// evidence must never be silently treated as Sample-owned — see the Library architecture audit (docs/HISTORY.md)
/// §13.6/F1, and §10 "Needs Decision" for the fields this deliberately leaves Unknown.
enum LibraryFieldOwnershipScope: Equatable, Sendable {
    case batch
    case sample
    case unknown
}

/// Single source of truth for Batch-vs-Sample field ownership, used by the Sample-edit path
/// (`LibrarySampleEditService`): only a field confirmed `.sample` may be written from a Sample edit.
/// Both `.batch` and `.unknown` are rejected (`nonSampleOwnedKeys`).
struct LibraryFieldOwnershipRuleBook: Sendable {
    /// Canonical growth-metadata keys owned by `LibraryBatch` (derived from `NewSampleFormSchema`).
    static let growthMetadataKeys: Set<String> = {
        var keys: Set<String> = ["date", "lab", "material", "attenuator"]
        for field in NewSampleFormSchema.shared.numberFields {
            keys.insert(field.tag)
        }
        for field in NewSampleFormSchema.shared.rheedFields {
            keys.insert(field.metadataKey)
        }
        return keys
    }()

    /// Batch-owned aliases: canonical growth-parameter keys derived from
    /// `NewSampleFormSchema` plus the confirmed columns of
    /// the old spreadsheet (`编号`, `日期`, `生长温度`, `靶机距`, `氧压`, `能量`,
    /// `预打`, `生长次数`, `靶`, `生长`, and raw `substrate`/`衬底`).
    ///
    /// Bare `"温度"` / `"temperature"` and `"remark"`/`"备注"` have no
    /// confirmed Batch-ownership evidence and remain unclassified (`.unknown`).
    static let defaultBatchOwnedAliases = growthMetadataKeys.union([
        "编号", "batch", "batchid", "batch id",
        "日期", "生长温度", "氧压", "pressure", "能量", "energy",
        "靶机距", "预打", "生长次数", "靶", "生长", "substrate", "衬底"
    ])

    /// Sample-owned aliases: no metadata column has confirmed evidence of being Sample-specific, so this is left empty
    /// rather than guessed. The parsed per-Sample substrate fields are edited outside this path.
    static let defaultSampleOwnedAliases: Set<String> = []

    /// Default rule book used by production call sites. Tests should inject
    /// a custom instance via the memberwise initializer instead of mutating
    /// this shared value.
    static let shared = LibraryFieldOwnershipRuleBook()

    private let batchAliases: Set<String>
    private let sampleAliases: Set<String>

    /// If the same normalized alias appears in both sets, Batch takes
    /// precedence deterministically. Production defaults never overlap;
    /// this only matters for custom/test rule books.
    init(
        batchOwnedAliases: Set<String> = LibraryFieldOwnershipRuleBook.defaultBatchOwnedAliases,
        sampleOwnedAliases: Set<String> = LibraryFieldOwnershipRuleBook.defaultSampleOwnedAliases
    ) {
        batchAliases = Set(batchOwnedAliases.map(Self.normalize))
        sampleAliases = Set(sampleOwnedAliases.map(Self.normalize))
    }

    func scope(for fieldKey: String) -> LibraryFieldOwnershipScope {
        let normalized = Self.normalize(fieldKey)
        if batchAliases.contains(normalized) { return .batch }
        if sampleAliases.contains(normalized) { return .sample }
        return .unknown
    }

    /// Keys among `changedKeys` that are NOT confirmed Sample-owned (`.batch` or `.unknown`): a Sample edit may not
    /// write them.
    func nonSampleOwnedKeys(among changedKeys: some Sequence<String>) -> [String] {
        changedKeys.filter { scope(for: $0) != .sample }.sorted()
    }

    private static func normalize(_ key: String) -> String {
        key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
