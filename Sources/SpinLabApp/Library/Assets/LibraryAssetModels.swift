import CryptoKit
import Foundation

// MARK: - Adapter / codec contracts (workflow-neutral)

/// One file of a standardized payload, addressed by a plain file name inside its asset directory.
struct StandardizedFile: Equatable, Sendable {
    let name: String
    let data: Data
}

/// Dataset content as produced by a workflow codec: a format id plus its files.
struct StandardizedDatasetContent: Equatable, Sendable {
    let format: String
    let files: [StandardizedFile]
}

/// One independent standardized dataset produced from a Source, with its own in-source signal locators.
struct StandardizedDatasetItem: Equatable, Sendable {
    let content: StandardizedDatasetContent
    /// Stable in-source signal locators (e.g. channel ids or condition slice) recorded on the dataset dependency.
    let signalLocators: [String]
    /// Which run of the Source's rows this Dataset is (original cell text of the slicing columns);
    /// `nil` = the whole file. Kept apart from `signalLocators` on the dependency row.
    var sliceKey: String? = nil
}

/// Turns the stored bytes of one Source into standard Datasets. It never sees the Library, the
/// Source's context or ownership; the caller (coordination layer) chooses it by container format.
/// Throw `StandardizationRejected` for a deliberate "not standardized"; any other error is technical.
protocol AssetStandardizationAdapter {
    /// Stable identity including a version, recorded in the outcome and bound into the request hash.
    var adapterID: String { get }
    func standardize(sourceBytes: Data, originalFileName: String) throws -> [StandardizedDatasetItem]
}

protocol DatasetPayloadCodec {
    associatedtype Dataset
    var datasetFormat: String { get }
    func decode(files: [String: Data]) throws -> Dataset
}

// MARK: - Records and results

struct AssetFileEntry: Codable, Equatable, Sendable {
    let name: String
    let sha256: String
    let size: Int
}

struct AssetRecord: Equatable, Sendable, Identifiable {
    /// Generic `assets.format` of every newly ingested Source. The instrument/container is shown
    /// from context, file suffix and the standardization outcome, not from this value.
    static let genericSourceFormat = "source_file_v1"

    let id: String
    let kind: String
    let format: String
    let status: String
    let storageRelPath: String
    let currentRevision: Int
    let sha256: String?
    let byteSize: Int64?
    let originalFilename: String?
    let liveState: String?
    let files: [AssetFileEntry]

    init(row: SQLRow) throws {
        id = row.string("asset_id") ?? ""
        kind = row.string("kind") ?? ""
        format = row.string("format") ?? ""
        status = row.string("status") ?? ""
        storageRelPath = row.string("storage_rel_path") ?? ""
        currentRevision = Int(row.int("current_revision") ?? 1)
        sha256 = row.string("sha256")
        byteSize = row.int("byte_size")
        originalFilename = row.string("original_filename")
        liveState = row.string("live_state")
        files = try AssetFileEntry.decodeList(row.string("files_json"))
    }
}

extension AssetFileEntry {
    static func decodeList(_ json: String?) throws -> [AssetFileEntry] {
        guard let json, let data = json.data(using: .utf8) else {
            throw LibraryAssetError.databaseCorrupt("files_json is missing or invalid UTF-8")
        }
        do {
            return try JSONDecoder().decode([AssetFileEntry].self, from: data)
        } catch {
            throw LibraryAssetError.databaseCorrupt("files_json is corrupt: \(error.localizedDescription)")
        }
    }

    static func encodeList(_ entries: [AssetFileEntry]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(entries)
        guard let text = String(data: data, encoding: .utf8) else {
            throw LibraryAssetError.invalidPayload("encoded files_json is not valid UTF-8")
        }
        return text
    }

    static func make(_ file: StandardizedFile) -> AssetFileEntry {
        AssetFileEntry(name: file.name, sha256: AssetHashing.sha256Hex(file.data), size: file.data.count)
    }
}

enum AssetHashing {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Identity-free digest of a file set: sorted `name=sha` lines.
    static func digest(of entries: [AssetFileEntry]) -> String {
        let text = entries.sorted { $0.name < $1.name }.map { "\($0.name)=\($0.sha256)" }.joined(separator: "\n")
        return sha256Hex(Data(text.utf8))
    }
}

struct AssetIngestResult: Codable, Equatable, Sendable {
    let sourceID: String
    let datasetIDs: [String]
    let sampleUID: String
    let datasetRevision: Int
    let reusedSource: Bool
    /// Task 7: persisted with the ingest commit. A replay returns the originally stored value
    /// (including nil for records written before this field existed), never a newly supplied one.
    var autoPlotIntent: AutoPlotIntent? = nil
    /// Task 11 P2a-2: set when this receipt is historical because a later scientific correction
    /// moved the Dataset on to this revision. `datasetRevision` stays the receipted one.
    var supersededByRevision: Int? = nil
}

struct SourceOwnershipRecord: Equatable, Sendable {
    let sampleUID: String
    let isHistorical: Bool
}

struct SampleSourceGroup: Equatable, Sendable {
    let source: AssetRecord
    let datasets: [AssetRecord]
}

struct AssetReviseResult: Codable, Equatable, Sendable {
    let datasetID: String
    let revision: Int
    let staleLiveAssetIDs: [String]
}

enum SourceAvailability: Equatable, Sendable {
    case available
    case missing
    case corrupt(String)
}

struct LoadedDataset<Dataset> {
    let revision: Int
    let dataset: Dataset
    let sourceAvailability: SourceAvailability
}

enum AssetDeletionTarget: Equatable, Sendable {
    case source(String)
    case dataset(String)
    /// A formal Plot: only the Plot is removed; its input Datasets stay.
    case plot(String)
    case attachment(String)  // a photo already in the photo Trash

    var assetID: String {
        switch self {
        case let .source(id), let .dataset(id), let .plot(id), let .attachment(id):
            return id
        }
    }
}

struct PermanentDeletionPlan: Codable, Equatable, Sendable {
    let sampleUIDs: [String]
    let assetsToDelete: [String]
    /// Number of measurement sources included in `assetsToDelete`.
    let deleteMeasurementCount: Int
    /// Assets that were candidates for this deletion (or siblings on the same source) that are kept.
    let retainedAssets: [String]
    let deleteFileCount: Int
    let retainedFileCount: Int
    /// Retained Live assets that lose an input and become stale.
    let staleLiveAssetIDs: [String]
    let fingerprint: String
    /// Number of photos (Attachments) included in `assetsToDelete`.
    var deletePhotoCount: Int = 0
}

struct PermanentDeletionResult: Codable, Equatable, Sendable {
    let sampleUIDs: [String]
    let deletedAssetIDs: [String]
    let retainedAssetIDs: [String]
}

struct AssetRecoveryReport: Equatable, Sendable {
    var recoveredOperations: [String] = []
    var abortedOperations: [String] = []
    /// Leftovers that could not be attributed to an operation; reported, never deleted.
    var unknownResidue: [String] = []
}

/// Test-only crash simulation points. A thrown error at a point behaves like a process crash:
/// the service never cleans up after it, and the next operation / reopen must recover.
enum AssetFaultPoint: Equatable, Sendable {
    case ingestAfterSourceWritten
    case ingestBeforeCommit
    case ingestAfterCommit
    case standardizeAfterWritten
    case standardizeBeforeCommit
    case standardizeAfterCommit
    case reviseAfterStaging
    case reviseAfterPublish
    case reviseAfterCommit
    case correctionBeforeCommit
    /// Inside the commit transaction, after every row of a correction was written.
    case correctionDuringCommit
    case deleteAfterPendingCommit
    case deleteAfterSampleRemoved
    case deleteAfterFile(Int)
    case plotAfterStaging
    case plotBeforeCommit
    case plotAfterCommit
    case attachmentAfterStaging
    case attachmentAfterCommit
}
