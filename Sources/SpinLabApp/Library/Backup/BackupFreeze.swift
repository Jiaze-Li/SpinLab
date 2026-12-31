import Foundation

/// The ordered batch boundary with ArchiveLock. The last item publishes the version.
struct BackupFreeze {
    struct Item: Encodable {
        let source: String
        let name: String
        let sha256: String
    }

    var verify: (URL) throws -> Void
    var publish: (URL, [Item]) throws -> Void
}

extension BackupFreeze {
    private struct Registration: Decodable { let path: String }

    static func installed(
        in directory: URL,
        registry: URL = URL(fileURLWithPath: "/Library/ArchiveLock/frozen.json"),
        tool: URL = URL(fileURLWithPath: "/Library/ArchiveLock/archive-lock")
    ) throws -> Self? {
        var info = stat()
        let registered: [Registration]
        if lstat(registry.path, &info) == 0 {
            registered = try JSONDecoder().decode([Registration].self, from: Data(contentsOf: registry))
        } else if errno == ENOENT {
            registered = []
        } else {
            throw V2BackupError.incomplete("Cannot read ArchiveLock registration")
        }
        let path = directory.standardizedFileURL.path
        let resolved = directory.resolvingSymlinksInPath().path
        guard registered.contains(where: { $0.path == path || $0.path == resolved }) else {
            if FileManager.default.fileExists(atPath: path) {
                let names = try FileManager.default.contentsOfDirectory(atPath: path)
                guard !names.contains(where: { $0.hasPrefix(FrozenSnapshot.prefix) || $0.hasPrefix("obj-") }) else {
                    throw V2BackupError.incomplete("ArchiveLock registration missing for frozen content")
                }
            }
            return nil
        }
        return Self(verify: { try run(tool, root: $0, items: nil) },
                    publish: { try run(tool, root: $0, items: $1) })
    }

    private static func run(_ tool: URL, root: URL, items: [Item]?) throws {
        let process = Process()
        process.executableURL = tool
        process.arguments = [items == nil ? "verify" : "freeze", root.standardizedFileURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let request = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        if let items {
            let data = try JSONEncoder().encode(items)
            guard data.count <= 32 * 1024 * 1024 else {
                throw V2BackupError.incomplete("Freeze request exceeds ArchiveLock’s 32 MiB limit")
            }
            try data.write(to: request, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: request) }
            process.standardInput = try FileHandle(forReadingFrom: request)
        }
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        guard done.wait(timeout: .now() + 900) == .success else {
            process.terminate()
            throw V2BackupError.incomplete("ArchiveLock timed out. Freeze unconfirmed")
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw V2BackupError.incomplete("ArchiveLock could not confirm local protection")
        }
    }
}
