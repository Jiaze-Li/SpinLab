import Foundation
import SpinLabDomain

struct ConditionFieldCatalog {
    static let temperatureID = BuiltInConditionID.temperature
    static let currentID = BuiltInConditionID.current
    static let fieldID = BuiltInConditionID.field
    static let deviceID = BuiltInConditionID.device

    static let builtInConditionIDs: Set<String> = [
        temperatureID,
        currentID,
        fieldID
    ]

    static let builtInConditionLabels: [String: String] = [
        temperatureID: "Temperature",
        currentID: "Current",
        fieldID: "Field",
        deviceID: "Device"
    ]

    static func defaultLabel(for ruleID: String) -> String {
        if let builtIn = builtInConditionLabels[ruleID] {
            return builtIn
        }
        let cleaned = ruleID
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return ruleID }
        return cleaned
            .split(separator: " ")
            .map { token in
                let lowercased = token.lowercased()
                guard let first = lowercased.first else { return "" }
                return String(first).uppercased() + lowercased.dropFirst()
            }
            .joined(separator: " ")
    }

    static func labelMap(from ruleSet: FilenameRuleSet) -> [String: String] {
        var labels = builtInConditionLabels
        for definition in ruleSet.conditionDefinitions {
            let normalizedKey = definition.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedValue = definition.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !normalizedKey.isEmpty, !normalizedValue.isEmpty else { continue }
            labels[normalizedKey] = normalizedValue
        }
        return labels
    }

    static func conditionValues(from hints: SpinLabDomain.ParsedFilenameHints) -> [String: String] {
        hints.conditionValues
    }
}

/// One condition the Rules Book defines, as offered in pickers: its ID and display label.
struct ConditionDefinitionOption: Identifiable, Equatable {
    let id: String
    let label: String

    var description: String { label }

    /// The Rules Book's condition definitions in order, skipping blank IDs; a definition without a
    /// display name uses the catalog label.
    static func options(from ruleSet: FilenameRuleSet) -> [ConditionDefinitionOption] {
        ruleSet.conditionDefinitions.compactMap { def in
            let id = def.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return nil }
            let label = def.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedLabel = (label?.isEmpty == false)
                ? label!
                : (ConditionFieldCatalog.labelMap(from: ruleSet)[id] ?? ConditionFieldCatalog.defaultLabel(for: id))
            return ConditionDefinitionOption(id: id, label: resolvedLabel)
        }
    }
}
