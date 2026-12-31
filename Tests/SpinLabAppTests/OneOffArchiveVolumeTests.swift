import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("OneOffArchiveVolume", .serialized)
struct OneOffArchiveVolumeTests {
    @discardableResult private static func sh(_ command: String) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: "/bin/bash"); p.arguments = ["-c", command + " 2>&1"]; p.standardOutput = out
        try p.run(); let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        print("[oneoff] \(command) -> \(p.terminationStatus) \(text)")
        try #require(p.terminationStatus == 0, "\(text)")
        return text
    }
    private static func sha(_ t: String) -> String { AssetHashing.sha256Hex(Data(t.utf8)) }

    @Test("a real other volume") func otherVolume() throws {
        let work = try makeTestInputFolder("oneoff-volume")
        let mount = work.appending(path: "mnt").path
        try Data("new".utf8).write(to: work.appending(path: "new.csv"))
        try Self.sh("hdiutil create -size 20m -fs APFS -volname T '\(work.path)/t.dmg' && mkdir '\(mount)' && hdiutil attach -nobrowse -mountpoint '\(mount)' '\(work.path)/t.dmg'")
        defer { _ = try? Self.sh("hdiutil detach -force '\(mount)'") }
        let probe = work.appending(path: "probe"); try Data("p".utf8).write(to: probe)
        #expect(AtomicFileWriter.renameWithoutReplacing(probe, to: URL(filePath: mount).appending(path: "probe")) == .otherVolume)
        let writer = InboxAgentArchiveWriter(archiveRoot: URL(filePath: mount))
        #expect(writer.add(source: work.appending(path: "new.csv"), expectedSHA256: Self.sha("new"), at: "a/new.csv") == .added)
        #expect(try Self.sh("ls -A '\(mount)/a'") == "new.csv\n")
    }

    @Test("root-owned archive with the lock's full rule") func rootOwned() throws {
        let work = try makeTestInputFolder("oneoff-root")
        let archive = work.appending(path: "archive")
        try Data("new".utf8).write(to: work.appending(path: "new.csv"))
        try Self.sh("mkdir '\(archive.path)' && echo old > '\(archive.path)/old.csv' && sudo -n chown -R root:wheel '\(archive.path)' && sudo -n chmod 755 '\(archive.path)' && sudo -n chmod 444 '\(archive.path)/old.csv' && sudo -n chmod +a 'everyone deny delete,delete_child,file_inherit,directory_inherit' '\(archive.path)' && sudo -n chmod +a 'staff allow list,add_file,search,add_subdirectory,readattr,readextattr,readsecurity,directory_inherit' '\(archive.path)'; id; ls -lae '\(archive.path)'")
        defer { _ = try? Self.sh("sudo -n rm -rf '\(archive.path)' || (sudo -n chmod -RN '\(archive.path)'; sudo -n rm -rf '\(archive.path)')") }
        let writer = InboxAgentArchiveWriter(archiveRoot: archive)
        #expect(writer.add(source: work.appending(path: "new.csv"), expectedSHA256: Self.sha("new"), at: "new.csv") == .added)
        #expect(writer.add(source: work.appending(path: "new.csv"), expectedSHA256: Self.sha("new"), at: "3w/x/new.csv") == .added)
        #expect(writer.add(source: work.appending(path: "new.csv"), expectedSHA256: Self.sha("new"), at: "old.csv") == .conflict)
        #expect(throws: (any Error).self) { try FileManager.default.removeItem(at: archive.appending(path: "new.csv")) }
        #expect(throws: (any Error).self) { try FileManager.default.moveItem(at: archive.appending(path: "old.csv"), to: archive.appending(path: "x.csv")) }
        #expect(try Self.sh("cd '\(archive.path)' && find . -type f | sort") == "./3w/x/new.csv\n./new.csv\n./old.csv\n")
        try Self.sh("ls -laeR '\(archive.path)'")
    }

    @Test("instrument files of the repository, into a locked archive and onto another volume, byte for byte") func realFiles() throws {
        let data = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "TestData")
        let files = (FileManager.default.enumerator(at: data, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { ["lvm", "dat"].contains($0.pathExtension) }
        try #require(files.count == 6)
        let work = try makeTestInputFolder("oneoff-real")
        let input = work.appending(path: "in"), archive = work.appending(path: "archive"), mount = work.appending(path: "mnt")
        try Self.sh("mkdir '\(input.path)' '\(archive.path)' '\(mount.path)' && sudo -n chown root:wheel '\(archive.path)' && sudo -n chmod 755 '\(archive.path)' && sudo -n chmod +a 'everyone deny delete,delete_child,file_inherit,directory_inherit' '\(archive.path)' && sudo -n chmod +a 'staff allow list,add_file,search,add_subdirectory,readattr,readextattr,readsecurity,directory_inherit' '\(archive.path)' && hdiutil create -size 20m -fs APFS -volname R '\(work.path)/r.dmg' && hdiutil attach -nobrowse -mountpoint '\(mount.path)' '\(work.path)/r.dmg'")
        defer { _ = try? Self.sh("hdiutil detach -force '\(mount.path)'; sudo -n chmod -RN '\(archive.path)'; sudo -n rm -rf '\(archive.path)'") }
        for file in files {
            let original = try Data(contentsOf: file), copy = input.appending(path: file.lastPathComponent)
            try original.write(to: copy)
            for root in [archive, mount] {
                let writer = InboxAgentArchiveWriter(archiveRoot: root)
                #expect(writer.add(source: copy, expectedSHA256: AssetHashing.sha256Hex(original), at: "t/s/0deg/\(file.lastPathComponent)") == .added)
                #expect(try Data(contentsOf: root.appending(path: "t/s/0deg/\(file.lastPathComponent)")) == original)
            }
            #expect(try Data(contentsOf: copy) == original)
        }
        #expect(try Self.sh("ls -A '\(archive.path)/t/s/0deg' | wc -l | tr -d ' '") == "6\n")
        #expect(try Self.sh("ls -A '\(mount.path)/t/s/0deg' | wc -l | tr -d ' '") == "6\n")
    }
}
