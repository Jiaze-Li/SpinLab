import CoreXLSX
import Foundation
import SpinLabCore

final class LibraryRegistryParser {
    struct ParsedResult {
        var index: LibraryIndex
        var warnings: [LibraryWarning]
    }

    private let substrateParser: LibrarySubstrateParser
    private let excludedSheetNames: Set<String>
    private let batchHeaderAliases: Set<String>
    private let substrateHeaderAliases: Set<String>
    private let numericKeyAliases: [String: [String]]
    private static let ruleProvider: any SpinLabRuleProviding = SpinLabRuleProvider.shared

    init(ruleProvider: any SpinLabRuleProviding = SpinLabRuleProvider.shared) {
        let registryRules = ruleProvider.registryRules()
        if registryRules == nil {
            AppLogger.shared.error(.import, "LibraryRegistryParser: registry rules unavailable — library_import_rules.json required")
        }

        excludedSheetNames = Set(registryRules?.excludedSheetNames ?? [])
        batchHeaderAliases = Set(registryRules?.batchHeaderAliases ?? [])
        substrateHeaderAliases = Set(registryRules?.substrateHeaderAliases ?? [])
        numericKeyAliases = registryRules?.numericKeyAliases ?? [:]

        guard ruleProvider.substrateConfig() != nil else {
            AppLogger.shared.error(.import, "LibraryRegistryParser: substrateConfig unavailable — v4 schema required")
            substrateParser = LibrarySubstrateParser(
                classifier: SubstrateSemanticClassifier(materials: [], treatments: [], orientations: [])
            )
            return
        }
        substrateParser = LibrarySubstrateParser(
            classifier: SubstrateSemanticClassifier(compiled: ruleProvider.ruleSet().compiled)
        )
    }

    convenience init(ruleLoadResult: RuleLoader.LoadResult) {
        let provider = InlineRuleProvider(loadResult: ruleLoadResult)
        self.init(ruleProvider: provider)
    }

    func parse(xlsxURL: URL, settings: LibrarySettings) throws -> ParsedResult {
        var warnings: [LibraryWarning] = []
        guard let file = XLSXFile(filepath: xlsxURL.path) else {
            throw AppError.io("Unable to open XLSX at \(xlsxURL.path)")
        }

        let workbook: Workbook
        do {
            guard let parsedWorkbook = try file.parseWorkbooks().first else {
                throw AppError.io("No workbook found in XLSX.")
            }
            workbook = parsedWorkbook
        } catch {
            throw AppError.from(error, fallback: "Failed to parse workbook from XLSX.")
        }

        let sharedStrings: SharedStrings?
        do {
            sharedStrings = try file.parseSharedStrings()
        } catch {
            AppLogger.shared.warning(.import, "LibraryRegistryParser: sharedStrings parse failed", metadata: [
                "path": xlsxURL.path,
                "reason": String(describing: error)
            ])
            sharedStrings = nil
        }

        let worksheetPathsAndNames: [(String?, String)]
        do {
            worksheetPathsAndNames = try file.parseWorksheetPathsAndNames(workbook: workbook)
        } catch {
            AppLogger.shared.error(.import, "LibraryRegistryParser: worksheet list parse failed", metadata: [
                "path": xlsxURL.path,
                "reason": String(describing: error)
            ])
            worksheetPathsAndNames = []
        }
        let now = Date()
        var batchesByID: [String: LibraryBatch] = [:]
        var samplesByKey: [String: LibrarySample] = [:]
        var conflictedKeys: [String: String] = [:]
        var globalMetadataColumnOrder: [String] = []
        var seenMetadataColumns: Set<String> = []

        for (sheetNameMaybe, worksheetPath) in worksheetPathsAndNames {
            guard let sheetName = sheetNameMaybe else {
                continue
            }
            if RegistrySheetFilter.shouldSkipSheet(named: sheetName, excludedSheetNames: excludedSheetNames) {
                continue
            }
            let worksheet: Worksheet
            do {
                worksheet = try file.parseWorksheet(at: worksheetPath)
            } catch {
                AppLogger.shared.warning(.import, "LibraryRegistryParser: worksheet parse failed", metadata: [
                    "sheet": sheetName,
                    "reason": String(describing: error)
                ])
                continue
            }
            guard let rows = worksheet.data?.rows, !rows.isEmpty else {
                continue
            }

            let headerByColumn = XLSXSheetValueReader.headerValueByColumnIndex(row: rows[0], sharedStrings: sharedStrings)
            let sheetMetadataColumnOrder = Self.orderedHeaderValues(headerByColumn: headerByColumn)
            for key in sheetMetadataColumnOrder where !seenMetadataColumns.contains(key) {
                seenMetadataColumns.insert(key)
                globalMetadataColumnOrder.append(key)
            }
            guard let batchColumn = Self.columnIndex(for: headerByColumn, aliases: batchHeaderAliases) else {
                continue
            }
            let substrateColumn = Self.columnIndex(for: headerByColumn, aliases: substrateHeaderAliases)

            for (rowIndex, row) in rows.dropFirst().enumerated() {
                guard let rawBatchValue = XLSXSheetValueReader.rowValue(row: row, atColumn: batchColumn, sharedStrings: sharedStrings) else {
                    continue
                }
                let batchId = rawBatchValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !shouldInclude(batchId: batchId, settings: settings) {
                    continue
                }

                let metadata = XLSXSheetValueReader.rowMetadata(row: row, headerByColumn: headerByColumn, sharedStrings: sharedStrings)
                let orderedMetadata = Self.orderedMetadata(
                    row: row,
                    orderedKeys: sheetMetadataColumnOrder,
                    headerByColumn: headerByColumn,
                    sharedStrings: sharedStrings
                )
                let substrateRaw = substrateColumn.flatMap {
                    XLSXSheetValueReader.rowValue(row: row, atColumn: $0, sharedStrings: sharedStrings)
                }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                let substrates = substrateParser.parse(substrateRaw)
                if substrates.isEmpty {
                    let warning = LibraryWarning(message: "No substrate parsed for batch \(batchId) on sheet \(sheetName), row \(rowIndex + 2)", affectedSampleKey: nil, severity: .warning)
                    warnings.append(warning)
                }

                let batch = batchesByID[batchId] ?? LibraryBatch(
                    id: batchId,
                    displayName: batchId,
                    sheetName: sheetName,
                    metadata: metadata,
                    numericTags: Self.numericTags(from: metadata, aliases: numericKeyAliases).tags,
                    numericDisplay: Self.numericTags(from: metadata, aliases: numericKeyAliases).display,
                    sampleKeys: [],
                    updatedAt: now
                )

                var updatedBatch: LibraryBatch = batch
                if updatedBatch.metadata != metadata {
                    updatedBatch.metadata = mergeMetadata(existing: updatedBatch.metadata, incoming: metadata)
                    let numeric = Self.numericTags(from: updatedBatch.metadata, aliases: numericKeyAliases)
                    updatedBatch.numericTags = numeric.tags
                    updatedBatch.numericDisplay = numeric.display
                    updatedBatch.updatedAt = now
                }
                batchesByID[batchId] = updatedBatch

                for substrate in substrates {
                    let sampleKey = substrateParser.sampleKey(batchId: batchId, substrate: substrate)
                    if conflictedKeys[sampleKey] != nil {
                        // A third or later row of an already conflicting key: name it too, keep nothing.
                        warnings.append(LibraryWarning(
                            message: "Duplicate sampleKey \(sampleKey) in registry also on sheet \(sheetName), row \(rowIndex + 2). Not synced until the registry is fixed.",
                            affectedSampleKey: sampleKey,
                            severity: .error
                        ))
                        continue
                    }
                    if let first = samplesByKey[sampleKey] {
                        // No guessing: neither row is used, and the stored Sample (if any) stays untouched.
                        conflictedKeys[sampleKey] = batchId
                        samplesByKey[sampleKey] = nil
                        batchesByID[batchId]?.sampleKeys.removeAll { $0 == sampleKey }
                        updatedBatch.sampleKeys.removeAll { $0 == sampleKey }
                        warnings.append(LibraryWarning(
                            message: "Duplicate sampleKey \(sampleKey) in registry: sheet \(first.sourceSheetName ?? "?"), row \(first.sourceRowNumber.map(String.init) ?? "?") and sheet \(sheetName), row \(rowIndex + 2). Not synced until the registry is fixed.",
                            affectedSampleKey: sampleKey,
                            severity: .error
                        ))
                        continue
                    }
                    let displayName = "\(batchId) - \(substrate.display)"
                    let sample = LibrarySample(
                        id: sampleKey,
                        displayName: displayName,
                        batchId: batchId,
                        substrateRaw: substrateRaw,
                        substrateDisplay: substrate.display,
                        substrateTokens: substrate.tokens,
                        substrateTags: substrate.searchTags,
                        metadata: metadata,
                        orderedMetadata: orderedMetadata,
                        numericTags: [:],
                        numericDisplay: [:],
                        sourceSheetName: sheetName,
                        sourceRowNumber: rowIndex + 2,
                        updatedAt: now,
                        legacySampleKey: sampleKey,
                        origin: "registry"
                    )
                    samplesByKey[sampleKey] = sample

                    if !updatedBatch.sampleKeys.contains(sampleKey) {
                        updatedBatch.sampleKeys.append(sampleKey)
                        batchesByID[batchId] = updatedBatch
                    }
                }
            }
        }

        var index = LibraryIndex(
            createdAt: now,
            updatedAt: now,
            registryInternalPath: xlsxURL.path,
            registrySourcePath: settings.registrySourcePath,
            metadataColumnOrder: globalMetadataColumnOrder,
            batches: Array(batchesByID.values).sorted { $0.id < $1.id },
            samples: Array(samplesByKey.values).sorted { $0.displayName < $1.displayName }
        )
        index.registryConflicts = conflictedKeys

        return ParsedResult(index: index, warnings: warnings)
    }

    private func shouldInclude(batchId: String, settings: LibrarySettings) -> Bool {
        let prefixes = settings.allowedBatchPrefixes.map { $0.uppercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !prefixes.isEmpty else {
            return true
        }
        let upper = batchId.uppercased()
        return prefixes.contains(where: { upper.hasPrefix($0) })
    }

    private func mergeMetadata(existing: [String: String], incoming: [String: String]) -> [String: String] {
        var merged = existing
        for (key, value) in incoming {
            merged[key] = value
        }
        return merged
    }

    private static func orderedHeaderValues(headerByColumn: [Int: String]) -> [String] {
        headerByColumn
            .keys
            .sorted()
            .compactMap { column in
                let value = headerByColumn[column]?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let value, !value.isEmpty else {
                    return nil
                }
                return value
            }
    }

    private static func orderedMetadata(
        row: Row,
        orderedKeys: [String],
        headerByColumn: [Int: String],
        sharedStrings: SharedStrings?
    ) -> [LibraryMetadataItem] {
        let metadata = XLSXSheetValueReader.rowMetadata(row: row, headerByColumn: headerByColumn, sharedStrings: sharedStrings)
        return orderedKeys.map { key in
            LibraryMetadataItem(key: key, value: metadata[key] ?? "")
        }
    }

    private static func columnIndex(for headerByColumn: [Int: String], aliases: Set<String>) -> Int? {
        for (column, header) in headerByColumn {
            if aliases.contains(header) {
                return column
            }
        }
        return nil
    }

    private static func numericTags(from metadata: [String: String], aliases: [String: [String]]) -> (tags: [String: Double], display: [String: String]) {
        var tags: [String: Double] = [:]
        var display: [String: String] = [:]
        for (key, value) in metadata {
            guard let normalizedKey = normalizeNumericKey(key, aliases: aliases),
                  let entry = numericEntry(canonicalKey: normalizedKey, value: value)
            else {
                continue
            }
            tags[normalizedKey] = entry.number
            display[normalizedKey] = entry.display
        }
        return (tags, display)
    }

    /// Shared by Registry import and native creation: turns the text of one numeric tag
    /// (e.g. "250 mJ") into its number and display string. Returns nil when no number is present.
    static func numericEntry(canonicalKey: String, value: String) -> (number: Double, display: String)? {
        guard let number = numericValue(for: canonicalKey, value: value) else { return nil }
        return (number, formatDisplayValue(for: canonicalKey, value: value, number: number))
    }

    static func normalizeNumericKey(_ key: String) -> String? {
        normalizeNumericKey(key, aliases: Self.ruleProvider.registryRules()?.numericKeyAliases ?? [:])
    }

    static func normalizeNumericKey(_ key: String, aliases: [String: [String]]) -> String? {
        let lowered = key.lowercased()
        for canonicalKey in aliases.keys.sorted() {
            guard let keywords = aliases[canonicalKey] else {
                continue
            }
            if keywords.contains(where: { lowered.contains($0.lowercased()) }) {
                return canonicalKey
            }
        }
        return nil
    }

    private static func numericValue(for key: String, value: String) -> Double? {
        switch key {
        case "能量":
            return energyNumber(in: value) ?? firstNumber(in: value)
        default:
            return firstNumber(in: value)
        }
    }

    private static func firstNumber(in value: String) -> Double? {
        let pattern = "[-+]?\\d+(?:\\.\\d+)?"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = regex.firstMatch(in: value, options: [], range: range) else {
            return nil
        }
        guard let numberRange = Range(match.range, in: value) else {
            return nil
        }
        return Double(value[numberRange])
    }

    private static func energyNumber(in value: String) -> Double? {
        let pattern = "([-+]?\\d+(?:\\.\\d+)?)\\s*mj"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = regex.firstMatch(in: value, options: [], range: range) else {
            return nil
        }
        guard let numberRange = Range(match.range(at: 1), in: value) else {
            return nil
        }
        return Double(value[numberRange])
    }

    private static func formatNumber(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(value)
    }

    /// The ONE unit table for numeric tags, derived from the canonical `NewSampleFormSchema`
    /// plus legacy Registry/measurement display units.
    static let numericUnits: [String: String] = {
        var units: [String: String] = [
            "能量": "mJ",
            "电压": "kV"
        ]
        for field in NewSampleFormSchema.shared.numberFields where !field.unit.isEmpty {
            units[field.tag] = field.unit
        }
        return units
    }()

    /// Display text (number + unit) for a tag whose number is already known, e.g. from a form field.
    static func numericDisplay(canonicalKey: String, number: Double) -> String {
        formatDisplayValue(for: canonicalKey, value: "", number: number)
    }

    private static func formatDisplayValue(for key: String, value: String, number: Double) -> String {
        // Key-specific checks first — column header semantics always win over cell text
        if let unit = numericUnits[key] {
            return "\(formatNumber(number)) \(unit)"
        }
        // Content-based fallbacks for keys without explicit unit mapping
        let lower = value.lowercased()
        if lower.contains("kv") {
            return "\(formatNumber(number)) kV"
        }
        if lower.contains("mt") {
            return "\(formatNumber(number)) mT"
        }
        if lower.contains("mj") {
            return "\(formatNumber(number)) mJ"
        }
        return formatNumber(number)
    }
}

struct LibrarySubstrate {
    var display: String
    var tokens: [String]
    var searchTags: [String]
    var material: String?
    var orientation: String?
    /// Treatment display names already classified by `SubstrateSemanticClassifier` for this
    /// segment — kept separate from `tokens` (which mixes classified + raw UNKNOWN markers for
    /// `LibrarySample.substrateTokens` display purposes) so `sampleKey` can trust it directly
    /// instead of re-classifying through a possibly different rule provider.
    var treatments: [String]
}

final class LibrarySubstrateParser {
    private let classifier: SubstrateSemanticClassifier

    init(classifier: SubstrateSemanticClassifier) {
        self.classifier = classifier
    }

    func parse(_ raw: String) -> [LibrarySubstrate] {
        let cleaned = raw
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "；", with: ";")
        let segments = cleaned
            .split(whereSeparator: { ",;".contains($0) })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !segments.isEmpty else {
            return []
        }
        var parsed: [LibrarySubstrate] = []
        for segment in segments {
            if looksLikeSubstrateSegment(segment) {
                parsed.append(parseSegment(segment))
                continue
            }

            // Treat trailing non-substrate chunks as free-form notes in the same cell.
            if !parsed.isEmpty {
                break
            }
        }
        return parsed
    }

    func sampleKey(batchId: String, substrate: LibrarySubstrate) -> String {
        // Every field was already classified above by `classifier` (this parser's own,
        // possibly-injected rule provider) — trust it directly rather than re-classifying
        // through SampleSemanticDescriptor's rule-provider singleton, which would silently
        // diverge whenever an injected provider differs from the global one.
        SampleSemanticDescriptor
            .withPrevalidatedTokens(
                batch: batchId,
                processingTokens: Set(substrate.treatments),
                material: substrate.material,
                orientation: substrate.orientation
            )
            .canonicalKey ?? "\(batchId)||UNKNOWN|UNKNOWN"
    }

    private func parseSegment(_ segment: String) -> LibrarySubstrate {
        let material = classifier.material(inSegment: segment)
        let orientation = classifier.orientation(inSegment: segment)
        let processing = classifier.treatments(inSegment: segment)

        let displayMaterial = material ?? segment.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayOrientation = orientation.map { "(\($0))" } ?? ""
        let displayProcessing = displayProcessingPrefix(processing)
        let display = (displayProcessing + displayMaterial + displayOrientation).trimmingCharacters(in: .whitespacesAndNewlines)

        let tokens = processing + [material ?? "UNKNOWN", orientation ?? "UNKNOWN"]
        let baseTag = (material ?? "UNKNOWN") + (orientation.map { "(\($0))" } ?? "")
        var searchTags = [material ?? "UNKNOWN", baseTag]
        if !processing.isEmpty {
            let processingPrefix = processing.sorted().joined(separator: " ")
            searchTags.append("\(processingPrefix) \(baseTag)")
        }

        return LibrarySubstrate(
            display: display.isEmpty ? segment : display,
            tokens: tokens,
            searchTags: searchTags,
            material: material,
            orientation: orientation,
            treatments: processing
        )
    }

    private func looksLikeSubstrateSegment(_ value: String) -> Bool {
        classifier.hasAnySubstrateSignal(inSegment: value)
    }

    private func displayProcessingPrefix(_ processing: [String]) -> String {
        let parts = processing.sorted()
        if parts.isEmpty {
            return ""
        }
        return parts.joined(separator: " ") + " "
    }
}
