import Foundation
import SpinLabCore

extension RulesBootstrapper {

    /// Called after `migrateRulesBookIfNeeded` at every startup and rules-book configure.
    ///
    /// - Missing file: seeds from bundled `library_import_rules.json`.
    /// - Incomplete file (no lab or growth material list): backs up existing file then merges defaults.
    /// - File at Growth rules version (>= 2): never touched.
    /// - Corrupt/empty file: logs and skips — UI surfaces a "Repair" action instead.
    static func seedLibraryImportRulesIfNeeded(paths: RulesConfigPaths) {
        let fm = FileManager.default
        let url = paths.libraryImportRulesURL
        let encoder = jsonEncoder()
        let decoder = JSONDecoder()

        if !fm.fileExists(atPath: url.path) {
            guard let draft = loadDraftFromBundle() else {
                AppLogger.shared.error(.import,
                    "RulesBootstrapper: bundled library_import_rules.json not found — cannot seed")
                return
            }
            do {
                let data = try encoder.encode(draft)
                try data.write(to: url)
                AppLogger.shared.info(.import, "RulesBootstrapper: seeded library_import_rules.json from bundle")
            } catch {
                AppLogger.shared.error(.import, "RulesBootstrapper: failed to seed library_import_rules.json",
                                       metadata: ["error": error.localizedDescription])
            }
            return
        }

        let existingData: Data
        let bundleDraft: LibraryRegistryFileDraft
        let existing: ExistingLibraryRegistryFile
        do {
            existingData = try Data(contentsOf: url)
            existing = try decoder.decode(ExistingLibraryRegistryFile.self, from: existingData)
            guard let loadedBundleDraft = loadDraftFromBundle() else {
                AppLogger.shared.error(.import,
                    "RulesBootstrapper: bundled library_import_rules.json not found — cannot fill missing fields")
                return
            }
            bundleDraft = loadedBundleDraft
        } catch {
            AppLogger.shared.warning(.import,
                "RulesBootstrapper: library_import_rules.json exists but is corrupt; skipping auto-seed",
                metadata: ["error": error.localizedDescription])
            return
        }

        // Growth rules (design-growth-data-contract §5.1): a file at the Growth rules version owns its own
        // content. The launcher no longer backfills defaults or "empty" fields into it, so built-in
        // choices are never copied into a user file and a deliberately emptied field stays empty.
        // Files still at version 1 keep the V1 behaviour below, unchanged.
        if let fileVersion = existing.version, fileVersion >= GrowthRules.minimumRulesFileVersion { return }

        // The section is carried over whole: `RegistryDraft` also holds the fields this app does not read and writes
        // them back, so only the two option lists below can change.
        var merged = LibraryRegistryFileDraft(
            version: existing.version ?? bundleDraft.version,
            registry: existing.registry ?? bundleDraft.registry
        )
        let labsMissing = merged.registry.labOptions.isEmpty
        let materialsMissing = merged.registry.growthMaterialOptions.isEmpty
        guard existing.version == nil || existing.registry == nil || labsMissing || materialsMissing else { return }
        if labsMissing { merged.registry.labOptions = bundleDraft.registry.labOptions }
        if materialsMissing { merged.registry.growthMaterialOptions = bundleDraft.registry.growthMaterialOptions }

        let backupURL = url.deletingLastPathComponent()
            .appendingPathComponent("library_import_rules_backup_\(migrationTimestamp()).json")
        do {
            try existingData.write(to: backupURL)
        } catch {
            AppLogger.shared.error(.import,
                "RulesBootstrapper: failed to back up library_import_rules.json before merge",
                metadata: ["error": error.localizedDescription])
            return
        }

        do {
            let newData = try encoder.encode(merged)
            try newData.write(to: url)
            AppLogger.shared.info(.import,
                "RulesBootstrapper: merged missing fields into library_import_rules.json",
                metadata: ["backup": backupURL.lastPathComponent])
        } catch {
            AppLogger.shared.error(.import,
                "RulesBootstrapper: failed to merge library_import_rules.json",
                metadata: ["error": error.localizedDescription])
        }
    }

    // MARK: - Helpers

    private static func loadDraftFromBundle() -> LibraryRegistryFileDraft? {
        guard let url = Bundle.spinLabConfig.url(forResource: "library_import_rules", withExtension: "json") else { return nil }
        return RulesFileSteps.decodeJSON(LibraryRegistryFileDraft.self, at: url)
    }

    private struct ExistingLibraryRegistryFile: Decodable {
        var version: Int?
        var registry: LibraryRegistryFileDraft.RegistryDraft?
    }

    private static func jsonEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }
}
