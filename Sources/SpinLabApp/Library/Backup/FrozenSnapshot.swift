import Compression
import Foundation
import SpinLabCore

/// A compressed native manifest names a version. Objects have no authority over their restore paths.
struct FrozenSnapshot {
    static let prefix = "snap-"
    static let suffix = ".zlib"
    let file: URL
    let manifest: V2BackupManifest
    let bytes: Data
    let stamp: String

    static func invalid(_ reason: String) -> V2BackupError { .verificationFailed([reason]) }

    static func stamp(of name: String) -> String? {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        let parts = name.dropFirst(prefix.count).dropLast(suffix.count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, validDigest(String(parts[1])),
              parts[0].wholeMatch(of: #/[0-9]{8}T[0-9]{9}Z/#) != nil else { return nil }
        return String(parts[0])
    }

    static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func validate(_ m: V2BackupManifest) throws {
        guard m.formatVersion == V2BackupManifest.currentFormatVersion, m.layoutVersion == 2,
              let id = m.libraryId, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw invalid("Missing Library identity or incompatible format") }
        let directories = Set(m.directories)
        var paths = Set<String>()
        for path in m.directories + m.files.map(\.path) {
            let components = path.components(separatedBy: "/")
            let parent = components.dropLast().joined(separator: "/")
            guard V2BackupTree.rootFolders.contains(components[0]),
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) }),
                  parent.isEmpty || directories.contains(parent),
                  paths.insert(path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))).inserted
            else { throw invalid("Unsafe or ambiguous snapshot path") }
        }
        let files = Set(m.files.map(\.path))
        guard files.contains("_spinlab/library_identity.json"), files.contains("_spinlab/layout_version.json"),
              m.files.allSatisfy({ $0.path.contains("/") && $0.size >= 0 && validDigest($0.sha256) })
        else { throw invalid("Incomplete snapshot entries") }
    }

    static func localFile(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_flags & UInt32(SF_DATALESS) == 0 else { throw invalid("Missing, linked or offline backup file") }
    }

    init(file: URL) throws {
        guard let stamp = Self.stamp(of: file.lastPathComponent) else { throw Self.invalid("Invalid snapshot name") }
        try Self.localFile(file)
        let hash = try V2BackupTree.sha256Hex(of: file)
        guard file.lastPathComponent == Self.prefix + stamp + "-" + hash + Self.suffix else {
            throw Self.invalid("Changed snapshot manifest")
        }
        let data = try Self.transform(Data(contentsOf: file), operation: .decompress)
        let decoded = try JSONDecoder().decode(V2BackupManifest.self, from: data)
        try Self.validate(decoded)
        self.stamp = stamp
        self.file = file
        self.bytes = data
        self.manifest = decoded
    }

    static func transform(_ data: Data, operation: FilterOperation) throws -> Data {
        let limit = 128 * 1024 * 1024
        guard data.count <= limit else { throw invalid("Manifest too large") }
        var output = Data()
        let filter = try OutputFilter(operation, using: .zlib) { block in
            if let block {
                guard output.count + block.count <= limit else { throw invalid("Manifest too large") }
                output.append(block)
            }
        }
        try filter.write(data)
        try filter.finalize()
        return output
    }

    func verifyObjects() throws {
        var seen = Set<String>()
        for row in manifest.files {
            let url = file.deletingLastPathComponent().appending(path: "obj-" + row.sha256)
            try Self.localFile(url)
            guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == row.size else { throw Self.invalid(row.path) }
            if seen.insert(row.sha256).inserted {
                guard try V2BackupTree.sha256Hex(of: url) == row.sha256 else { throw Self.invalid(row.path) }
            }
        }
    }

    func rebuild(in temporary: URL) throws -> URL {
        let root = temporary.appending(path: LibraryV2BackupService.snapshotPrefix + stamp, directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        for path in manifest.directories.sorted() {
            try fm.createDirectory(at: root.appending(path: path), withIntermediateDirectories: false)
        }
        for row in manifest.files {
            let object = file.deletingLastPathComponent().appending(path: "obj-" + row.sha256)
            try Self.localFile(object)
            // A restored Library must not inherit the frozen object's ACL, mode or file identity.
            let target = root.appending(path: row.path)
            guard copyfile(object.path, target.path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL | COPYFILE_NOFOLLOW)) == 0
            else { throw Self.invalid("Cannot rebuild " + row.path) }
        }
        try bytes.write(to: root.appending(path: V2BackupManifest.fileName), options: .withoutOverwriting)
        return root
    }
}
