import Foundation
import SpinLabCore

/// Single source of truth for the highest schema `version` reachable by the migration chain
/// for each bundled template rule file in `Sources/SpinLabApp/config/`.
enum RulesBookMigrationVersions {
    static let targetVersions: [String: Int] = [
        "filename_tokenization.json": 1,
        "import_filters.json": 1,
        "library_import_rules.json": 1,
        "new_sample_form_schema.json": 1,
        "sample_identification.json": 5,
        "workflow.json": 4
    ]
}

/// Seeds missing rule files into a user Rules Book from the bundled `SpinLabApp/config` templates
/// and provides template JSON for migrations.
///
/// Bundled config files are NEVER read directly as runtime, conversion, dry-run, or test rules;
/// they exist solely to seed missing files in a user Rules Book and to supply migration templates.
enum RulesBookSeeding {
    private static let seedableRuleFiles: [(url: (RulesConfigPaths) -> URL, resourceName: String)] = [
        ({ $0.importFiltersURL }, "import_filters"),
        ({ $0.filenameTokenizationURL }, "filename_tokenization"),
        ({ $0.sampleIdentificationURL }, "sample_identification"),
        ({ $0.workflowURL }, "workflow")
    ]

    /// Copies any missing canonical rule files from the app bundle into `paths.configDirectoryURL`.
    /// Existing files are never overwritten.
    static func seedMissingRuleFilesIfNeeded(paths: RulesConfigPaths) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: paths.configDirectoryURL, withIntermediateDirectories: true)
        } catch {
            AppLogger.shared.error(.import, "RulesBookSeeding: cannot create config directory", metadata: [
                "path": paths.configDirectoryURL.path,
                "reason": error.localizedDescription
            ])
            return
        }

        for entry in seedableRuleFiles {
            let targetURL = entry.url(paths)
            guard !fm.fileExists(atPath: targetURL.path) else { continue }
            guard let bundleURL = Bundle.spinLabConfig.url(forResource: entry.resourceName, withExtension: "json") else {
                AppLogger.shared.error(.import, "RulesBookSeeding: bundled template missing", metadata: [
                    "resource": "\(entry.resourceName).json"
                ])
                continue
            }
            do {
                let data = try Data(contentsOf: bundleURL)
                try data.write(to: targetURL, options: .atomic)
                AppLogger.shared.info(.import, "RulesBookSeeding: seeded missing rule file from bundle", metadata: [
                    "file": targetURL.lastPathComponent,
                    "path": targetURL.path
                ])
            } catch {
                AppLogger.shared.error(.import, "RulesBookSeeding: failed to seed rule file", metadata: [
                    "file": targetURL.lastPathComponent,
                    "reason": error.localizedDescription
                ])
            }
        }
    }

    static func loadBundledTemplateJSON(named resourceName: String) throws -> [String: Any] {
        guard let url = Bundle.spinLabConfig.url(forResource: resourceName, withExtension: "json") else {
            throw AppError.notFound("Bundled rule template '\(resourceName).json' not found.")
        }
        let data = try Data(contentsOf: url)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppError.validation("Bundled rule template '\(resourceName).json' is not a JSON object.")
        }
        return json
    }
}
