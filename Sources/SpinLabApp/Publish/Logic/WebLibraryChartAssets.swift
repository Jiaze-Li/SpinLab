import CryptoKit
import Foundation
import SQLite3

/// Reads ready Plot assets and live Dataset revisions from `_spinlab/library.sqlite` (read-only) for Web Library export.
enum WebLibraryChartAssets {
    static let imageExtensions: Set<String> = [".png", ".jpg", ".jpeg", ".webp", ".gif", ".svg"]
    static let warnChartBytes: Int64 = 200 * 1024 * 1024
    static let failChartBytes: Int64 = 500 * 1024 * 1024
    static let warnImageBytes: Int64 = 5 * 1024 * 1024
    static let failImageBytes: Int64 = 20 * 1024 * 1024
    static let warnImageCount = 2000
    static let failImageCount = 5000

    struct ActiveChartSource: Equatable, Sendable {
        var sampleKey: String?
        var sourceFile: String
        var sourceRelpath: String
        var sourceURL: URL
    }

    struct AssetRecord: Equatable, Sendable {
        var assetKey: String
        var url: String
        var sampleKey: String?
        var sourceFile: String
        var sizeBytes: Int64
        var sourceRelpath: String
        var sourceURL: URL
        var destinationURL: URL
    }

    struct LiveDatasetRevision: Equatable, Sendable {
        var revision: Int
        var status: String
    }

    // A Plot's Samples are derived, never stored (spec 03 K5): Plot -> input Datasets -> Source -> active Sample ownership.
    private static let plotSamplesSQL = """
    WITH RECURSIVE inputs(dataset_id) AS (
        SELECT upstream_asset_id FROM asset_dependencies
        WHERE consumer_asset_id = ? AND dependency_kind IN ('live_input', 'snapshot_input')
        UNION
        SELECT d.upstream_asset_id FROM asset_dependencies d JOIN inputs ON d.consumer_asset_id = inputs.dataset_id
        WHERE d.dependency_kind IN ('live_input', 'snapshot_input')
    )
    SELECT DISTINCT l.sample_uid FROM inputs
    JOIN asset_dependencies s ON s.consumer_asset_id = inputs.dataset_id AND s.dependency_kind = 'dataset_source'
    JOIN sample_asset_links l ON l.asset_id = s.upstream_asset_id AND l.ownership_status = 'active'
    ORDER BY l.sample_uid
    """

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func shortHash(_ value: String) -> String {
        String(sha256Hex(of: Data(value.utf8)).prefix(16))
    }

    static func safeSlug(_ value: String) -> String {
        let mapped = value.map { ch -> Character in
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" { return ch }
            return "_"
        }
        let cleaned = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return cleaned.isEmpty ? "item" : cleaned
    }

    /// Reads live Dataset revisions from `_spinlab/library.sqlite` in read-only mode; nil when absent.
    static func loadLiveDatasetRevisions(libraryRoot: URL) -> [String: LiveDatasetRevision]? {
        let dbURL = libraryRoot.appending(path: "_spinlab/library.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "SELECT asset_id, current_revision, status FROM assets WHERE kind = 'dataset';"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        var revisions: [String: LiveDatasetRevision] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idPtr = sqlite3_column_text(stmt, 0),
                  let statusPtr = sqlite3_column_text(stmt, 2) else { continue }
            let assetID = String(cString: idPtr)
            let rev = Int(sqlite3_column_int64(stmt, 1))
            let status = String(cString: statusPtr)
            revisions[assetID] = LiveDatasetRevision(revision: rev, status: status)
        }
        return revisions
    }

    static func collectActiveChartSources(
        libraryRoot: URL,
        uidToKey: [String: String]
    ) -> (sources: [ActiveChartSource], warnings: [[String: Any]]) {
        var sources: [ActiveChartSource] = []
        var warnings: [[String: Any]] = []
        let dbURL = libraryRoot.appending(path: "_spinlab/library.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            warnings.append([
                "code": "v2_asset_database_missing",
                "message": "V2 Library has no asset database; no Plots exported.",
            ])
            return (sources, warnings)
        }
        var db: OpaquePointer?
        let openCode = sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil)
        guard openCode == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite error \(openCode)"
            if let db { sqlite3_close(db) }
            warnings.append([
                "code": "v2_asset_database_unreadable",
                "message": "Cannot open the asset database: \(msg)",
            ])
            return (sources, warnings)
        }
        defer { sqlite3_close(db) }

        var plotsStmt: OpaquePointer?
        let plotsSQL = "SELECT asset_id, storage_rel_path, files_json FROM assets WHERE kind = 'plot' AND status = 'ready' ORDER BY created_at, asset_id"
        guard sqlite3_prepare_v2(db, plotsSQL, -1, &plotsStmt, nil) == SQLITE_OK, let plotsStmt else {
            let msg = String(cString: sqlite3_errmsg(db))
            warnings.append(["code": "v2_asset_database_unreadable", "message": "Cannot read Plots: \(msg)"])
            return (sources, warnings)
        }
        defer { sqlite3_finalize(plotsStmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        while sqlite3_step(plotsStmt) == SQLITE_ROW {
            guard let idPtr = sqlite3_column_text(plotsStmt, 0),
                  let relPtr = sqlite3_column_text(plotsStmt, 1) else { continue }
            let plotID = String(cString: idPtr)
            let relDir = String(cString: relPtr)
            let filesJSON = sqlite3_column_text(plotsStmt, 2).map { String(cString: $0) } ?? "[]"
            var digests: [String: String] = [:]
            if let data = filesJSON.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for entry in arr {
                    if let name = entry["name"] as? String, let sha = entry["sha256"] as? String {
                        digests[name] = sha
                    }
                }
            }
            let images = digests.keys.filter { name in
                let ext = "." + (name as NSString).pathExtension.lowercased()
                return imageExtensions.contains(ext)
            }.sorted { lhs, rhs in
                let lhsPNG = (lhs as NSString).pathExtension.lowercased() == "png"
                let rhsPNG = (rhs as NSString).pathExtension.lowercased() == "png"
                if lhsPNG != rhsPNG { return lhsPNG }
                return lhs < rhs
            }

            var sampleKeys: [String] = []
            var samplesStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, plotSamplesSQL, -1, &samplesStmt, nil) == SQLITE_OK, let samplesStmt {
                sqlite3_bind_text(samplesStmt, 1, plotID, -1, SQLITE_TRANSIENT)
                while sqlite3_step(samplesStmt) == SQLITE_ROW {
                    if let uidPtr = sqlite3_column_text(samplesStmt, 0) {
                        let uid = String(cString: uidPtr)
                        if let key = uidToKey[uid] { sampleKeys.append(key) }
                    }
                }
                sqlite3_finalize(samplesStmt)
            }
            guard !sampleKeys.isEmpty else { continue }
            guard let firstImage = images.first else {
                warnings.append([
                    "code": "plot_without_image",
                    "message": "Ready Plot has no image file.",
                    "plot_id": plotID,
                ])
                continue
            }
            let sourceRelpath = "\(relDir)/\(firstImage)"
            let sourceURL = libraryRoot.appending(path: sourceRelpath)
            guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                warnings.append([
                    "code": "missing_active_chart_png",
                    "message": "Ready Plot points to a missing image.",
                    "plot_id": plotID,
                    "chart_image_path": sourceRelpath,
                ])
                continue
            }
            guard let fileData = try? Data(contentsOf: sourceURL),
                  sha256Hex(of: fileData) == digests[firstImage] else {
                warnings.append([
                    "code": "damaged_active_chart_image",
                    "message": "The image of a ready Plot is not the one that was registered; it is not exported.",
                    "plot_id": plotID,
                    "chart_image_path": sourceRelpath,
                ])
                continue
            }
            let label = plotLabel(plotDir: sourceURL.deletingLastPathComponent(), plotID: plotID)
            let ext = "." + sourceURL.pathExtension.lowercased()
            for sampleKey in sampleKeys {
                sources.append(ActiveChartSource(
                    sampleKey: sampleKey,
                    sourceFile: "\(label)\(ext)",
                    sourceRelpath: sourceRelpath,
                    sourceURL: sourceURL
                ))
            }
        }
        return (sources, warnings)
    }

    private static func plotLabel(plotDir: URL, plotID: String) -> String {
        let manifestURL = plotDir.appending(path: "manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return plotID
        }
        for key in ["resolvedTitle", "title", "workflowLabel"] {
            if let value = manifest[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return plotID
    }

    static func buildAssetRecords(outputDir: URL, sources: [ActiveChartSource]) -> [AssetRecord] {
        let assetsDir = outputDir.appending(path: "assets", directoryHint: .isDirectory)
        var records: [AssetRecord] = []
        for source in sources {
            let digest = shortHash(source.sourceRelpath)
            let ext = "." + source.sourceURL.pathExtension.lowercased()
            let fileName = "\(safeSlug(source.sampleKey ?? "orphan"))--\(digest)\(ext)"
            let destURL = assetsDir.appending(path: fileName)
            let assetKey = "\(source.sampleKey ?? "orphan")::\(source.sourceFile)::\(digest)"
            let encoded = fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileName
            let sizeBytes = Int64((try? FileManager.default.attributesOfItem(atPath: source.sourceURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
            records.append(AssetRecord(
                assetKey: assetKey,
                url: "assets/\(encoded)",
                sampleKey: source.sampleKey,
                sourceFile: source.sourceFile,
                sizeBytes: sizeBytes,
                sourceRelpath: source.sourceRelpath,
                sourceURL: source.sourceURL,
                destinationURL: destURL
            ))
        }
        records.sort { lhs, rhs in
            let lStem = (lhs.sourceRelpath as NSString).lastPathComponent
            let rStem = (rhs.sourceRelpath as NSString).lastPathComponent
            let lBase = (lStem as NSString).deletingPathExtension
            let rBase = (rStem as NSString).deletingPathExtension
            return naturalLessThan(lBase, rBase)
        }
        return records
    }

    static func naturalLessThan(_ lhs: String, _ rhs: String) -> Bool {
        let lParts = naturalKey(lhs)
        let rParts = naturalKey(rhs)
        for (l, r) in zip(lParts, rParts) {
            if l != r { return l < r }
        }
        return lParts.count < rParts.count
    }

    enum NaturalPart: Comparable {
        case text(String)
        case number(Int)

        static func < (lhs: NaturalPart, rhs: NaturalPart) -> Bool {
            switch (lhs, rhs) {
            case let (.text(a), .text(b)): return a < b
            case let (.number(a), .number(b)): return a < b
            case (.text, .number): return true
            case (.number, .text): return false
            }
        }
    }

    static func naturalKey(_ value: String) -> [NaturalPart] {
        var parts: [NaturalPart] = []
        var buffer = ""
        var inDigits = false
        for ch in value {
            let isDigit = ch.isASCII && ch.isNumber
            if !buffer.isEmpty && isDigit != inDigits {
                parts.append(inDigits ? .number(Int(buffer) ?? 0) : .text(buffer.lowercased()))
                buffer = ""
            }
            inDigits = isDigit
            buffer.append(ch)
        }
        if !buffer.isEmpty {
            parts.append(inDigits ? .number(Int(buffer) ?? 0) : .text(buffer.lowercased()))
        }
        return parts
    }

    static func summarizeThresholds() -> [String: Int64] {
        [
            "chartBytesWarn": warnChartBytes,
            "chartBytesFail": failChartBytes,
            "imageBytesWarn": warnImageBytes,
            "imageBytesFail": failImageBytes,
            "imageCountWarn": Int64(warnImageCount),
            "imageCountFail": Int64(failImageCount),
        ]
    }

    static func buildWarningsAndErrors(assetRecords: [AssetRecord]) -> (warnings: [[String: Any]], errors: [[String: Any]]) {
        var warnings: [[String: Any]] = []
        var errors: [[String: Any]] = []
        let totalBytes = assetRecords.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let count = assetRecords.count
        let largest = assetRecords.max { $0.sizeBytes < $1.sizeBytes }

        if totalBytes > warnChartBytes {
            warnings.append([
                "code": "chart_bytes_warn",
                "message": "Total chart assets exceed the warning threshold.",
                "value": totalBytes,
                "limit": warnChartBytes,
            ])
        }
        if totalBytes > failChartBytes {
            errors.append([
                "code": "chart_bytes_fail",
                "message": "Total chart assets exceed the hard limit.",
                "value": totalBytes,
                "limit": failChartBytes,
            ])
        }
        if let largest, largest.sizeBytes > warnImageBytes {
            warnings.append([
                "code": "image_bytes_warn",
                "message": "At least one image exceeds the warning threshold.",
                "asset_key": largest.assetKey,
                "value": largest.sizeBytes,
                "limit": warnImageBytes,
            ])
        }
        if let largest, largest.sizeBytes > failImageBytes {
            errors.append([
                "code": "image_bytes_fail",
                "message": "At least one image exceeds the hard limit.",
                "asset_key": largest.assetKey,
                "value": largest.sizeBytes,
                "limit": failImageBytes,
            ])
        }
        if count > warnImageCount {
            warnings.append([
                "code": "image_count_warn",
                "message": "Image count exceeds the warning threshold.",
                "value": count,
                "limit": warnImageCount,
            ])
        }
        if count > failImageCount {
            errors.append([
                "code": "image_count_fail",
                "message": "Image count exceeds the hard limit.",
                "value": count,
                "limit": failImageCount,
            ])
        }
        return (warnings, errors)
    }
}
