import Foundation
import SpinLabDomain

struct WorkflowDefinition: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var displayName: String
    var conditionFields: [WorkflowConditionField]
    var declaredInputs: [WorkflowDeclaredInput] = []

    init(
        id: String,
        displayName: String,
        conditionFields: [WorkflowConditionField],
        declaredInputs: [WorkflowDeclaredInput] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.conditionFields = conditionFields
        self.declaredInputs = declaredInputs
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, conditionFields, declaredInputs
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        conditionFields = try container.decodeIfPresent([WorkflowConditionField].self, forKey: .conditionFields) ?? []
        declaredInputs = try container.decodeIfPresent([WorkflowDeclaredInput].self, forKey: .declaredInputs) ?? []
    }
}

struct WorkflowConditionField: Codable, Hashable, Sendable {
    var definitionID: String

    init(definitionID: String) {
        self.definitionID = definitionID
    }

    private enum CodingKeys: String, CodingKey {
        case definitionID
        case key
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Backward compatibility: old schema used `key`, new schema uses `definitionID`.
        let normalizedDefinitionID = (
            try container.decodeIfPresent(String.self, forKey: .definitionID)
            ?? container.decodeIfPresent(String.self, forKey: .key)
            ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        self.definitionID = normalizedDefinitionID
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(definitionID, forKey: .definitionID)
    }
}
