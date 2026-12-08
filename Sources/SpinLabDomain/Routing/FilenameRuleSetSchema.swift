import Foundation

// Tier 1 cross-region schema: pure Codable/Hashable/Sendable value contracts for filename rule sets.
// Evaluator logic and compiled runtime types stay in Rules/Logic/FilenameRuleSet.swift.
package enum FilenameRuleSetSchema {

    // MARK: - Operation

    package enum Operation: String, Codable, Hashable, Sendable, CaseIterable {
        case equals
        case contains
        case startsWith = "starts-with"
        case unitSuffix = "unit-suffix"
        case regex
        case fileExtension = "fileExtension"
    }

    // MARK: - MatchSpec

    package struct MatchSpec: Codable, Hashable, Sendable {
        package var type: Operation
        package var value: String

        package init(
            type: Operation,
            value: String
        ) {
            self.type = type
            self.value = value
        }
    }

    // MARK: - ConditionStandardization

    package struct ConditionStandardization: Codable, Hashable, Sendable {
        package var standardUnit: String?
        package var precision: String?

        package var parsedPrecision: Decimal? {
            guard let p = precision,
                  let v = Decimal(string: p.trimmingCharacters(in: .whitespacesAndNewlines),
                                  locale: Locale(identifier: "en_US_POSIX")),
                  v > 0 else { return nil }
            return v
        }
    }

    // MARK: - MapRule

    package struct MapRule: Codable, Hashable, Sendable {
        package var match: MatchSpec
        package var value: String
        package var transform: String?

        private enum CodingKeys: String, CodingKey { case match, value, transform }

        package init(match: MatchSpec, value: String, transform: String? = nil) {
            self.match = match
            self.value = value
            self.transform = transform
        }

        package init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            match = try c.decode(MatchSpec.self, forKey: .match)
            value = try c.decode(String.self, forKey: .value)
            transform = try c.decodeIfPresent(String.self, forKey: .transform)
        }

        package func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(match, forKey: .match)
            try c.encode(value, forKey: .value)
            try c.encodeIfPresent(transform, forKey: .transform)
        }
    }

    // MARK: - ConditionDefinition

    package struct ConditionDefinition: Codable, Hashable, Sendable {
        package var id: String
        package var displayName: String?
        package var standardization: ConditionStandardization?
        package var matches: [MapRule]

        private enum CodingKeys: String, CodingKey {
            case id, displayName, label, standardization, matches
        }

        package init(id: String, displayName: String?, standardization: ConditionStandardization? = nil, matches: [MapRule]) {
            self.id = id
            self.displayName = displayName
            self.standardization = standardization
            self.matches = matches
        }

        package init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
                ?? c.decodeIfPresent(String.self, forKey: .label)
            standardization = try c.decodeIfPresent(ConditionStandardization.self, forKey: .standardization)
            matches = try c.decodeIfPresent([MapRule].self, forKey: .matches) ?? []
        }

        package func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(displayName, forKey: .displayName)
            try c.encodeIfPresent(standardization, forKey: .standardization)
            try c.encode(matches, forKey: .matches)
        }
    }

    // MARK: - Tokenization

    package struct Tokenization: Codable, Hashable, Sendable {
        package var separators: String
        package var caseFold: String

        package init(
            separators: String,
            caseFold: String
        ) {
            self.separators = separators
            self.caseFold = caseFold
        }
    }

    // MARK: - Source

    package enum Source: String, Codable, Hashable, Sendable {
        case file
        case parent
        case grandparent
    }

    // MARK: - SampleIdRules

    package struct SampleIdRules: Codable, Hashable, Sendable {
        package var matches: [MatchSpec]

        package init(matches: [MatchSpec] = []) {
            self.matches = matches
        }

        private enum CodingKeys: String, CodingKey { case matches }

        package init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            matches = try c.decodeIfPresent([MatchSpec].self, forKey: .matches) ?? []
        }

        package func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(matches, forKey: .matches)
        }
    }

    // MARK: - ChannelRules

    package struct ChannelRules: Codable, Hashable, Sendable {
        package var aliases: [String: String]

        package init(
            aliases: [String: String]
        ) {
            self.aliases = aliases
        }
    }

    // MARK: - ConditionRules

    package struct ConditionRules: Codable, Hashable, Sendable {
        package var extraConditions: [String: String]
        package var tokenMapRules: [String: [MapRule]]
        package var displayLabels: [String: String]

        package init(
            extraConditions: [String: String] = [:],
            tokenMapRules: [String: [MapRule]] = [:],
            displayLabels: [String: String] = [:]
        ) {
            self.extraConditions = extraConditions
            self.tokenMapRules = tokenMapRules
            self.displayLabels = displayLabels
        }

        private enum CodingKeys: String, CodingKey {
            case extraConditions, tokenMapRules, displayLabels
        }

        package init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            extraConditions = try c.decodeIfPresent([String: String].self, forKey: .extraConditions) ?? [:]
            tokenMapRules = try c.decodeIfPresent([String: [MapRule]].self, forKey: .tokenMapRules) ?? [:]
            displayLabels = try c.decodeIfPresent([String: String].self, forKey: .displayLabels) ?? [:]
        }

        package func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(extraConditions, forKey: .extraConditions)
            try c.encode(tokenMapRules, forKey: .tokenMapRules)
            try c.encode(displayLabels, forKey: .displayLabels)
        }

        package func patternMap() -> [String: String] {
            extraConditions
        }
    }

    // MARK: - RegistryRules

    package struct RegistryRules: Codable, Hashable, Sendable {
        package var sampleHeaderAliases: [String]
        package var excludedSheetNames: [String]
        package var sampleCellSeparators: String
        package var batchHeaderAliases: [String]
        package var substrateHeaderAliases: [String]
        package var numericKeyAliases: [String: [String]]
        package var metadataLookupAliases: [String: [String]]
        /// Choices offered for the lab of a new sample (desktop window and phone page).
        package var labOptions: [String]
        /// Choices offered for the growth material of a new sample.
        package var growthMaterialOptions: [String]

        private enum CodingKeys: String, CodingKey {
            case sampleHeaderAliases, excludedSheetNames, sampleCellSeparators, batchHeaderAliases
            case substrateHeaderAliases, numericKeyAliases, metadataLookupAliases
            case labOptions, growthMaterialOptions
        }

        package init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sampleHeaderAliases = try c.decode([String].self, forKey: .sampleHeaderAliases)
            excludedSheetNames = try c.decode([String].self, forKey: .excludedSheetNames)
            sampleCellSeparators = try c.decode(String.self, forKey: .sampleCellSeparators)
            batchHeaderAliases = try c.decode([String].self, forKey: .batchHeaderAliases)
            substrateHeaderAliases = try c.decode([String].self, forKey: .substrateHeaderAliases)
            numericKeyAliases = try c.decode([String: [String]].self, forKey: .numericKeyAliases)
            metadataLookupAliases = try c.decode([String: [String]].self, forKey: .metadataLookupAliases)
            // Older rules files do not have these two lists; they read as empty and are filled from defaults on seed.
            labOptions = try c.decodeIfPresent([String].self, forKey: .labOptions) ?? []
            growthMaterialOptions = try c.decodeIfPresent([String].self, forKey: .growthMaterialOptions) ?? []
        }
    }

    // MARK: - ImportRules

    package struct ImportRules: Codable, Hashable, Sendable {
        package var supportedFileExtensions: [String]
        package var ignoredFileExtensions: [String]

        package init(
            supportedFileExtensions: [String],
            ignoredFileExtensions: [String]
        ) {
            self.supportedFileExtensions = supportedFileExtensions
            self.ignoredFileExtensions = ignoredFileExtensions
        }
    }

    // MARK: - Substrate schema types

    package struct SubstrateEntry: Codable, Hashable, Sendable {
        package var displayName: String
        package var matches: [MatchSpec]

        package init(
            displayName: String,
            matches: [MatchSpec]
        ) {
            self.displayName = displayName
            self.matches = matches
        }
    }

    package struct SubstrateConfig: Codable, Hashable, Sendable {
        package var materials: [SubstrateEntry]
        package var treatments: [SubstrateEntry]
        package var orientations: [SubstrateEntry]

        package init(
            materials: [SubstrateEntry],
            treatments: [SubstrateEntry],
            orientations: [SubstrateEntry]
        ) {
            self.materials = materials
            self.treatments = treatments
            self.orientations = orientations
        }
    }
}
