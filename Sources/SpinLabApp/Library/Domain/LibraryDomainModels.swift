import Foundation

// MARK: - Tier 2 Library domain entities
// Codable/Hashable/Sendable pure value contracts shared across Library persistence,
// data actor, and UseCase layers. Not for View-only consumption.

struct LibraryMetadataItem: Identifiable, Codable, Hashable, Sendable {
    var id: String { key }
    var key: String
    var value: String
}

struct LibrarySettings: Codable, Hashable, Sendable {
    var rootPath: String?
    var rootBookmarkData: Data?
    var registryInternalPath: String?
    var registrySourcePath: String?
    var backupPath: String?
    var backupLastSyncedAt: Date?
    var allowedBatchPrefixes: [String]
    var lastRefreshAt: Date?
    /// Root folder of the Obsidian experiment vault used by the Phase 5B
    /// Obsidian → Registry import preview. Never hardcoded — user-configured
    /// per spec §12; nil means "not set" and the import preview stays
    /// unavailable until chosen.
    var obsidianExperimentVaultPath: String? = nil
    /// Local git clone of `SpinLab-Web-Library` used as the static web
    /// publishing destination (`<webLibraryRepoPath>/public/`). Never inferred
    /// from source-tree relative paths; nil means "not set" and Publish refuses
    /// to start until chosen.
    var webLibraryRepoPath: String? = nil
    /// Personal archive folder of each batch prefix (`PN` -> `…/sample from PN`): an explicit list, because a folder's
    /// name need not match its prefix. The Inbox Agent archives a measurement into the folder of its batch's prefix
    /// when no `--archive-root` is given. nil or empty means none are set.
    var archiveRootsByPrefix: [String: String]? = nil

    /// The configured Library root, or nil when none is set.
    var rootURL: URL? {
        guard let path = rootPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    static let `default` = LibrarySettings(
        rootPath: nil,
        rootBookmarkData: nil,
        registryInternalPath: nil,
        registrySourcePath: nil,
        backupPath: nil,
        backupLastSyncedAt: nil,
        allowedBatchPrefixes: ["PN", "PT", "SL"],
        lastRefreshAt: nil
    )
}

struct LibraryIndex: Codable, Hashable, Sendable {
    var version: Int = 1
    var createdAt: Date
    var updatedAt: Date
    var registryInternalPath: String?
    var registrySourcePath: String?
    var metadataColumnOrder: [String]
    var batches: [LibraryBatch]
    var samples: [LibrarySample]
    /// Registry sample keys (-> batch id) that the registry defines more than once. They are left out of
    /// `samples`, never persisted, and the diff leaves any stored Sample with such a key untouched.
    var registryConflicts: [String: String] = [:]

    init(
        version: Int = 1,
        createdAt: Date,
        updatedAt: Date,
        registryInternalPath: String?,
        registrySourcePath: String?,
        metadataColumnOrder: [String] = [],
        batches: [LibraryBatch],
        samples: [LibrarySample]
    ) {
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.registryInternalPath = registryInternalPath
        self.registrySourcePath = registrySourcePath
        self.metadataColumnOrder = metadataColumnOrder
        self.batches = batches
        self.samples = samples
    }

    enum CodingKeys: String, CodingKey {
        case version
        case createdAt
        case updatedAt
        case registryInternalPath
        case registrySourcePath
        case metadataColumnOrder
        case batches
        case samples
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        registryInternalPath = try container.decodeIfPresent(String.self, forKey: .registryInternalPath)
        registrySourcePath = try container.decodeIfPresent(String.self, forKey: .registrySourcePath)
        metadataColumnOrder = try container.decodeIfPresent([String].self, forKey: .metadataColumnOrder) ?? []
        batches = try container.decodeIfPresent([LibraryBatch].self, forKey: .batches) ?? []
        samples = try container.decodeIfPresent([LibrarySample].self, forKey: .samples) ?? []
    }
}

extension LibraryIndex {
    /// Looks up a sample by its key, tolerating the disk-side path sanitization
    /// that replaces `/` and `\` in batch IDs with `-` (mirrors
    /// `LibraryStore.sanitizedPathComponent`). Search hits derived from sidecar
    /// paths carry the sanitized key, while the index stores the original.
    func sample(matchingDiskKey diskKey: String) -> LibrarySample? {
        if let exact = samples.first(where: { $0.id == diskKey }) {
            return exact
        }
        return samples.first(where: { sample in
            let sanitized = sample.id
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: "\\", with: "-")
            return sanitized == diskKey
        })
    }

    /// `sample(matchingDiskKey:)` for many keys in one pass over the Samples (same answers, same precedence).
    func samples(matchingDiskKeys diskKeys: [String]) -> [String: LibrarySample] {
        var byID: [String: LibrarySample] = [:]
        var bySanitizedID: [String: LibrarySample] = [:]
        for sample in samples {
            if byID[sample.id] == nil { byID[sample.id] = sample }
            let sanitized = sample.id.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
            if bySanitizedID[sanitized] == nil { bySanitizedID[sanitized] = sample }
        }
        var result: [String: LibrarySample] = [:]
        for key in diskKeys { result[key] = byID[key] ?? bySanitizedID[key] }
        return result
    }
}

struct LibraryBatch: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var displayName: String
    var sheetName: String
    var metadata: [String: String]
    var numericTags: [String: Double]
    var numericDisplay: [String: String]
    var sampleKeys: [String]

    var updatedAt: Date
    var origin: String? = nil

    init(
        id: String,
        displayName: String,
        sheetName: String,
        metadata: [String: String],
        numericTags: [String: Double],
        numericDisplay: [String: String],
        sampleKeys: [String],
        updatedAt: Date,
        origin: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.sheetName = sheetName
        self.metadata = metadata
        self.numericTags = numericTags
        self.numericDisplay = numericDisplay
        self.sampleKeys = sampleKeys
        self.updatedAt = updatedAt
        self.origin = origin
    }

    enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case sheetName
        case metadata
        case numericTags
        case numericDisplay
        case sampleKeys
        case updatedAt
        case origin
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        sheetName = try container.decode(String.self, forKey: .sheetName)
        metadata = try container.decode([String: String].self, forKey: .metadata)
        numericTags = try container.decode([String: Double].self, forKey: .numericTags)
        numericDisplay = try container.decode([String: String].self, forKey: .numericDisplay)
        sampleKeys = try container.decodeIfPresent([String].self, forKey: .sampleKeys) ?? []
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        origin = try container.decodeIfPresent(String.self, forKey: .origin)
    }

    /// Where a Batch came from is set once; saving one without an origin keeps the stored one.
    func keepingOrigin(of existing: LibraryBatch?) -> LibraryBatch {
        guard origin?.isEmpty != false, let existing else { return self }
        var copy = self
        copy.origin = existing.origin
        return copy
    }
}

struct AppliedMeasurement: Codable, Hashable, Identifiable, Sendable {
    var id: String
    /// Workflow identifier (matches WorkflowDefinition.id).
    var workflow: String
    /// Human-readable name captured from registry at apply time.
    var workflowDisplayName: String
    var conditions: [String: String]
    var appliedAt: Date
    var sourceFileName: String
}

/// User-created grouping of measurements within a single workflow.
/// Pure UI organisation — does not affect search, analysis, or plotting.
struct MeasurementSet: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    /// Workflow ID this set belongs to (e.g. "ahe", "3w"). Matches AppliedMeasurement.workflow.
    var workflow: String
    /// Ordered list of sourceFileName values belonging to this set.
    var memberFileNames: [String]
    var createdAt: Date
}

/// Compact permanent receipt for a phone operation applied atomically to a Sample's `sample.json`.
struct AppliedPhoneOperation: Codable, Hashable, Sendable {
    var operationId: String
    var operationHash: String
    var kind: String
    var appliedAt: Date
    var cloudAckedAt: Date?
}

struct LibrarySample: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var displayName: String
    var batchId: String
    var substrateRaw: String
    var substrateDisplay: String
    var substrateTokens: [String]
    var substrateTags: [String]
    var metadata: [String: String]
    var orderedMetadata: [LibraryMetadataItem]
    var numericTags: [String: Double]
    var numericDisplay: [String: String]
    var sourceSheetName: String?
    var sourceRowNumber: Int?
    var updatedAt: Date
    // Runtime-only V2.6 projection from sidecar scans.
    var appliedMeasurements: [AppliedMeasurement] = []
    // Runtime-only: user-created measurement sets loaded from measurement_sets.json.
    var measurementSets: [MeasurementSet] = []

    // Stable machine identity & provenance fields
    var sampleUID: String? = nil
    var legacySampleKey: String? = nil
    var origin: String? = nil
    // Zotero-style soft delete timestamp; nil means active, non-nil means in Trash.
    var deletedAt: Date? = nil
    /// Current confirmed Result values, keyed by `ResultDefinition.definitionID`. nil/absent when nothing is
    /// filled. The only authority for these values is this Sample's `sample.json`; written solely by
    /// `LibraryResultService` and never changed by Registry sync or Sample metadata edits.
    var results: [String: SampleResultValue]? = nil
    /// Free-text notes written by the user on the Sample page. nil until explicitly saved;
    /// legacy `metadata["purpose"]` / `metadata["note"]` are preserved untouched.
    var notes: String? = nil
    /// Permanent compact identity receipts for phone operations applied to this Sample (never evicted).
    var appliedPhoneOps: [AppliedPhoneOperation]? = nil
    /// Default dimensions and the device table of this Sample (Task 11 P5a). Written only by
    /// `LibraryDeviceGeometryService`; Registry sync and Sample metadata edits keep it as it is on disk.
    var deviceGeometry: SampleDeviceGeometry? = nil

    var isTrashed: Bool {
        deletedAt != nil
    }

    /// Stable, persistent identity decoupling formal Sample identity from display name and folder path.
    /// Prefers the immutable machine sampleUID. For legacy samples lacking a UID, provides a repeatable,
    /// deterministic mapping without requiring full library re-encoding.
    var persistentIdentity: String {
        if let sampleUID, !sampleUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return sampleUID
        }
        return "legacy:\(batchId):\(legacySampleKey ?? id)"
    }

    /// What Library screens show as the sample's identity: the permanent `smp_` UID, or a plain notice
    /// for a sample that has not been issued one yet. Never the old Sample Key.
    var displaySampleUID: String {
        if let uid = sampleUID, SampleIdentityRule.isValidUID(uid) { return uid }
        return "Not issued yet"
    }

    /// True only for samples created natively in SpinLab (origin == "native").
    /// Legacy samples without an origin or sheet name stay Registry-syncable.
    var isNativeOrManual: Bool {
        origin == "native"
    }

    /// Initial text shown in the Sample Notes editor: uses saved `notes` if present
    /// (an explicit empty string `""` means cleared and does not fall back),
    /// otherwise reads legacy `metadata["note"]` in memory without writing to disk.
    /// `metadata["purpose"]` is independent and is never joined into Notes.
    var initialDisplayNotes: String {
        if let notes { return notes }
        return metadata["note"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Every Metadata value: the ordered ones first, then by key those that `orderedMetadata` does not list.
    var completeOrderedMetadata: [LibraryMetadataItem] {
        let listed = Set(orderedMetadata.map(\.key))
        return orderedMetadata + metadata.filter { !listed.contains($0.key) }
            .sorted { $0.key < $1.key }
            .map { LibraryMetadataItem(key: $0.key, value: $0.value) }
    }

    /// Returns a copy with all Batch-owned growth parameters removed while preserving
    /// non-growth / unknown numeric tags and metadata (used at the V2 persistence boundary).
    func strippingBatchGrowthParameters() -> LibrarySample {
        var copy = self
        copy.metadata = metadata.filter { !LibraryBatch.isGrowthMetadataKey($0.key) }
        copy.orderedMetadata = orderedMetadata.filter { !LibraryBatch.isGrowthMetadataKey($0.key) }
        copy.numericTags = numericTags.filter { !LibraryBatch.isGrowthMetadataKey($0.key) }
        copy.numericDisplay = numericDisplay.filter { !LibraryBatch.isGrowthMetadataKey($0.key) }
        return copy
    }

    /// Evaluates whether an incoming Registry sample must not overwrite this sample.
    func conflictsWithIncomingRegistrySample(_ incoming: LibrarySample) -> Bool {
        origin == "native"
    }

    init(
        id: String,
        displayName: String,
        batchId: String,
        substrateRaw: String,
        substrateDisplay: String,
        substrateTokens: [String],
        substrateTags: [String],
        metadata: [String: String],
        orderedMetadata: [LibraryMetadataItem] = [],
        numericTags: [String: Double],
        numericDisplay: [String: String],
        sourceSheetName: String? = nil,
        sourceRowNumber: Int? = nil,
        updatedAt: Date,
        appliedMeasurements: [AppliedMeasurement] = [],
        measurementSets: [MeasurementSet] = [],
        sampleUID: String? = nil,
        legacySampleKey: String? = nil,
        origin: String? = nil,
        deletedAt: Date? = nil,
        results: [String: SampleResultValue]? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.batchId = batchId
        self.substrateRaw = substrateRaw
        self.substrateDisplay = substrateDisplay
        self.substrateTokens = substrateTokens
        self.substrateTags = substrateTags
        self.metadata = metadata
        self.orderedMetadata = orderedMetadata
        self.numericTags = numericTags
        self.numericDisplay = numericDisplay
        self.sourceSheetName = sourceSheetName
        self.sourceRowNumber = sourceRowNumber
        self.updatedAt = updatedAt
        self.appliedMeasurements = appliedMeasurements
        self.measurementSets = measurementSets
        self.sampleUID = sampleUID
        self.legacySampleKey = legacySampleKey
        self.origin = origin
        self.deletedAt = deletedAt
        self.results = results
        self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case batchId
        case substrateRaw
        case substrateDisplay
        case substrateTokens
        case substrateTags
        case metadata
        case orderedMetadata
        case numericTags
        case numericDisplay
        case sourceSheetName
        case sourceRowNumber
        case updatedAt
        case sampleUID
        case legacySampleKey
        case origin
        case deletedAt
        case results
        case notes
        case appliedPhoneOps
        case deviceGeometry
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        batchId = try container.decode(String.self, forKey: .batchId)
        substrateRaw = try container.decode(String.self, forKey: .substrateRaw)
        substrateDisplay = try container.decode(String.self, forKey: .substrateDisplay)
        substrateTokens = try container.decodeIfPresent([String].self, forKey: .substrateTokens) ?? []
        substrateTags = try container.decodeIfPresent([String].self, forKey: .substrateTags) ?? []
        metadata = try container.decodeIfPresent([String: String].self, forKey: .metadata) ?? [:]
        orderedMetadata = try container.decodeIfPresent([LibraryMetadataItem].self, forKey: .orderedMetadata) ?? []
        numericTags = try container.decodeIfPresent([String: Double].self, forKey: .numericTags) ?? [:]
        numericDisplay = try container.decodeIfPresent([String: String].self, forKey: .numericDisplay) ?? [:]
        sourceSheetName = try container.decodeIfPresent(String.self, forKey: .sourceSheetName)
        sourceRowNumber = try container.decodeIfPresent(Int.self, forKey: .sourceRowNumber)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        appliedMeasurements = []
        measurementSets = []
        sampleUID = try container.decodeIfPresent(String.self, forKey: .sampleUID)
        legacySampleKey = try container.decodeIfPresent(String.self, forKey: .legacySampleKey)
        origin = try container.decodeIfPresent(String.self, forKey: .origin)
        deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
        let decodedResults = try container.decodeIfPresent([String: SampleResultValue].self, forKey: .results)
        results = (decodedResults?.isEmpty == false) ? decodedResults : nil
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        let decodedPhoneOps = try container.decodeIfPresent([AppliedPhoneOperation].self, forKey: .appliedPhoneOps)
        appliedPhoneOps = (decodedPhoneOps?.isEmpty == false) ? decodedPhoneOps : nil
        let decodedGeometry = try container.decodeIfPresent(SampleDeviceGeometry.self, forKey: .deviceGeometry)
        deviceGeometry = (decodedGeometry?.isEmpty == false) ? decodedGeometry : nil
    }
}

struct LibraryGrowthValueConflict: Equatable, Sendable {
    var batchId: String
    var sampleId: String
    var key: String
    var batchValue: Double
    var sampleValue: Double
}

extension LibraryBatch {
    static let legacyDateMetadataKey = "日期"
    static let legacyMaterialMetadataKey = "靶"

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

    private static let nonGrowthBatchKeys: Set<String> = [
        "编号", "batch", "batchid", "batch id", "substrate", "衬底"
    ]

    /// True when `key` is a Batch-owned growth parameter (canonical form key or legacy Registry
    /// growth column such as `日期`, `生长温度`, `靶机距`, `氧压`, `能量`, `预打/生长次数`, `靶`, `生长`).
    static func isGrowthMetadataKey(_ key: String) -> Bool {
        if growthMetadataKeys.contains(key) {
            return true
        }
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if nonGrowthBatchKeys.contains(normalized) {
            return false
        }
        if normalized == "预打/生长次数" {
            return true
        }
        return LibraryFieldOwnershipRuleBook.shared.scope(for: key) == .batch
    }

    /// Reports any growth numeric tag conflicts between this Batch and a legacy V1 Sample
    /// without auto-selecting a side. Used to block V2 merge/migration while keeping V1 readable.
    func growthConflicts(with sample: LibrarySample) -> [LibraryGrowthValueConflict] {
        var conflicts: [LibraryGrowthValueConflict] = []
        for (key, batchVal) in numericTags.sorted(by: { $0.key < $1.key }) {
            if let sampleVal = sample.numericTags[key], sampleVal != batchVal {
                conflicts.append(LibraryGrowthValueConflict(
                    batchId: id,
                    sampleId: sample.id,
                    key: key,
                    batchValue: batchVal,
                    sampleValue: sampleVal
                ))
            }
        }
        return conflicts
    }
}

struct LibraryWarning: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var message: String
    var affectedSampleKey: String?
    var severity: WarningSeverity = .warning

    enum WarningSeverity: String, Codable, Hashable, Sendable {
        case warning
        case error
    }
}

enum LibraryManualLogStatus: String, Codable, CaseIterable, Hashable, Sendable {
    case pending
    case done
    case ignored
}

struct LibrarySampleChangeLogItem: Codable, Hashable, Sendable {
    var key: String
    var oldValue: String?
    var newValue: String?
}

struct LibrarySampleChangeLogEntry: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var sampleId: String
    var batchId: String
    var changedAt: Date
    var source: String
    var changes: [LibrarySampleChangeLogItem]
}

extension LibrarySample {
    /// What a metadata edit or a Registry refresh owns. Everything else (Results, Note, device table, phone
    /// receipts, Trash, and any field added later) stays as it is on disk because it is not listed here.
    mutating func takeMetadata(from edited: LibrarySample) {
        displayName = edited.displayName
        substrateRaw = edited.substrateRaw
        substrateDisplay = edited.substrateDisplay
        substrateTokens = edited.substrateTokens
        substrateTags = edited.substrateTags
        metadata = edited.metadata
        orderedMetadata = edited.orderedMetadata
        numericTags = edited.numericTags
        numericDisplay = edited.numericDisplay
        sourceSheetName = edited.sourceSheetName
        sourceRowNumber = edited.sourceRowNumber
        updatedAt = edited.updatedAt
        // An identity is filled in once, never changed.
        if sampleUID?.isEmpty != false { sampleUID = edited.sampleUID }
        if legacySampleKey?.isEmpty != false { legacySampleKey = edited.legacySampleKey }
        if origin?.isEmpty != false { origin = edited.origin }
    }

    /// Records that the cloud has been told about a phone operation; an unknown or already recorded one stays as it is.
    mutating func markPhoneOpCloudAcked(_ operationId: String, at ackedAt: Date) {
        guard let index = appliedPhoneOps?.firstIndex(where: { $0.operationId == operationId }),
              appliedPhoneOps?[index].cloudAckedAt == nil else { return }
        appliedPhoneOps?[index].cloudAckedAt = ackedAt
    }
}
