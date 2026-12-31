import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// Exercise real snapshots, substituting only for the privileged filesystem boundary.
@Suite("Frozen Library backups", .isolatedWriteLease, .serialized)
struct FrozenBackupTests {
    typealias F = V2BackupFixture
    let fm = FileManager.default

    private func configured(_ f: F) throws -> LibraryV2BackupService {
        _ = try LibraryIdentityService.ensureLibraryId(rootURL: f.root, libraryStore: f.env.s.store)
        try fm.createDirectory(at: f.backups, withIntermediateDirectories: true)
        let service = f.service
        service.freeze = BackupFreeze(verify: { root in
            #expect(root.path == f.backups.path)
        }, publish: { root, items in
            #expect(items.last?.name.hasPrefix("snap-") == true)
            for item in items {
                let data = try Data(contentsOf: URL(fileURLWithPath: item.source))
                let file = root.appending(path: item.name)
                if !fm.fileExists(atPath: file.path) { try data.write(to: file, options: .withoutOverwriting) }
                #expect(try V2BackupTree.sha256Hex(of: file) == item.sha256)
            }
        })
        return service
    }

    @Test("A changed path adds just a manifest and each version restores its own names")
    func frozenHistory() throws {
        let f = try F.make(); defer { f.cleanup() }
        let service = try configured(f)
        let old = f.root.appending(path: "records/old.txt")
        try Data("unique note".utf8).write(to: old)
        let first = try service.sync(rootURL: f.root, backupDirectory: f.backups)
        let names = f.names(in: f.backups)
        let snapshot = try #require(names.first { $0.hasPrefix("snap-") })
        #expect(names.allSatisfy { $0.hasPrefix("obj-") || $0 == snapshot })
        #expect(first == .frozen(f.backups.appending(path: snapshot)))
        var settings = LibrarySettings.default
        settings.backupPath = f.backups.path
        settings.rootPath = f.root.path
        #expect(LibraryBackupEntry.lastBackup(settings: settings) == nil)
        let check = LibraryBackupEntry.Check(root: f.root.path, version: f.backups.appending(path: snapshot), time: Date())
        #expect(LibraryBackupEntry.lastBackup(settings: settings, confirmed: check) == check.time)
        _ = try service.sync(rootURL: f.root, backupDirectory: f.backups)
        #expect(f.names(in: f.backups) == names)
        try fm.moveItem(at: old, to: f.root.appending(path: "records/new.txt"))
        _ = try service.sync(rootURL: f.root, backupDirectory: f.backups)
        let extra = Set(f.names(in: f.backups)).subtracting(names)
        try #require(extra.count == 1 && extra.first?.hasPrefix("snap-") == true)
        let after = try #require(extra.first)
        let diff = try LibraryMigrationRunner.execute(
            mode: "--compare-v2-backups", arguments: ["--compare-v2-backups", "--before", f.backups.appending(path: snapshot).path,
                                                       "--after", f.backups.appending(path: after).path],
            environment: .init(isolation: nil))
        let changes = try #require(try JSONSerialization.jsonObject(with: Data(diff.utf8)) as? [String: Any])
        #expect(changes["added"] as? [String] == ["records/new.txt"])
        #expect(changes["removed"] as? [String] == ["records/old.txt"])
        #expect(changes["possibleMoves"] as? [String: String] == ["records/old.txt": "records/new.txt"])
        let store = LibrarySettingsStore(settingsURL: f.base.appending(path: "settings.json"))
        try store.save(settings)
        let alias = f.base.appending(path: "alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: f.root)
        for parent in [alias, f.root, f.backups] {
            let target = parent.appending(path: "nested")
            let restore = ["--restore-v2-backup", "--backup", f.backups.appending(path: snapshot).path, "--target", target.path]
            for args in [restore, restore + ["--file", "records/old.txt"]] {
                #expect(throws: (any Error).self) {
                    try LibraryMigrationRunner.execute(mode: args[0], arguments: args, environment: .init(settingsStore: store, isolation: nil))
                }
                #expect(!fm.fileExists(atPath: target.path))
            }
        }
        let exported = f.base.appending(path: "export.txt")
        let args = ["--restore-v2-backup", "--backup", f.backups.appending(path: snapshot).path,
                    "--file", "records/old.txt", "--target", exported.path]
        _ = try LibraryMigrationRunner.execute(mode: args[0], arguments: args, environment: .init(isolation: nil))
        #expect(try Data(contentsOf: exported) == Data("unique note".utf8))
        try Data("edited".utf8).write(to: exported)
        #expect(throws: (any Error).self) {
            try LibraryMigrationRunner.execute(mode: args[0], arguments: args, environment: .init(isolation: nil))
        }
        #expect(try Data(contentsOf: exported) == Data("edited".utf8))
        for (key, file) in [(snapshot, "old.txt"), (after, "new.txt")] {
            let dest = f.base.appending(path: "restore-" + file)
            _ = try LibraryMigrationRunner.execute(
                mode: "--restore-v2-backup", arguments: ["--restore-v2-backup", "--backup", f.backups.appending(path: key).path,
                                                       "--target", dest.path], environment: .init(isolation: nil))
            #expect(try String(contentsOf: dest.appending(path: "records/" + file), encoding: .utf8) == "unique note")
        }
    }

    @Test("Only a registered folder uses the fixed freeze command and a missing confirmation cannot become plain success")
    func registration() throws {
        let f = try F.make(); defer { f.cleanup() }
        _ = try configured(f)
        let registry = f.base.appending(path: "registry")
        let tool = f.base.appending(path: "tool")
        let request = f.base.appending(path: "request")
        let program = """
        #!/bin/sh
        test "$2" = "\(f.backups.path)" || exit 20
        if test "$1" = verify; then exit 0; fi
        test "$1" = freeze || exit 21
        cat > "\(request.path)"
        exit 1
        """
        try Data(program.utf8).write(to: tool)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        try JSONEncoder().encode([["path": f.backups.path]]).write(to: registry)
        #expect(try BackupFreeze.installed(in: f.root, registry: registry, tool: tool) == nil)
        let service = f.service
        let installed = try BackupFreeze.installed(in: f.backups, registry: registry, tool: tool)
        try #require(installed != nil)
        service.freeze = installed
        #expect(throws: (any Error).self) { try service.sync(rootURL: f.root, backupDirectory: f.backups) }
        let items = try JSONDecoder().decode([[String: String]].self, from: Data(contentsOf: request))
        #expect(items.last?["name"]?.hasPrefix("snap-") == true)
        #expect(items.allSatisfy { Set($0.keys) == ["source", "name", "sha256"] })
        #expect(f.names(in: f.backups).isEmpty)
    }
    @Test("A lost confirmation cannot produce false success. Retry reuses intact contents and corruption blocks all affected restores")
    func retryAndDamage() throws {
        let f = try F.make(); defer { f.cleanup() }
        let service = try configured(f)
        let client = try #require(service.freeze)
        let note = f.root.appending(path: "records/note.txt")
        try Data("shared".utf8).write(to: note)
        let key = try V2BackupTree.sha256Hex(of: note)
        service.freeze = BackupFreeze(verify: client.verify, publish: { url, items in
            try client.publish(url, items)
            throw F.T.Crash()
        })
        #expect(throws: F.T.Crash.self) { try service.sync(rootURL: f.root, backupDirectory: f.backups) }
        let names = f.names(in: f.backups)
        let retry = f.service
        retry.freeze = client
        let saved = try #require(retry.listBackups(in: f.backups).first)
        #expect(try retry.sync(rootURL: f.root, backupDirectory: f.backups) == .unchangedFrozen(saved))
        #expect(names == f.names(in: f.backups))
        try fm.createDirectory(at: f.root.appending(path: "records/empty"), withIntermediateDirectories: false)
        _ = try retry.sync(rootURL: f.root, backupDirectory: f.backups)
        let versions = retry.listBackups(in: f.backups)
        try #require(versions.count == 2)
        let target = f.base.appending(path: "rejected")
        try Data("broken".utf8).write(to: f.backups.appending(path: "obj-" + key))
        #expect(throws: V2BackupError.self) { try retry.sync(rootURL: f.root, backupDirectory: f.backups) }
        for version in versions {
            #expect(throws: V2BackupError.self) { try retry.restore(backupURL: version, to: target) }
            #expect(!fm.fileExists(atPath: target.path))
        }
        #expect(retry.listBackups(in: f.backups) == versions)
    }

    @Test("A symbolic link, a wrong identity or a failed lock check never publishes a version")
    func refuseInvalidInput() throws {
        let f = try F.make(); defer { f.cleanup() }
        let service = try configured(f)
        _ = try service.sync(rootURL: f.root, backupDirectory: f.backups)
        let before = f.names(in: f.backups)
        let alias = f.root.appending(path: "records/alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: f.root.appending(path: "_spinlab/layout_version.json"))
        #expect(throws: V2BackupError.self) { try service.sync(rootURL: f.root, backupDirectory: f.backups) }
        try fm.removeItem(at: alias)
        let identity = LibraryIdentityService.fileURL(rootURL: f.root)
        try JSONEncoder().encode(["libraryId": "different"]).write(to: identity)
        #expect(throws: V2BackupError.self) { try service.sync(rootURL: f.root, backupDirectory: f.backups) }
        service.freeze?.verify = { _ in throw F.T.Crash() }
        #expect(throws: F.T.Crash.self) { try service.sync(rootURL: f.root, backupDirectory: f.backups) }
        #expect(before == f.names(in: f.backups))
    }
}
