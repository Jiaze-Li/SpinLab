import Foundation
import SpinLabCore

final class LibraryArchiveScanService {
    private let fileManager = FileManager.default
    private let rootURL: URL

    init(rootURL: URL? = nil) {
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let appSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            self.rootURL = AppInternalPaths.userDataDirectory(in: appSupportURL)
        }

        do {
            try fileManager.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
        } catch {
            AppLogger.shared.warning(.library, "Failed to create archive scan storage directories", metadata: [
                "path": self.rootURL.path, "error": error.localizedDescription
            ])
        }
    }

    var measurementsDirectoryURL: URL {
        rootURL.appending(path: "measurements", directoryHint: .isDirectory)
    }

    func isManagedMeasurementPath(_ path: String) -> Bool {
        normalizedPath(path).hasPrefix(measurementsDirectoryURL.standardizedFileURL.path + "/")
    }

    func clearManagedMeasurementCopies() {
        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(
                at: measurementsDirectoryURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return
        } catch {
            AppLogger.shared.warning(.library, "Failed to list managed measurement copies", metadata: [
                "path": measurementsDirectoryURL.path, "error": error.localizedDescription
            ])
            return
        }

        for url in urls {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                AppLogger.shared.warning(.library, "Failed to remove managed measurement copy", metadata: [
                    "file": url.lastPathComponent, "error": error.localizedDescription
                ])
            }
        }
    }

    private func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
