import Foundation
import SpinLabCore

/// File and JSON read/cleanup helpers that report failures instead of silently discarding them.
enum LibraryAssetIOHelpers {
    static func decodeChannelIDs(_ json: String?, context: String) -> [String] {
        guard let json, let data = json.data(using: .utf8) else { return [] }
        do {
            return try JSONDecoder().decode([String].self, from: data)
        } catch {
            AppLogger.shared.warning(.library, "Failed to decode channel IDs", metadata: [
                "context": context, "error": error.localizedDescription
            ])
            return []
        }
    }

    static func checkStoredCopyAttributes(
        at url: URL, expectedSize: Int64?, fileManager: FileManager, sourceID: String
    ) -> String? {
        do {
            let attrs = try fileManager.attributesOfItem(atPath: url.path)
            if let expectedSize, let actual = attrs[.size] as? NSNumber, actual.int64Value != expectedSize {
                return "the stored copy has the wrong size"
            }
            return nil
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return "the stored copy is missing"
        } catch {
            AppLogger.shared.warning(.library, "Failed to inspect stored source copy attributes", metadata: [
                "sourceID": sourceID, "path": url.path, "error": error.localizedDescription
            ])
            return "the stored copy could not be inspected: \(error.localizedDescription)"
        }
    }

    static func readVerifiedPlotFile(at url: URL, name: String) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw LibraryAssetError.datasetCorrupt("plot file '\(name)' is missing or unreadable: \(error.localizedDescription)")
        }
    }

    static func decodePlotLocatorChannels(_ json: String?, plotID: String, datasetID: String) -> [String]? {
        guard let json else { return nil }
        do {
            return try JSONDecoder().decode([String].self, from: Data(json.utf8))
        } catch {
            AppLogger.shared.warning(.library, "Failed to decode plot input channel locator", metadata: [
                "plotID": plotID, "datasetID": datasetID, "error": error.localizedDescription
            ])
            return nil
        }
    }

    static func decodeDatasetLocatorChannels(_ json: String?, datasetID: String) throws -> [String] {
        guard let json else { return [] }
        do {
            return try JSONDecoder().decode([String].self, from: Data(json.utf8))
        } catch {
            throw LibraryAssetError.datasetCorrupt("dataset '\(datasetID)' has an unreadable channel locator: \(error.localizedDescription)")
        }
    }

    static func readSourceModificationTime(at url: URL, fileManager: FileManager) -> String? {
        do {
            return (try fileManager.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
                .map { ISO8601DateFormatter().string(from: $0) }
        } catch {
            AppLogger.shared.warning(.library, "Failed to read source file modification date", metadata: [
                "path": url.path, "error": error.localizedDescription
            ])
            return nil
        }
    }

    static func readVerifiedSourceData(at url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw LibraryAssetError.sourceUnavailable("the stored copy is unreadable: \(error.localizedDescription)")
        }
    }

    static func readAssetData(at url: URL, name: String) throws -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw LibraryAssetError.datasetCorrupt("file '\(name)' is missing or unreadable: \(error.localizedDescription)")
        }
    }

    static func removeWriterTemps(in dirURL: URL, fileManager: FileManager) {
        let entries: [String]
        do {
            entries = try fileManager.contentsOfDirectory(atPath: dirURL.path)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return
        } catch {
            AppLogger.shared.warning(.library, "Failed to list directory for writer temp cleanup", metadata: [
                "path": dirURL.path, "error": error.localizedDescription
            ])
            return
        }
        for entry in entries where entry.hasPrefix(".spinlab-tmp-") {
            let tempURL = dirURL.appending(path: entry, directoryHint: .notDirectory)
            do {
                try fileManager.removeItem(at: tempURL)
            } catch {
                AppLogger.shared.warning(.library, "Failed to remove writer temp file", metadata: [
                    "path": tempURL.path, "error": error.localizedDescription
                ])
            }
        }
    }

    static func removeEmptyAssetDirectory(at url: URL, fileManager: FileManager) -> Bool {
        guard fileManager.fileExists(atPath: url.path) else { return true }
        let entries: [String]
        do {
            entries = try fileManager.contentsOfDirectory(atPath: url.path)
        } catch {
            AppLogger.shared.warning(.library, "Failed to list asset directory during cleanup", metadata: [
                "path": url.path, "error": error.localizedDescription
            ])
            return false
        }
        let remaining = entries.filter { $0 != ".DS_Store" }
        guard remaining.isEmpty else { return false }
        do {
            try fileManager.removeItem(at: url)
            return true
        } catch {
            AppLogger.shared.warning(.library, "Failed to remove empty asset directory", metadata: [
                "path": url.path, "error": error.localizedDescription
            ])
            return false
        }
    }
}
