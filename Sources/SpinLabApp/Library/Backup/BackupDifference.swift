import Foundation
import SpinLabCore

/// Compare verified versions by relative path, record identity and links. A missing path is not a deletion verdict.
struct BackupDifference: Encodable {
    struct Changes: Encodable {
        let added: [String]
        let removed: [String]
        let modified: [String]

        init(_ a: [String: String], _ b: [String: String]) {
            let old = Set(a.keys), new = Set(b.keys)
            added = new.subtracting(old).sorted()
            removed = old.subtracting(new).sorted()
            modified = old.intersection(new).filter { a[$0] != b[$0] }.sorted()
        }
    }

    private struct Version {
        let id: String
        var paths = [String: String]()
        var identities = [String: String]()

        init(_ root: URL, _ manifest: V2BackupManifest) throws {
            try FrozenSnapshot.validate(manifest)
            guard let id = manifest.libraryId, try LibraryV2BackupService.libraryID(rootURL: root) == id else {
                throw FrozenSnapshot.invalid("Missing Library identity")
            }
            self.id = id
            let library = LibraryStore()
            for folder in manifest.directories { paths[folder + "/"] = "" }
            for file in manifest.files {
                paths[file.path] = file.sha256
                let url = root.appending(path: file.path)
                let parent = url.deletingLastPathComponent()
                let key: String
                if file.path.hasPrefix("records/samples/"), SampleRecordStore.isRecord(fileName: url.lastPathComponent) {
                    let sample = try SampleRecordStore(library: library).read(in: parent)
                    key = "sample/" + (sample.sampleUID ?? sample.id)
                } else if file.path.hasPrefix("records/batches/"), BatchRecordStore.isRecord(fileName: url.lastPathComponent) {
                    key = "batch/" + (try BatchRecordStore(library: library).read(in: parent)).id
                } else { continue }
                guard identities.updateValue(file.sha256, forKey: key) == nil else {
                    throw FrozenSnapshot.invalid("Duplicate record identity")
                }
            }
            let db = LibraryAssetDatabase.databaseURL(rootURL: root)
            if FileManager.default.fileExists(atPath: db.path) {
                for (kind, query) in [
                    ("source", "SELECT asset_id,sample_uid,ownership_status FROM sample_asset_links"),
                    ("attachment", "SELECT attachment_id,sample_uid,caption,taken_at,trashed_at FROM sample_attachments")
                ] {
                    for row in try V2BackupSQLite.query(at: db, sql: query) {
                        guard let key = row[0] else { throw FrozenSnapshot.invalid("Missing asset identity") }
                        identities[kind + "/" + key] = String(decoding: try JSONEncoder().encode(row), as: UTF8.self)
                    }
                }
            }
        }
    }

    let added, removed, modified: [String]
    let possibleMoves: [String: String]
    let records: Changes

    init(before: URL, after: URL, service: LibraryV2BackupService) throws {
        let a = try service.withVerifiedVersion(before, Version.init)
        let b = try service.withVerifiedVersion(after, Version.init)
        guard a.id == b.id else { throw FrozenSnapshot.invalid("Different Libraries") }
        let files = Changes(a.paths, b.paths)
        added = files.added
        removed = files.removed
        modified = files.modified
        records = Changes(a.identities, b.identities)
        let from = Dictionary(grouping: files.removed, by: { a.paths[$0] })
        let to = Dictionary(grouping: files.added, by: { b.paths[$0] })
        var moves = [String: String]()
        for (hash, paths) in from where hash != "" && paths.count == 1 {
            if let targets = to[hash], targets.count == 1 { moves[paths[0]] = targets[0] }
        }
        possibleMoves = moves
    }
}
