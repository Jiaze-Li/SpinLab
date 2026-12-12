import Foundation
import SpinLabCore

/// Migrates user `workflow.json` from schema v3 (`conditionFieldIDs`) to v4 (`sharedInputs`,
/// per-workflow `inputs`, and `usesSharedInputs`) by merging declarations from the bundled
/// template by workflow `id`, while preserving user-authored content (`measurementTagRules`,
/// custom workflows, match rules, display names).
enum WorkflowRulesMigration {
    struct Result {
        let migrated: [String: Any]
    }

    static func migrateV3ToV4IfNeeded(
        json: [String: Any],
        templateJSON: [String: Any]? = nil,
        warnings: inout [String]
    ) throws -> Result {
        let targetVersion = RulesBookMigrationVersions.targetVersions["workflow.json"] ?? 4
        guard let versionNumber = json["version"] as? NSNumber,
              CFGetTypeID(versionNumber) != CFBooleanGetTypeID(),
              versionNumber.doubleValue == Double(versionNumber.intValue) else {
            throw AppError.validation("workflow.json is missing a valid integer 'version' field.")
        }
        let version = versionNumber.intValue
        guard version < targetVersion else {
            return Result(migrated: json)
        }

        let template = try templateJSON ?? RulesBookSeeding.loadBundledTemplateJSON(named: "workflow")
        let templateWorkflows = (template["workflows"] as? [[String: Any]]) ?? []
        var templateByID: [String: [String: Any]] = [:]
        for wf in templateWorkflows {
            if let id = wf["id"] as? String, !id.isEmpty {
                templateByID[id] = wf
            }
        }

        var migrated = json
        if migrated["sharedInputs"] == nil, let templateShared = template["sharedInputs"] {
            migrated["sharedInputs"] = templateShared
        }

        let rawWorkflows = (json["workflows"] as? [[String: Any]]) ?? []
        var migratedWorkflows: [[String: Any]] = []
        var unmappedCustomWorkflows: [String] = []

        for wf in rawWorkflows {
            var w = wf
            w.removeValue(forKey: "conditionFieldIDs")
            let wfID = (wf["id"] as? String) ?? ""
            if let templateWF = templateByID[wfID] {
                if w["inputs"] == nil {
                    w["inputs"] = templateWF["inputs"] ?? []
                }
                if w["usesSharedInputs"] == nil {
                    w["usesSharedInputs"] = templateWF["usesSharedInputs"] ?? []
                }
            } else {
                if w["inputs"] == nil {
                    w["inputs"] = []
                }
                if w["usesSharedInputs"] == nil {
                    w["usesSharedInputs"] = []
                }
                unmappedCustomWorkflows.append(wfID)
                warnings.append("workflow: custom workflow '\(wfID)' has no bundled template mapping; preserved without template inputs")
            }
            migratedWorkflows.append(w)
        }

        migrated["version"] = targetVersion
        migrated["workflows"] = migratedWorkflows
        if !unmappedCustomWorkflows.isEmpty {
            AppLogger.shared.warning(.import, "WorkflowRulesMigration: custom workflows preserved without template mapping", metadata: [
                "workflows": unmappedCustomWorkflows.joined(separator: ", ")
            ])
        }
        return Result(migrated: migrated)
    }

    /// Reads the `version` integer of `workflow.json` in `configDirectoryURL`, or `nil` if missing/unreadable.
    static func workflowSchemaVersion(in configDirectoryURL: URL) -> Int? {
        let workflowURL = configDirectoryURL.appendingPathComponent("workflow.json")
        let json: [String: Any]?
        do {
            json = try JSONSerialization.jsonObject(with: Data(contentsOf: workflowURL)) as? [String: Any]
        } catch let nsErr as NSError where nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileReadNoSuchFileError {
            return nil
        } catch {
            AppLogger.shared.warning(.import, "WorkflowRulesMigration: workflow.json unreadable; schema version unknown",
                                     metadata: ["reason": error.localizedDescription])
            return nil
        }
        return json?["version"] as? Int
    }
}
