// Workflow and registry file models shared by rule loading, migration and editing.
import Foundation
import SpinLabCore
import SpinLabDomain

// MARK: - Shared types

struct RulesPanelMapRule: Codable, Hashable {
    var match: MatchSpec
    var value: String
    var transform: String?

    struct MatchSpec: Codable, Hashable {
        var type: String
        var value: String

        enum CodingKeys: String, CodingKey {
            case type, value, matchValues, values
        }

        init(type: String, value: String) {
            self.type = type
            self.value = value
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decode(String.self, forKey: .type)
            if let v = try container.decodeIfPresent(String.self, forKey: .value) {
                value = v
            } else if let mv = try container.decodeIfPresent([String].self, forKey: .matchValues) {
                value = mv.first ?? ""
            } else if let vs = try container.decodeIfPresent([String].self, forKey: .values) {
                value = vs.first ?? ""
            } else {
                value = ""
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(type, forKey: .type)
            try container.encode(value, forKey: .value)
        }
    }

    enum CodingKeys: String, CodingKey { case match, value, transform }

    init(match: MatchSpec, value: String, transform: String? = nil) {
        self.match = match
        self.value = value
        self.transform = transform
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        match = try c.decode(MatchSpec.self, forKey: .match)
        value = try c.decode(String.self, forKey: .value)
        transform = try c.decodeIfPresent(String.self, forKey: .transform)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(match, forKey: .match)
        try c.encode(value, forKey: .value)
        try c.encodeIfPresent(transform, forKey: .transform)
    }
}

// workflow.json
struct WorkflowFileDraft: Codable {
    var version: Int
    var sharedInputs: [WorkflowDeclaredInput]?
    var workflows: [WorkflowEntry]
    var measurementTagRules: [RulesPanelMapRule]

    static let defaultSharedInputs: [WorkflowDeclaredInput] = [
        WorkflowDeclaredInput(
            id: BuiltInConditionID.device,
            displayName: "Device",
            source: .filenameToken,
            valueKind: .text,
            matchers: ["deg"]
        ),
        WorkflowDeclaredInput(
            id: BuiltInConditionID.device,
            displayName: "Device",
            source: .filenameWord,
            valueKind: .text,
            matchers: ["wafer"]
        )
    ]

    struct WorkflowEntry: Codable, Identifiable {
        var id: String
        var displayName: String
        var matchRules: [WorkflowMatchSpec]
        var usesSharedInputs: [String]?
        var inputs: [WorkflowDeclaredInput]?
    }

    typealias WorkflowMatchSpec = RulesPanelMapRule.MatchSpec
}

// library_import_rules.json (registry segment only; import segment dropped on save — it is not consumed)
struct LibraryRegistryFileDraft: Codable {
    var version: Int
    var registry: RegistryDraft
    /// Growth Type configuration (rules file version >= 2). Carried through every load/save so the
    /// Rules panel and the seeding code can never drop it; nil for version-1 files.
    var growthRules: GrowthRulesIncrement?

    struct RegistryDraft: Codable {
        /// Files saved before these two lists existed read as empty; the seed fills defaults.
        var labOptions: [String]
        var growthMaterialOptions: [String]
        /// Every other field of the section (the removed spreadsheet import used some). `init(from:)` reads the whole
        /// section into it and `encode(to:)` writes it back, so a save never drops a field of the user's file.
        private var otherFields: [String: AnyCodableValue]

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case labOptions, growthMaterialOptions
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            labOptions = try c.decodeIfPresent([String].self, forKey: .labOptions) ?? []
            growthMaterialOptions = try c.decodeIfPresent([String].self, forKey: .growthMaterialOptions) ?? []
            otherFields = try decoder.singleValueContainer().decode([String: AnyCodableValue].self)
            for key in CodingKeys.allCases { otherFields[key.rawValue] = nil }
        }

        func encode(to encoder: Encoder) throws {
            var fields = otherFields
            fields[CodingKeys.labOptions.rawValue] = .array(labOptions.map(AnyCodableValue.string))
            fields[CodingKeys.growthMaterialOptions.rawValue] = .array(growthMaterialOptions.map(AnyCodableValue.string))
            var c = encoder.singleValueContainer()
            try c.encode(fields)
        }
    }
}
