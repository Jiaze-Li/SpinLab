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
        deviceID: "Device",
        BuiltInConditionID.phiOffset: "φ offset"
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
        for inputs in ruleSet.workflowDeclaredInputs.values {
            for input in inputs {
                let key = input.id.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, labels[key] == nil else { continue }
                let name = input.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !name.isEmpty {
                    labels[key] = name
                }
            }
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

    /// The declared condition options derived from workflow inputs and built-in condition labels.
    static func options(from ruleSet: FilenameRuleSet) -> [ConditionDefinitionOption] {
        let labels = ConditionFieldCatalog.labelMap(from: ruleSet)
        return labels.keys.sorted().map { id in
            ConditionDefinitionOption(
                id: id,
                label: labels[id] ?? ConditionFieldCatalog.defaultLabel(for: id)
            )
        }
    }
}
