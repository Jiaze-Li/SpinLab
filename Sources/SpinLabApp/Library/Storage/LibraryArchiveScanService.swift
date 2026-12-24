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
            fputs("[LibraryArchiveScanService] Failed to create storage directories: \(error.localizedDescription)\n", stderr)
        }
    }

    var measurementsDirectoryURL: URL {
        rootURL.appending(path: "measurements", directoryHint: .isDirectory)
    }

    func isManagedMeasurementPath(_ path: String) -> Bool {
        normalizedPath(path).hasPrefix(measurementsDirectoryURL.standardizedFileURL.path + "/")
    }

    func clearManagedMeasurementCopies() {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: measurementsDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for url in urls {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                fputs("[LibraryArchiveScanService] Failed to remove managed copy at \(url.lastPathComponent): \(error.localizedDescription)\n", stderr)
            }
        }
    }

    private func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
