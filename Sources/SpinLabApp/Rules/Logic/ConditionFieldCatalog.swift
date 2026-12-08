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
