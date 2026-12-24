import CoreXLSX
import Foundation
import SpinLabCore
import SpinLabDomain

struct SampleRegistrySnapshot: Hashable, Sendable {
    /// Registry row metadata by normalized sample ID.
    let metadataBySampleID: [String: [String: String]]

    static let empty = SampleRegistrySnapshot(metadataBySampleID: [:])
}

protocol SampleRegistryIndexing {
    var isLoaded: Bool { get }
    func sampleID(from filename: String) -> String?
    func lookup(sampleID: String) -> SampleRegistryLookupResult?
    func lookup(from filename: String) -> SampleRegistryLookupResult?
}

struct SnapshotSampleRegistryIndex: SampleRegistryIndexing {
    let snapshot: SampleRegistrySnapshot

    var isLoaded: Bool { !snapshot.metadataBySampleID.isEmpty }

    func sampleID(from filename: String) -> String? {
        SampleIDParser.extractSampleID(fromFilename: filename)
    }

    func lookup(sampleID: String) -> SampleRegistryLookupResult? {
        let normalized = sampleID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty, let metadata = snapshot.metadataBySampleID[normalized] else {
            return nil
        }
        return SampleRegistryLookupResult(sampleID: sampleID, metadata: metadata)
    }

    func lookup(from filename: String) -> SampleRegistryLookupResult? {
        guard let extracted = sampleID(from: filename) else {
            return nil
        }
        return lookup(sampleID: extracted)
    }
}

final class XLSXPrefixSampleRegistryIndex: SampleRegistryIndexing {
    private struct IndexedRegistryRow {
        let sheetOrder: Int
        let rowNumber: Int
        let metadata: [String: String]
    }

    private let lookupRules: any RegistryLookupRuleProviding
    private let metadataBySampleID: [String: [String: String]]

    let isLoaded: Bool = true

    var snapshot: SampleRegistrySnapshot {
        SampleRegistrySnapshot(metadataBySampleID: metadataBySampleID)
    }

    init(
        xlsxURL: URL,
        lookupRules: any RegistryLookupRuleProviding = RegistryLookupRuleBook()
    ) throws {
        guard let file = XLSXFile(filepath: xlsxURL.path) else {
            throw NSError(domain: "SampleRegistry", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to open XLSX file at \(xlsxURL.path)."])
        }

        self.lookupRules = lookupRules

        guard let workbook = try file.parseWorkbooks().first else {
            throw NSError(domain: "SampleRegistry", code: 2, userInfo: [NSLocalizedDescriptionKey: "No workbook found in XLSX file."])
        }
        let sharedStrings = try? file.parseSharedStrings()

        let worksheetPathsAndNames = try file.parseWorksheetPathsAndNames(workbook: workbook)
        let orderedSheets: [(sheetName: String, path: String)] = worksheetPathsAndNames.compactMap { name, path in
            guard let name else {
                return nil
            }
            return (sheetName: name, path: path)
        }

        metadataBySampleID = try Self.buildIndex(
            file: file,
            sharedStrings: sharedStrings,
            orderedSheets: orderedSheets,
            lookupRules: lookupRules
        )
    }

    static func fromEnvironment() -> SampleRegistryIndexing {
        let logger = AppLogger.shared
        guard let xlsxURL = registryFileURLFromEnvironment() else {
            return SnapshotSampleRegistryIndex(snapshot: .empty)
        }

        let index: XLSXPrefixSampleRegistryIndex
        do {
            index = try XLSXPrefixSampleRegistryIndex(xlsxURL: xlsxURL)
        } catch {
            logger.error(.import, "Failed to load sample registry from environment", metadata: [
                "path": xlsxURL.path,
                "reason": error.localizedDescription
            ])
            return SnapshotSampleRegistryIndex(snapshot: .empty)
        }
        return SnapshotSampleRegistryIndex(snapshot: index.snapshot)
    }

    static func fromFileURL(_ xlsxURL: URL) -> SampleRegistryIndexing {
        let logger = AppLogger.shared
        let index: XLSXPrefixSampleRegistryIndex
        do {
            index = try XLSXPrefixSampleRegistryIndex(xlsxURL: xlsxURL)
        } catch {
            logger.error(.import, "Failed to load sample registry from file URL", metadata: [
                "path": xlsxURL.path,
                "reason": error.localizedDescription
            ])
            return SnapshotSampleRegistryIndex(snapshot: .empty)
        }
        return SnapshotSampleRegistryIndex(snapshot: index.snapshot)
    }

    func sampleID(from filename: String) -> String? {
        SampleIDParser.extractSampleID(fromFilename: filename)
    }

    func lookup(sampleID: String) -> SampleRegistryLookupResult? {
        lookupInternal(sampleID: sampleID)
    }

    func lookup(from filename: String) -> SampleRegistryLookupResult? {
        guard let sampleID = sampleID(from: filename) else {
            return nil
        }
        return lookupInternal(sampleID: sampleID)
    }

    private static func registryFileURLFromEnvironment() -> URL? {
        // Isolated test launches never pick up a registry from the environment or the
        // working directory; both can point at production data.
        if IsolatedLaunch.active != nil { return nil }
        let environment = ProcessInfo.processInfo.environment
        if let configuredPath = environment["SPINLAB_SAMPLE_REGISTRY_XLSX"], !configuredPath.isEmpty {
            let configuredURL = URL(fileURLWithPath: configuredPath)
            if FileManager.default.fileExists(atPath: configuredURL.path) {
                return configuredURL
            }
        }

        let fallbackURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: "sample_registry.xlsx")
        if FileManager.default.fileExists(atPath: fallbackURL.path) {
            return fallbackURL
        }

        return nil
    }

    private static func buildIndex(
        file: XLSXFile,
        sharedStrings: SharedStrings?,
        orderedSheets: [(sheetName: String, path: String)],
        lookupRules: any RegistryLookupRuleProviding
    ) throws -> [String: [String: String]] {
        var rowsBySampleID: [String: [IndexedRegistryRow]] = [:]

        for (sheetOrder, sheet) in orderedSheets.enumerated() {
            guard let worksheet = try? file.parseWorksheet(at: sheet.path),
                  let rows = worksheet.data?.rows,
                  rows.count > 1 else {
                continue
            }

            let headerByColumn = XLSXSheetValueReader.headerValueByColumnIndex(row: rows[0], sharedStrings: sharedStrings)
            guard lookupRules.shouldIndexSheet(named: sheet.sheetName, headerByColumn: headerByColumn),
                  let sampleColumn = lookupRules.sampleColumnIndex(headerByColumn: headerByColumn) else {
                continue
            }

            for (rowOffset, row) in rows.dropFirst().enumerated() {
                guard let rawSampleID = XLSXSheetValueReader.rowValue(row: row, atColumn: sampleColumn, sharedStrings: sharedStrings) else {
                    continue
                }

                let candidates = lookupRules.sampleIDCandidates(from: rawSampleID)
                guard !candidates.isEmpty else {
                    continue
                }

                let metadata = XLSXSheetValueReader.rowMetadata(
                    row: row,
                    headerByColumn: headerByColumn,
                    sharedStrings: sharedStrings,
                    trimValues: false
                )
                let indexed = IndexedRegistryRow(
                    sheetOrder: sheetOrder,
                    rowNumber: rowOffset + 2,
                    metadata: metadata
                )

                for candidate in candidates {
                    rowsBySampleID[candidate, default: []].append(indexed)
                }
            }
        }

        for sampleID in rowsBySampleID.keys {
            rowsBySampleID[sampleID]?.sort {
                if $0.sheetOrder == $1.sheetOrder {
                    return $0.rowNumber < $1.rowNumber
                }
                return $0.sheetOrder < $1.sheetOrder
            }
        }

        return rowsBySampleID.compactMapValues { $0.first?.metadata }
    }

    private func lookupInternal(sampleID: String) -> SampleRegistryLookupResult? {
        let normalizedSampleID = lookupRules.normalizedLookupSampleID(sampleID)
        guard !normalizedSampleID.isEmpty,
              let metadata = metadataBySampleID[normalizedSampleID] else {
            return nil
        }

        return SampleRegistryLookupResult(sampleID: sampleID, metadata: metadata)
    }

}

enum SampleIDParser {
    private static let ruleProvider: any SpinLabRuleProviding = SpinLabRuleProvider.shared

    static func extractSampleID(fromFilename filename: String) -> String? {
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let tokens = tokenize(stem, separators: ruleProvider.ruleSet().tokenization.separators)
        return extractSampleIDs(fromTokens: tokens).first
    }

    static func extractSampleIDs(fromTokens tokens: [String]) -> [String] {
        ruleProvider.ruleSet().sampleIDs(from: tokens)
    }

    private static func tokenize(_ value: String, separators: String) -> [String] {
        value
            .split(whereSeparator: { separators.contains($0) })
            .map(String.init)
            .filter { !$0.isEmpty }
    }
}
