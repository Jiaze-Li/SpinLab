import Foundation
import SpinLabCore

/// Builds `data/new_sample_form.json` from the Rules Book, New Sample schema, and optional Growth projection.
enum WebLibraryNewSampleFormExporter {
    static func defaultRulesBookDir() throws -> URL {
        let settingsURL = AppInternalPaths().rulesBookSettingsURL
        do {
            let data = try Data(contentsOf: settingsURL)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let path = obj["rulesBookPath"] as? String, !path.isEmpty else {
                throw NSError(domain: "WebLibraryExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "missing rulesBookPath"])
            }
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        } catch {
            throw NSError(
                domain: "WebLibraryExport",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Cannot find the Rules Book location (\(settingsURL.path)): \(error.localizedDescription)"]
            )
        }
    }

    static func defaultSchemaURL() throws -> URL {
        if let url = Bundle.module.url(forResource: "new_sample_form_schema", withExtension: "json") {
            return url
        }
        throw NSError(
            domain: "WebLibraryExport",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Missing bundled new_sample_form_schema.json resource."]
        )
    }

    static func uniqueNames(_ values: [Any]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for value in values {
            guard let str = value as? String, !str.isEmpty, !seen.contains(str) else { continue }
            seen.insert(str)
            out.append(str)
        }
        return out
    }

    static func defaultSubstrateTreatment(treatments: [[String: Any]], names: [String]) -> String {
        let nameSet = Set(names)
        for entry in treatments {
            guard let name = entry["displayName"] as? String, nameSet.contains(name) else { continue }
            var values: [String] = [name]
            if let matches = entry["matches"] as? [[String: Any]] {
                for m in matches {
                    if let v = m["value"] as? String { values.append(v) }
                }
            }
            if values.contains(where: { FilenameRuleSet.normalizeForSubstrate($0) == "O" }) {
                return name
            }
        }
        return names.first(where: { $0.lowercased() == "o" }) ?? "o"
    }

    static func build(
        rulesBookDir: URL,
        schemaURL: URL? = nil,
        growthProjection: GrowthProjection? = nil,
        libraryID: String? = nil,
        exportedAt: String? = nil,
        publishVersion: String? = nil
    ) throws -> [String: Any] {
        let importRulesURL = rulesBookDir.appending(path: "library_import_rules.json")
        let importRules = (try JSONSerialization.jsonObject(with: Data(contentsOf: importRulesURL)) as? [String: Any]) ?? [:]
        let registry = (importRules["registry"] as? [String: Any]) ?? [:]

        let sampleIDURL = rulesBookDir.appending(path: "sample_identification.json")
        let sampleIDDoc = (try JSONSerialization.jsonObject(with: Data(contentsOf: sampleIDURL)) as? [String: Any]) ?? [:]
        let substrate = (sampleIDDoc["substrate"] as? [String: Any]) ?? [:]
        let sampleIDObj = (sampleIDDoc["sampleId"] as? [String: Any]) ?? [:]
        let rawMatches = (sampleIDObj["matches"] as? [Any]) ?? []

        let resolvedSchemaURL = try schemaURL ?? defaultSchemaURL()
        let schema = (try JSONSerialization.jsonObject(with: Data(contentsOf: resolvedSchemaURL)) as? [String: Any]) ?? [:]

        func displayNames(_ key: String) -> [String] {
            let entries = (substrate[key] as? [[String: Any]]) ?? []
            return uniqueNames(entries.compactMap { $0["displayName"] })
        }

        let batchPrefixes = uniqueNames(rawMatches.compactMap { item -> String? in
            guard let dict = item as? [String: Any], (dict["type"] as? String) == "starts-with" else { return nil }
            let val = (dict["value"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return val.isEmpty ? nil : val
        })
        let labs = uniqueNames((registry["labOptions"] as? [Any]) ?? [])
        let growthMaterials = uniqueNames((registry["growthMaterialOptions"] as? [Any]) ?? [])
        let treatmentsRaw = (substrate["treatments"] as? [[String: Any]]) ?? []
        let treatments = displayNames("treatments")
        let materials = displayNames("materials")
        let orientations = displayNames("orientations")

        var missing: [String] = []
        if labs.isEmpty { missing.append("lab options") }
        if growthMaterials.isEmpty { missing.append("growth material options") }
        if materials.isEmpty { missing.append("substrate materials") }
        if orientations.isEmpty { missing.append("substrate orientations") }
        if !missing.isEmpty {
            throw NSError(
                domain: "WebLibraryExport",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey: "Rules Book at \(rulesBookDir.path) has no \(missing.joined(separator: ", ")). Open SpinLab once so it fills in the new options, then export again.",
                ]
            )
        }

        var form: [String: Any] = [
            "version": 1,
            "required": schema["required"] ?? [],
            "numberFields": schema["numberFields"] ?? [],
            "rheedFields": schema["rheedFields"] ?? [],
            "batchPrefixes": batchPrefixes,
            "labs": labs,
            "growthMaterials": growthMaterials,
            "substrate": [
                "treatments": treatments,
                "defaultTreatment": defaultSubstrateTreatment(treatments: treatmentsRaw, names: treatments),
                "materials": materials,
                "orientations": orientations,
            ] as [String: Any],
        ]

        if let growthProjection {
            form["growthContract"] = 2
            let formsData = try JSONEncoder().encode(growthProjection.forms)
            if let formsObj = try JSONSerialization.jsonObject(with: formsData) as? [[String: Any]] {
                form["growthForms"] = formsObj
            }
        }
        if let libraryID { form["libraryId"] = libraryID }
        if let exportedAt { form["exportedAt"] = exportedAt }
        if let publishVersion { form["publishVersion"] = publishVersion }
        return form
    }
}
