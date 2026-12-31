import Darwin
import Foundation

package struct AtomicWriteEntry: Sendable {
    package var destinationURL: URL
    package var data: Data

    package init(
        destinationURL: URL,
        data: Data
    ) {
        self.destinationURL = destinationURL
        self.data = data
    }
}

package protocol AtomicFileWritingCapability {
    func commit(_ entries: [AtomicWriteEntry]) throws
    func write(_ data: Data, to destinationURL: URL) throws
}

package struct AtomicFileWriter: AtomicFileWritingCapability {
    private let fileManager: FileManager

    package init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    /// Replace one file without recreating a removed Sample or Batch folder.
    /// Foundation preserves the single-file callers' error and replacement semantics.
    package static func writeInExistingDirectory(_ data: Data, to url: URL) throws {
        try LibraryWriteLease.shared.ensureWritable(url)
        try data.write(to: url, options: .atomic)
    }

    package func write(_ data: Data, to destinationURL: URL) throws {
        try commit([AtomicWriteEntry(destinationURL: destinationURL, data: data)])
    }

    package func commit(_ entries: [AtomicWriteEntry]) throws {
        if entries.isEmpty {
            return
        }
        for entry in entries { try LibraryWriteLease.shared.ensureWritable(entry.destinationURL) }

        struct PreparedEntry {
            var temporaryURL: URL
            var destinationURL: URL
            var parentURL: URL
        }

        var prepared: [PreparedEntry] = []
        do {
            for entry in entries {
                let parentURL = entry.destinationURL.deletingLastPathComponent()
                try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)

                let temporaryURL = parentURL.appending(path: ".spinlab-tmp-\(UUID().uuidString)", directoryHint: .notDirectory)
                try entry.data.write(to: temporaryURL)
                try syncFile(at: temporaryURL)
                prepared.append(PreparedEntry(temporaryURL: temporaryURL, destinationURL: entry.destinationURL, parentURL: parentURL))
            }

            for item in prepared {
                if fileManager.fileExists(atPath: item.destinationURL.path) {
                    _ = try fileManager.replaceItemAt(item.destinationURL, withItemAt: item.temporaryURL)
                } else {
                    try fileManager.moveItem(at: item.temporaryURL, to: item.destinationURL)
                }
                try syncDirectory(at: item.parentURL)
            }
        } catch {
            for item in prepared where fileManager.fileExists(atPath: item.temporaryURL.path) {
                try? fileManager.removeItem(at: item.temporaryURL)
            }
            throw AppError.io("Atomic write failed: \(error.localizedDescription)")
        }
    }

    /// Creates `destinationURL` whole, or leaves it alone when that name is taken. True when this call made the file; false
    /// when it was there already or somebody else, in this process or another one, made it first. Nobody ever sees a
    /// half-written file, and an existing one is never replaced.
    package func createIfAbsent(_ data: Data, at destinationURL: URL, permissions: mode_t) throws -> Bool {
        try LibraryWriteLease.shared.ensureWritable(destinationURL)
        let parentURL = destinationURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
        let temporaryURL = parentURL.appending(path: ".spinlab-tmp-\(UUID().uuidString)", directoryHint: .notDirectory)
        // Made with its final permissions, so a private file is private from its first byte.
        let descriptor = open(temporaryURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, permissions)
        guard descriptor >= 0 else {
            throw AppError.io("Could not create \(destinationURL.lastPathComponent): \(String(cString: strerror(errno)))")
        }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            switch Self.renameWithoutReplacing(temporaryURL, to: destinationURL) {
            case .renamed:
                try syncDirectory(at: parentURL)
                return true
            case .nameTaken:
                try fileManager.removeItem(at: temporaryURL)
                return false
            case .otherVolume:
                throw AppError.io("Could not create \(destinationURL.lastPathComponent): its folder is on another volume than its copy.")
            case let .failed(reason):
                throw AppError.io("Could not create \(destinationURL.lastPathComponent): \(reason)")
            }
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            throw error
        }
    }

    package enum RenameResult: Equatable {
        case renamed
        case nameTaken
        /// The two places are not on one volume, so a rename cannot join them. Nothing was changed.
        case otherVolume
        case failed(String)
    }

    /// An atomic rename that refuses to replace an existing name (macOS `renamex_np` with `RENAME_EXCL`).
    package static func renameWithoutReplacing(_ from: URL, to: URL) -> RenameResult {
        let status = from.withUnsafeFileSystemRepresentation { fromPath in
            to.withUnsafeFileSystemRepresentation { toPath -> Int32 in
                guard let fromPath, let toPath else { return -1 }
                return renamex_np(fromPath, toPath, UInt32(RENAME_EXCL))
            }
        }
        if status == 0 { return .renamed }
        if errno == EEXIST { return .nameTaken }
        if errno == EXDEV { return .otherVolume }
        return .failed(String(cString: strerror(errno)))
    }

    private func syncFile(at url: URL) throws {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else {
            throw AppError.io("open() failed for file: \(url.path)")
        }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else {
            throw AppError.io("fsync() failed for file: \(url.path)")
        }
    }

    private func syncDirectory(at url: URL) throws {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else {
            throw AppError.io("open() failed for directory: \(url.path)")
        }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else {
            throw AppError.io("fsync() failed for directory: \(url.path)")
        }
    }
}
