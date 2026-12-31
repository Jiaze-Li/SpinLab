import Foundation
import SpinLabCore

/// WP8 — the report that stays outside both Libraries (design-11 §6.6.2-5). It holds paths and file
/// names but no measurement values; it is for this machine only and must not be committed.
struct MigrationReport: Codable, Equatable {
    var migrationID: String
    var status: String
    var startedAtUTC: String
    var appVersion: String
    var localOnlyNotice = "This report contains local paths and file names. Keep it on this machine; do not commit or share it."
    var sourceRoot: String
    var targetRoot: String
    var sourceTreeDigest: String
    var sourceFiles: [V1TreeDigest.Entry]
    var dispositionList: String
    var acceptedDecisions: [String]
    var findings: [PreflightFinding]
    var samples: [MigratedSampleMapping] = []
    var sources: [MigratedSourceMapping] = []
    var notMigrated: [String: Int] = [:]
    var differences: [String] = []

    var standardizedCount: Int { sources.filter { $0.sourceOnlyReason == nil }.count }
    var sourceOnlyCount: Int { sources.count - standardizedCount }

    static func reportURL(directory: URL, migrationID: String) -> URL { directory.appending(path: "migration_report-\(migrationID).json") }
    static func summaryURL(directory: URL, migrationID: String) -> URL { directory.appending(path: "migration_report-\(migrationID).txt") }
    static func targetManifestURL(directory: URL, migrationID: String) -> URL { directory.appending(path: "target_manifest-\(migrationID).json") }
    static func postSwitchWritesURL(directory: URL, migrationID: String) -> URL { directory.appending(path: "post_switch_writes-\(migrationID).json") }

    /// What the copy does not carry: counted by kind, so "not migrated" is a list, not a surprise.
    static func notMigratedCounts(from findings: [PreflightFinding]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for item in findings.first(where: { $0.id == "P10:unregistered" })?.items ?? [] {
            let parts = item.split(separator: "/").map(String.init)
            if parts.first == "library" { counts["library: \(parts.dropFirst().joined(separator: "/"))", default: 0] += 1; continue }
            if parts.first == "batch", parts.count > 2 { counts["batch: \(parts[2])", default: 0] += 1; continue }
            if (item as NSString).lastPathComponent == "measurement_sets.json" { counts["measurement sets", default: 0] += 1; continue }
            let category = parts.count > 3 ? parts[2] : "other sample files"
            counts[category, default: 0] += 1
        }
        return counts
    }

    func write(to directory: URL, fileManager: FileManager = .default) throws {
        try LibraryWriteLease.shared.ensureWritable(directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = LibraryJSON.encoder(.manifest)
        try AtomicFileWriter.writeInExistingDirectory(encoder.encode(self), to: Self.reportURL(directory: directory, migrationID: migrationID))
        try AtomicFileWriter.writeInExistingDirectory(Data(summaryText.utf8), to: Self.summaryURL(directory: directory, migrationID: migrationID))
    }

    var summaryText: String {
        var lines = [
            "SpinLab migration \(migrationID): \(status)", localOnlyNotice, "",
            "Samples: \(samples.count)   Sources: \(sources.count) (standardized \(standardizedCount), Source-only \(sourceOnlyCount))",
            "Findings: \(findings.filter { $0.severity == .blocking }.count) blocking, \(findings.filter { $0.severity == .warning }.count) warning, \(findings.filter { $0.severity == .info }.count) info",
            "3ω disposition list: \(dispositionList)"
        ]
        if !differences.isEmpty { lines += ["", "DIFFERENCES between source and copy:"] + differences.map { "  - \($0)" } }
        let generalUnknown = sources.filter { $0.workflowUnknownReason != nil }
        if !generalUnknown.isEmpty {
            lines += ["", "General-folder Sources without a recorded workflow (kept as Source-only / workflow unknown):"]
            for source in generalUnknown {
                let datasetNote = source.datasetIDs.isEmpty ? "no Dataset" : "\(source.datasetIDs.count) Dataset(s) from file-type adapter"
                lines.append("  - \(source.oldPath) (\(source.fileName)): kept as Source-only / workflow unknown (\(datasetNote)) — \(source.workflowUnknownReason ?? "")")
            }
        }
        if !notMigrated.isEmpty { lines += ["", "Not migrated (kept in the untouched source Library):"] + notMigrated.sorted { $0.key < $1.key }.map { "  \($0.key): \($0.value)" } }
        for finding in findings where finding.severity != .info {
            lines.append("[\(finding.severity.rawValue)] \(finding.id): \(finding.detail)")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Hash manifest of the finished copy (without the rebuilt `index/` and the SQLite side files), kept in
/// the report folder so a later rollback can list what was written after the switch.
enum MigrationTargetManifest {
    static func compute(rootURL: URL, fileManager: FileManager = .default) throws -> [V1TreeDigest.Entry] {
        let listing = try V2BackupTree.list(root: rootURL, fileManager: fileManager, includeDatabaseFiles: true)
        return try listing.files.keys.sorted().compactMap { path -> V1TreeDigest.Entry? in
            if path.hasPrefix("index/") || path == "_spinlab/migrated_to.json" || path == "_spinlab/migration_in_progress.json" || path.hasSuffix("library.sqlite-wal") || path.hasSuffix("library.sqlite-shm") { return nil }
            return V1TreeDigest.Entry(path: path, size: listing.files[path]?.size ?? 0, sha256: try V2BackupTree.sha256Hex(of: rootURL.appending(path: path)))
        }
    }

    static func changes(since baseline: [V1TreeDigest.Entry], now: [V1TreeDigest.Entry]) -> [String] {
        let old = Dictionary(uniqueKeysWithValues: baseline.map { ($0.path, $0) })
        let new = Dictionary(uniqueKeysWithValues: now.map { ($0.path, $0) })
        return Set(old.keys).union(new.keys).sorted().compactMap { path in
            switch (old[path], new[path]) {
            case (nil, _?): return "added: \(path)"
            case (_?, nil): return "removed: \(path)"
            case let (before?, after?) where before != after: return "changed: \(path)"
            default: return nil
            }
        }
    }
}
