import Foundation

/// Read-only, deterministic, side-effect-free parser turning Obsidian growth
/// and sample notes into an `ObsidianVaultIndex`. Never writes to the vault.
///
/// Batch identity is a filename-derived alpha+digit token (e.g. `PN109`,
/// `LNO17`) — the same kind of token the Registry/import paths already treat
/// as batch identity, not a new Obsidian-specific ID. Substrate entries stay
/// raw text; the import planner classifies them.
enum ObsidianVaultParser {
    private static let batchTokenPattern = #"^[A-Za-z]+[0-9]+$"#

    /// Free-text observation keys; never growth evidence.
    private static let sampleObservationKeys: Set<String> = ["core", "purpose", "note"]

    static func parseVault(
        at rootURL: URL,
        fileManager: FileManager = .default
    ) -> ObsidianVaultIndex {
        let noteURLs = enumerateMarkdownFiles(at: rootURL, fileManager: fileManager)
        var notes: [ObsidianNoteRecord] = []
        var diagnostics: [ObsidianDiagnostic] = []

        for url in noteURLs {
            guard let contents = try? String(contentsOf: url, encoding: .utf8) else {
                continue
            }
            guard let record = parseNote(contents: contents, url: url, rootURL: rootURL, diagnostics: &diagnostics) else {
                continue
            }
            notes.append(record)
        }

        return ObsidianVaultIndex(
            batches: aggregateBatches(from: notes),
            diagnostics: diagnostics,
            notes: notes
        )
    }

    // MARK: - Per-note parse

    private static func parseNote(
        contents: String,
        url: URL,
        rootURL: URL,
        diagnostics: inout [ObsidianDiagnostic]
    ) -> ObsidianNoteRecord? {
        guard let frontmatter = ObsidianFrontmatterParser.parse(contents) else {
            return nil
        }
        let notePath = relativePath(of: url, under: rootURL)
        let fileStem = url.deletingPathExtension().lastPathComponent

        let (batchId, batchDiagnostic) = resolveBatchId(fromFileStem: fileStem, notePath: notePath)
        if let batchDiagnostic {
            diagnostics.append(batchDiagnostic)
        }

        var growthClaims: [ObsidianGrowthField: ObsidianFieldClaim] = [:]
        var rawFields: [ObsidianFieldClaim] = []
        var parsedSubstrateEntries: [ObsidianSubstrateEntry] = []

        for (key, value) in frontmatter {
            let normalizedKey = key.lowercased()

            if normalizedKey == "substrate" {
                parsedSubstrateEntries.append(contentsOf: substrateEntries(from: value, rawKey: key, notePath: notePath))
                continue
            }

            if isTestStatusKey(normalizedKey) || sampleObservationKeys.contains(normalizedKey) {
                continue
            }

            guard case .scalar(let raw) = value else {
                continue
            }
            if raw.isEmpty {
                continue
            }
            let claim = ObsidianFieldClaim(
                value: raw,
                provenance: ObsidianProvenance(notePath: notePath, rawKey: key, rawValue: raw)
            )
            if let field = ObsidianGrowthField.matching(rawKey: normalizedKey) {
                growthClaims[field] = claim
            } else {
                rawFields.append(claim)
            }
        }

        let hasGrowthSignal = !growthClaims.isEmpty || !parsedSubstrateEntries.isEmpty
        if hasGrowthSignal, growthClaims[.growthDate] == nil {
            diagnostics.append(ObsidianDiagnostic(
                kind: .missingGrowthDate,
                notePath: notePath,
                message: "Note has growth signal but no growth date; recorded as-is, not guessed."
            ))
        }

        return ObsidianNoteRecord(
            notePath: notePath,
            batchId: batchId,
            growthClaims: growthClaims,
            rawFields: rawFields,
            substrateEntries: parsedSubstrateEntries
        )
    }

    // MARK: - Batch identity

    /// The batch candidate is the leftmost batch-shaped (letters+digits)
    /// filename token — batch identity always appears first in every note
    /// name observed in the real vault (e.g. `pn104 110`, `pn106 SRO1`,
    /// `lno17`); any later batch-shaped token (`SRO1`, `sro3`, …) is a
    /// free-text nickname, not a competing batch candidate.
    /// `.ambiguousBatchIdentity` is reserved for a future evidence source
    /// (e.g. a conflicting frontmatter batch field) that this phase's vault
    /// schema does not yet carry.
    private static func resolveBatchId(fromFileStem fileStem: String, notePath: String) -> (String?, ObsidianDiagnostic?) {
        let tokens = fileStem
            .split(whereSeparator: { $0 == " " || $0 == "_" || $0 == "-" })
            .map(String.init)
        guard let first = tokens.first(where: { $0.range(of: batchTokenPattern, options: .regularExpression) != nil }) else {
            return (nil, ObsidianDiagnostic(
                kind: .unresolvedBatchIdentity,
                notePath: notePath,
                message: "No batch-shaped token (letters+digits) found in filename '\(fileStem)'."
            ))
        }
        return (first.uppercased(), nil)
    }

    // MARK: - Substrate entries

    private static func substrateEntries(
        from value: ObsidianFrontmatterValue,
        rawKey: String,
        notePath: String
    ) -> [ObsidianSubstrateEntry] {
        let rawValues: [String]
        switch value {
        case .scalar(let raw):
            rawValues = raw.isEmpty ? [] : [raw]
        case .list(let items):
            rawValues = items.filter { !$0.isEmpty }
        }
        return rawValues.map { raw in
            ObsidianSubstrateEntry(
                raw: raw,
                provenance: ObsidianProvenance(notePath: notePath, rawKey: rawKey, rawValue: raw)
            )
        }
    }

    /// `test_3w`, `test xy`, … — a measurement-status key, never growth evidence.
    private static func isTestStatusKey(_ normalizedKey: String) -> Bool {
        guard normalizedKey.hasPrefix("test") else {
            return false
        }
        var remainder = normalizedKey.dropFirst(4)
        if remainder.hasPrefix("_") || remainder.hasPrefix(" ") {
            remainder = remainder.dropFirst()
        }
        return !remainder.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - Aggregation

    private static func aggregateBatches(from notes: [ObsidianNoteRecord]) -> [ObsidianVaultIndex.BatchRecord] {
        var byBatch: [String: [ObsidianNoteRecord]] = [:]
        for note in notes {
            guard let batchId = note.batchId else { continue }
            byBatch[batchId, default: []].append(note)
        }

        var records: [ObsidianVaultIndex.BatchRecord] = []
        for (batchId, group) in byBatch.sorted(by: { $0.key < $1.key }) {
            var growthClaims: [ObsidianGrowthField: [ObsidianFieldClaim]] = [:]
            for note in group {
                for (field, claim) in note.growthClaims {
                    growthClaims[field, default: []].append(claim)
                }
            }
            records.append(ObsidianVaultIndex.BatchRecord(
                batchId: batchId,
                growthClaims: growthClaims
            ))
        }
        return records
    }

    // MARK: - Filesystem

    private static func enumerateMarkdownFiles(at rootURL: URL, fileManager: FileManager) -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "md" {
            results.append(url)
        }
        return results.sorted { $0.path < $1.path }
    }

    private static func relativePath(of url: URL, under rootURL: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let fullPath = url.standardizedFileURL.path
        guard fullPath.hasPrefix(rootPath) else {
            return fullPath
        }
        var relative = String(fullPath.dropFirst(rootPath.count))
        if relative.hasPrefix("/") {
            relative.removeFirst()
        }
        return relative
    }
}
