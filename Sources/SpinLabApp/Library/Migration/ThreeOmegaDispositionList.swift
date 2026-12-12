import Foundation

/// The 3ω anomaly disposition list (#322 input from #381): by Source content SHA-256, six files whose two
/// lock-in channels agree are read as 1ω only, and 107 noise-floor files are decided "not standardized".
/// The list is made from a local audit and never lives in the repository, so the tool refuses to run on
/// anything it cannot verify: a missing list, a digest that is not the recorded one, or other counts.
struct ThreeOmegaDispositionList: Equatable {
    static let oneOmegaOnlyProfileID = "threeomega_zurich_lvm_1omega_only"
    static let expectedOneOmegaOnlyCount = 6
    static let expectedDeclinedCount = 107

    enum Disposition: String, Codable, Equatable {
        case oneOmegaOnly
        case declined

        /// The value a Source's context records (`StandardizationDisposition` reads it back).
        var interpretationValue: String {
            switch self {
            case .oneOmegaOnly: return "profile:\(ThreeOmegaDispositionList.oneOmegaOnlyProfileID)"
            case .declined: return "declined"
            }
        }
    }

    struct Entry: Codable, Equatable {
        var sha256: String
        var disposition: Disposition
    }

    private struct FileFormat: Codable {
        var version: Int
        var entries: [Entry]
    }

    let dispositionBySHA256: [String: Disposition]
    let digest: String

    /// Digest of the entries only (sorted `sha256=disposition` lines), the value recorded on the issue.
    static func digest(of entries: [Entry]) -> String {
        let text = entries.map { "\($0.sha256)=\($0.disposition.rawValue)" }.sorted().joined(separator: "\n")
        return AssetHashing.sha256Hex(Data(text.utf8))
    }

    static func load(from url: URL, expectedDigest: String, fileManager: FileManager = .default) throws -> ThreeOmegaDispositionList {
        guard fileManager.fileExists(atPath: url.path) else { throw MigrationError.dispositionList("the list file is missing") }
        let file: FileFormat
        do {
            file = try JSONDecoder().decode(FileFormat.self, from: Data(contentsOf: url))
        } catch {
            throw MigrationError.dispositionList("the list cannot be read (\(error.localizedDescription))")
        }
        guard file.version == 1 else { throw MigrationError.dispositionList("unknown list version \(file.version)") }
        var table: [String: Disposition] = [:]
        for entry in file.entries {
            guard entry.sha256.count == 64, entry.sha256.allSatisfy({ $0.isHexDigit }) else {
                throw MigrationError.dispositionList("an entry is not a SHA-256")
            }
            guard table.updateValue(entry.disposition, forKey: entry.sha256) == nil else {
                throw MigrationError.dispositionList("a file appears twice")
            }
        }
        let computed = digest(of: file.entries)
        guard computed == expectedDigest.lowercased() else { throw MigrationError.dispositionList("the digest is not the recorded one") }
        let oneOmega = table.values.filter { $0 == .oneOmegaOnly }.count
        let declined = table.values.filter { $0 == .declined }.count
        guard oneOmega == expectedOneOmegaOnlyCount, declined == expectedDeclinedCount else {
            throw MigrationError.dispositionList("expected \(expectedOneOmegaOnlyCount) and \(expectedDeclinedCount) entries, found \(oneOmega) and \(declined)")
        }
        return ThreeOmegaDispositionList(dispositionBySHA256: table, digest: computed)
    }

    /// Listed files whose content is not a measurement file of `scan`. The list is made outside the app,
    /// so the migration checks it against the files it is about to migrate: every entry must be one of
    /// them, or a disposition would silently go unapplied.
    func unmatchedEntryCount(in scan: V1LibraryScan) -> Int {
        let present = Set(scan.samples.flatMap { $0.sources.map(\.sha256) })
        return dispositionBySHA256.keys.filter { !present.contains($0) }.count
    }
}

/// Whether this run needs the list. A Library without 3ω data says so explicitly; that choice is recorded.
enum DispositionListPolicy: Equatable {
    case notApplicable
    case required(url: URL, expectedDigest: String)
}
