import Foundation

package final class AuditLogger {
    package nonisolated(unsafe) static let shared = AuditLogger()

    private let fileManager: FileManager
    private let appSupportLogURL: URL
    private let maxLogFileBytes: Int
    private let lock = NSLock()
    private let encoder = JSONEncoder()

    package init(
        fileManager: FileManager = .default,
        appSupportBaseURL: URL? = nil,
        maxLogFileBytes: Int = 1_048_576
    ) {
        self.fileManager = fileManager
        self.maxLogFileBytes = maxLogFileBytes
        encoder.outputFormatting = [.sortedKeys]

        let appSupportURL = appSupportBaseURL
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        // An explicit base keeps the historical <base>/SpinLab layout; only the real default
        // location is redirected while tests run.
        let userDataURL = appSupportBaseURL == nil
            ? AppInternalPaths.userDataDirectory(in: appSupportURL)
            : appSupportURL.appending(path: "SpinLab", directoryHint: .isDirectory)
        let logDirectory = userDataURL
            .appending(path: "logs", directoryHint: .isDirectory)
        try? fileManager.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        appSupportLogURL = logDirectory.appending(path: "import_audit.log", directoryHint: .notDirectory)
    }

    /// Writes to the App Support mirror and, when a Library is open, to `<Library Root>/Logs`.
    package func logImportEvent(_ event: AuditEvent, libraryRootURL: URL?) {
        guard let libraryRootURL else {
            write(event: event, to: [appSupportLogURL])
            return
        }
        let libraryLogURL = libraryRootURL
            .appending(path: "Logs", directoryHint: .isDirectory)
            .appending(path: "import_audit.log", directoryHint: .notDirectory)
        write(event: event, to: [appSupportLogURL, libraryLogURL])
    }

    package func readLines(at url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            return []
        }
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }

    package func logRuleWriteEvent(
        action: String,
        result: String,
        sourceFilePath: String,
        metadata: [String: String]
    ) {
        let event = AuditEvent(
            eventID: UUID().uuidString,
            timestamp: ISO8601DateFormatter().string(from: Date()),
            action: action,
            sourceFileName: URL(fileURLWithPath: sourceFilePath).lastPathComponent,
            sourceFilePath: sourceFilePath,
            targetDrawers: [],
            result: result,
            metadata: metadata
        )
        write(event: event, to: [appSupportLogURL])
    }

    private func write(event: AuditEvent, to urls: [URL]) {
        guard let data = try? encoder.encode(event),
              let line = String(data: data, encoding: .utf8)?.appending("\n").data(using: .utf8) else {
            return
        }

        lock.lock()
        defer { lock.unlock() }

        for url in urls {
            do {
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try rotateIfNeeded(logURL: url)
                if fileManager.fileExists(atPath: url.path) {
                    let handle = try FileHandle(forWritingTo: url)
                    _ = try handle.seekToEnd()
                    try handle.write(contentsOf: line)
                    try handle.close()
                } else {
                    try line.write(to: url, options: .atomic)
                }
            } catch {
                AppLogger.shared.warning(
                    .import,
                    "Import audit log write failed",
                    metadata: [
                        "logPath": url.path,
                        "reason": error.localizedDescription
                    ]
                )
            }
        }
    }

    /// A full log moves to the next numbered archive (`import_audit.log.1` is the oldest); archives are never
    /// replaced or deleted, so the whole history stays.
    private func rotateIfNeeded(logURL: URL) throws {
        guard fileManager.fileExists(atPath: logURL.path) else {
            return
        }
        let attributes = try fileManager.attributesOfItem(atPath: logURL.path)
        guard let fileSize = attributes[.size] as? NSNumber,
              fileSize.intValue >= maxLogFileBytes else {
            return
        }
        try fileManager.moveItem(at: logURL, to: nextArchiveURL(for: logURL))
    }

    private func nextArchiveURL(for logURL: URL) throws -> URL {
        let directory = logURL.deletingLastPathComponent()
        let prefix = logURL.lastPathComponent + "."
        let highest = try fileManager.contentsOfDirectory(atPath: directory.path)
            .compactMap { name in name.hasPrefix(prefix) ? Int(name.dropFirst(prefix.count)) : nil }
            .max() ?? 0
        return directory.appending(path: prefix + String(max(highest, 0) + 1), directoryHint: .notDirectory)
    }
}
