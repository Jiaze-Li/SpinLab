import Foundation
import SpinLabCore

extension RulesBootstrapper {

    static func migrateRulesBookIfNeeded(paths: RulesConfigPaths, internalPaths: AppInternalPaths) {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        let stateURL = internalPaths.migrationStateURL
        let failedURL = internalPaths.migrationFailedURL

        do {
            try fm.createDirectory(at: paths.configDirectoryURL, withIntermediateDirectories: true)
        } catch {
            AppLogger.shared.error(.import, "RulesBootstrapper migration skipped: cannot create config directory", metadata: [
                "reason": error.localizedDescription
            ])
            return
        }

        let legacyMeasuringConditionURL = paths.configDirectoryURL.appendingPathComponent("measuring_condition.json")

        do {
            if fm.fileExists(atPath: stateURL.path) {
                let stateData = try Data(contentsOf: stateURL)
                let stateObj = try JSONSerialization.jsonObject(with: stateData)
                if let state = stateObj as? [String: Any],
                   let version = state["rules_schema_version"] as? Int,
                   version >= 7,
                   !fm.fileExists(atPath: legacyMeasuringConditionURL.path) {
                    AppLogger.shared.info(.import, "RulesBootstrapper migration skipped: already migrated", metadata: [
                        "rules_schema_version": String(version)
                    ])
                    return
                }
            }
        } catch {
            AppLogger.shared.warning(.import, "RulesBootstrapper migration state unreadable; continuing (\(error.localizedDescription))")
        }

        let sampleURL = paths.sampleIdentificationURL
        let workflowURL = paths.workflowURL
        let tokenizationURL = paths.filenameTokenizationURL

        guard fm.fileExists(atPath: sampleURL.path) else {
            AppLogger.shared.info(.import, "RulesBootstrapper migration skipped: runtime files incomplete", metadata: [
                "sample_identification_exists": "false"
            ])
            return
        }

        let sourceSampleData: Data
        let sourceSampleJSON: [String: Any]
        let tokenizationJSON: [String: Any]?
        let sourceWorkflowData: Data?
        let sourceWorkflowJSON: [String: Any]?
        do {
            sourceSampleData = try Data(contentsOf: sampleURL)

            let sampleObj = try JSONSerialization.jsonObject(with: sourceSampleData)
            guard let sampleDict = sampleObj as? [String: Any] else {
                AppLogger.shared.error(.import, "RulesBootstrapper migration skipped: root JSON is not object", metadata: [:])
                return
            }
            sourceSampleJSON = sampleDict

            if fm.fileExists(atPath: tokenizationURL.path) {
                let tokenData = try Data(contentsOf: tokenizationURL)
                tokenizationJSON = try JSONSerialization.jsonObject(with: tokenData) as? [String: Any]
            } else {
                tokenizationJSON = nil
            }

            if fm.fileExists(atPath: workflowURL.path) {
                let wfData = try Data(contentsOf: workflowURL)
                sourceWorkflowData = wfData
                sourceWorkflowJSON = try JSONSerialization.jsonObject(with: wfData) as? [String: Any]
            } else {
                sourceWorkflowData = nil
                sourceWorkflowJSON = nil
            }
        } catch {
            AppLogger.shared.error(.import, "RulesBootstrapper migration skipped: failed to read runtime json", metadata: [
                "reason": error.localizedDescription
            ])
            return
        }

        let sampleVersion = (sourceSampleJSON["version"] as? Int) ?? 0
        let workflowVersion = (sourceWorkflowJSON?["version"] as? Int) ?? (sourceWorkflowJSON != nil ? 0 : Int.max)
        let hasLegacyMeasuringCondition = fm.fileExists(atPath: legacyMeasuringConditionURL.path)
        if !hasLegacyMeasuringCondition, sampleVersion >= 5, workflowVersion >= 3 {
            var sourceHash: [String: String] = [
                "sample_identification.json": sha256Hex(sourceSampleData)
            ]
            if let wfd = sourceWorkflowData {
                sourceHash["workflow.json"] = sha256Hex(wfd)
            }
            writeMigrationState(
                to: stateURL,
                sourceSHA: sourceHash,
                targetSHA: sourceHash,
                warnings: []
            )
            return
        }

        let timestamp = migrationTimestamp()
        let tmpDir = paths.configDirectoryURL.appendingPathComponent(".migration-tmp-\(timestamp)", isDirectory: true)
        let backupDir = paths.configDirectoryURL.appendingPathComponent(".backup-\(timestamp)", isDirectory: true)

        var warnings: [String] = []
        let migratedSampleJSON: [String: Any]
        let migratedWorkflowJSON: [String: Any]?
        do {
            let v2SampleJSON = try migrateSampleIdentificationIfNeeded(json: sourceSampleJSON, warnings: &warnings)
            let v3SampleJSON = try migrateSampleIdentificationV2ToV3IfNeeded(
                json: v2SampleJSON,
                tokenizationJSON: tokenizationJSON,
                warnings: &warnings
            )
            let v4SampleJSON = try migrateSampleIdentificationV3ToV4IfNeeded(
                json: v3SampleJSON,
                warnings: &warnings
            )
            migratedSampleJSON = try migrateSampleIdentificationV4ToV5IfNeeded(
                json: v4SampleJSON,
                warnings: &warnings
            )
            if let wfJSON = sourceWorkflowJSON {
                let v2WorkflowJSON = try migrateWorkflowV1ToV2IfNeeded(json: wfJSON, warnings: &warnings)
                migratedWorkflowJSON = try migrateWorkflowV2ToV3IfNeeded(json: v2WorkflowJSON, warnings: &warnings)
            } else {
                migratedWorkflowJSON = nil
            }
        } catch {
            AppLogger.shared.error(.import, "RulesBootstrapper migration skipped: transform failed", metadata: [
                "reason": error.localizedDescription
            ])
            return
        }

        let migratedSampleData: Data
        let migratedWorkflowData: Data?
        do {
            migratedSampleData = try JSONSerialization.data(withJSONObject: migratedSampleJSON, options: [.prettyPrinted, .sortedKeys])
            if let wfJSON = migratedWorkflowJSON {
                migratedWorkflowData = try JSONSerialization.data(withJSONObject: wfJSON, options: [.prettyPrinted, .sortedKeys])
            } else {
                migratedWorkflowData = nil
            }
        } catch {
            AppLogger.shared.error(.import, "RulesBootstrapper migration skipped: failed to encode migrated json", metadata: [
                "reason": error.localizedDescription
            ])
            return
        }

        do {
            try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            try migratedSampleData.write(to: tmpDir.appendingPathComponent("sample_identification.json"), options: .atomic)
            if let wfd = migratedWorkflowData {
                try wfd.write(to: tmpDir.appendingPathComponent("workflow.json"), options: .atomic)
            }
        } catch {
            AppLogger.shared.error(.import, "RulesBootstrapper migration skipped: failed to write tmp files", metadata: [
                "reason": error.localizedDescription
            ])
            return
        }

        do {
            _ = try decoder.decode(MigrationSampleIdentificationFile.self, from: migratedSampleData)
            if let wfd = migratedWorkflowData {
                _ = try decoder.decode(MigrationWorkflowFile.self, from: wfd)
            }
        } catch {
            writeMigrationFailed(
                to: failedURL,
                reason: "verify decode failed: \(error.localizedDescription)",
                warnings: warnings
            )
            cleanupTmpDirectory(tmpDir, fileManager: fm)
            return
        }

        let shouldWriteBackup = hasLegacyMeasuringCondition || sampleVersion < 5
            || (sourceWorkflowData != nil && workflowVersion < 3)
        if shouldWriteBackup {
            do {
                try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
                if hasLegacyMeasuringCondition, let measData = try? Data(contentsOf: legacyMeasuringConditionURL) {
                    try measData.write(to: backupDir.appendingPathComponent("measuring_condition.json"), options: .atomic)
                }
                try sourceSampleData.write(to: backupDir.appendingPathComponent("sample_identification.json"), options: .atomic)
                if let wfd = sourceWorkflowData {
                    try wfd.write(to: backupDir.appendingPathComponent("workflow.json"), options: .atomic)
                }
            } catch {
                AppLogger.shared.error(.import, "RulesBootstrapper migration skipped: failed to write backup files", metadata: [
                    "reason": error.localizedDescription
                ])
                cleanupTmpDirectory(tmpDir, fileManager: fm)
                return
            }
        }

        do {
            try migratedSampleData.write(to: sampleURL, options: .atomic)
            if let wfd = migratedWorkflowData {
                try wfd.write(to: workflowURL, options: .atomic)
            }
            if hasLegacyMeasuringCondition {
                // SidecarConditionConversion depends only on workflow.json (workflowDeclaredInputs)
                // and existing sidecars, and measuring_condition.json is backed up above before removal.
                try fm.removeItem(at: legacyMeasuringConditionURL)
            }
        } catch {
            AppLogger.shared.error(.import, "RulesBootstrapper migration failed: atomic replace failed", metadata: [
                "reason": error.localizedDescription
            ])
            cleanupTmpDirectory(tmpDir, fileManager: fm)
            return
        }

        var sourceSHA: [String: String] = [
            "sample_identification.json": sha256Hex(sourceSampleData)
        ]
        var targetSHA: [String: String] = [
            "sample_identification.json": sha256Hex(migratedSampleData)
        ]
        if let wfSrc = sourceWorkflowData, let wfTgt = migratedWorkflowData {
            sourceSHA["workflow.json"] = sha256Hex(wfSrc)
            targetSHA["workflow.json"] = sha256Hex(wfTgt)
        }
        writeMigrationState(
            to: stateURL,
            sourceSHA: sourceSHA,
            targetSHA: targetSHA,
            warnings: warnings
        )

        do {
            if fm.fileExists(atPath: tmpDir.path) {
                try fm.removeItem(at: tmpDir)
            }
        } catch {
            AppLogger.shared.warning(.import, "RulesBootstrapper migration tmp cleanup failed (\(error.localizedDescription))")
        }
    }
}
