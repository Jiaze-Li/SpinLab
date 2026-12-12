import Foundation
import SpinLabCore

/// Growth Type configuration: which Tags a type uses, in what order, which are required, confirmed
/// defaults, and option lists. Only *references* Tag IDs; it can never define or change a Tag.
struct GrowthTypeConfig: Codable, Hashable, Sendable {
    var id: String
    var label: String
    var tagIDs: [String]
    var requiredTagIDs: [String]
    var defaults: [String: GrowthValue]
    /// Controlled option lists for text Tags (Lab, Material). A value outside the list is kept but
    /// flagged as pending; removing an option never invalidates stored history.
    var options: [String: [String]]

    init(id: String, label: String, tagIDs: [String], requiredTagIDs: [String] = [],
         defaults: [String: GrowthValue] = [:], options: [String: [String]] = [:]) {
        self.id = id
        self.label = label
        self.tagIDs = tagIDs
        self.requiredTagIDs = requiredTagIDs
        self.defaults = defaults
        self.options = options
    }
}

/// The user-owned increment (layer (b) of §5.1): extra aliases and type configuration. It never
/// contains a copy of the built-in defaults.
struct GrowthRulesIncrement: Codable, Hashable, Sendable {
    struct Alias: Codable, Hashable, Sendable {
        var header: String
        /// nil = every Growth Type.
        var growthType: String?
        /// A Tag ID, or `@energy` / `@pulses`.
        var target: String

        init(header: String, growthType: String? = nil, target: String) {
            self.header = header
            self.growthType = growthType
            self.target = target
        }
    }

    var aliases: [Alias] = []
    var types: [GrowthTypeConfig] = []

    init(aliases: [Alias] = [], types: [GrowthTypeConfig] = []) {
        self.aliases = aliases
        self.types = types
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aliases = try c.decodeIfPresent([Alias].self, forKey: .aliases) ?? []
        types = try c.decodeIfPresent([GrowthTypeConfig].self, forKey: .types) ?? []
    }

    enum CodingKeys: String, CodingKey { case aliases, types }
}

enum GrowthRulesError: LocalizedError, Equatable {
    case unknownTag(String)
    case unknownAliasTarget(header: String, target: String)
    case aliasConflict(header: String, growthType: String?, targets: [String])
    case defaultNotValid(typeID: String, tagID: String)
    case requiredNotInType(typeID: String, tagID: String)
    case unknownGrowthType(String)
    case emptyHeader

    var errorDescription: String? {
        switch self {
        case .unknownTag(let id): return "Growth rules reference unknown Tag '\(id)'."
        case .unknownAliasTarget(let header, let target): return "Alias '\(header)' points to unknown target '\(target)'."
        case .aliasConflict(let header, let type, let targets):
            return "Header '\(header)'\(type.map { " (\($0))" } ?? "") maps to more than one Tag: \(targets.joined(separator: ", "))."
        case .defaultNotValid(let typeID, let tagID): return "Default for '\(tagID)' in Growth Type '\(typeID)' does not match the Tag."
        case .requiredNotInType(let typeID, let tagID): return "Required Tag '\(tagID)' is not part of Growth Type '\(typeID)'."
        case .unknownGrowthType(let id): return "Unknown Growth Type '\(id)'."
        case .emptyHeader: return "An alias header must not be empty."
        }
    }
}

/// The one effective rule set: built-in Tag defaults ⊕ user increment, computed at read time and
/// never persisted as a third copy (§5.1). Construction validates; an invalid increment is rejected
/// whole rather than partly applied.
struct GrowthRules: Sendable {
    /// Rules file version at which Growth rules exist. Files still at `version: 1` keep the V1
    /// seeding behaviour and contribute no Growth rules.
    static let minimumRulesFileVersion = 2

    let version: String
    let types: [String: GrowthTypeConfig]
    private let aliasTable: [String: [String: GrowthAliasTarget]]   // growthType ("*" = all) → normalized header → target

    static let builtinTypes: [GrowthTypeConfig] = [
        GrowthTypeConfig(
            id: GrowthTypeID.pld, label: "PLD",
            tagIDs: [GrowthTagDictionary.growthDateTagID, "lab", "material", "growthTemperature", "oxygenPressure", "sampleHeight",
                     "frontEnergy", "laserOutputEnergy", "laserVoltage", "attenuator",
                     "prePulseCount", "prePulseFrequency", "growthPulseCount", "growthPulseFrequency",
                     "rheedGrid", "rheedFocus", "rheedX1", "rheedY1", "rheedX2", "rheedY2"],
            requiredTagIDs: ["material"]
        ),
        GrowthTypeConfig(
            id: GrowthTypeID.sputtering, label: "Sputtering",
            tagIDs: [GrowthTagDictionary.growthDateTagID, "lab", "material", "growthTemperature",
                     "sputterPower", "workingPressure", "depositionTime", "filmThickness"],
            requiredTagIDs: ["material"]
        )
    ]

    /// Built-in rules only (no user file).
    static let builtin: GrowthRules = {
        // Built-in data is validated by the test-suite; failing here would be a programming error.
        // swiftlint:disable:next force_try
        try! GrowthRules.make(increment: nil)
    }()

    static func make(increment: GrowthRulesIncrement?) throws -> GrowthRules {
        var types: [String: GrowthTypeConfig] = [:]
        for config in builtinTypes { types[config.id] = config }
        for config in increment?.types ?? [] { types[config.id] = config }
        for config in types.values { try validate(config) }

        var table: [String: [String: GrowthAliasTarget]] = [:]
        func insert(header: String, context: String, target: GrowthAliasTarget) throws {
            let key = GrowthTagDictionary.normalizedHeader(header)
            guard !key.isEmpty else { throw GrowthRulesError.emptyHeader }
            try validate(target: target, header: header)
            // A Tag's own ID and English label always mean that Tag; no alias may repoint them.
            if let own = canonicalTag(forHeaderKey: key), target != .tag(own) {
                throw GrowthRulesError.aliasConflict(header: header, growthType: context == "*" ? nil : context,
                                                     targets: [own, target.token].sorted())
            }
            if let existing = table[context]?[key], existing != target {
                throw GrowthRulesError.aliasConflict(header: header, growthType: context == "*" ? nil : context,
                                                     targets: [existing.token, target.token].sorted())
            }
            table[context, default: [:]][key] = target
        }
        for alias in GrowthTagDictionary.builtinAliases {
            let contexts = alias.growthTypes.isEmpty ? ["*"] : Array(alias.growthTypes)
            for context in contexts { try insert(header: alias.header, context: context, target: alias.target) }
        }
        for alias in increment?.aliases ?? [] {
            if let type = alias.growthType, types[type] == nil { throw GrowthRulesError.unknownGrowthType(type) }
            try insert(header: alias.header, context: alias.growthType ?? "*", target: GrowthAliasTarget(token: alias.target))
        }
        // A header defined for "all types" and a different target for one type is two Tags for one
        // header in that type's view; reject it instead of letting one silently win.
        for (context, entries) in table where context != "*" {
            for (key, target) in entries {
                if let general = table["*"]?[key], general != target {
                    throw GrowthRulesError.aliasConflict(header: key, growthType: context, targets: [general.token, target.token].sorted())
                }
            }
        }
        return GrowthRules(version: "\(GrowthTagDictionary.version)+\(fingerprint(of: increment))", types: types, aliasTable: table)
    }

    private init(version: String, types: [String: GrowthTypeConfig], aliasTable: [String: [String: GrowthAliasTarget]]) {
        self.version = version
        self.types = types
        self.aliasTable = aliasTable
    }

    private static func fingerprint(of increment: GrowthRulesIncrement?) -> String {
        guard let increment, !increment.aliases.isEmpty || !increment.types.isEmpty else { return "builtin" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(increment)
        } catch {
            AppLogger.shared.error(.import, "GrowthRules: rules increment could not be encoded for its fingerprint",
                                   metadata: ["reason": error.localizedDescription])
            data = Data()
        }
        return String(GrowthDigest.hex(String(decoding: data, as: UTF8.self)).prefix(12))
    }

    private static func validate(target: GrowthAliasTarget, header: String) throws {
        if case .tag(let id) = target {
            guard GrowthTagDictionary.tag(id) != nil else { throw GrowthRulesError.unknownAliasTarget(header: header, target: id) }
        }
    }

    private static func validate(_ config: GrowthTypeConfig) throws {
        for id in config.tagIDs where GrowthTagDictionary.tag(id) == nil { throw GrowthRulesError.unknownTag(id) }
        for id in config.requiredTagIDs where !config.tagIDs.contains(id) {
            throw GrowthRulesError.requiredNotInType(typeID: config.id, tagID: id)
        }
        for (id, value) in config.defaults {
            guard let tag = GrowthTagDictionary.tag(id), config.tagIDs.contains(id),
                  tag.isValidStoredValue(value) else {
                throw GrowthRulesError.defaultNotValid(typeID: config.id, tagID: id)
            }
        }
        for id in config.options.keys where GrowthTagDictionary.tag(id)?.kind != .text {
            throw GrowthRulesError.unknownTag(id)
        }
    }

    /// Resolves a header for a Growth Type. Tag IDs and English labels always resolve to their Tag.
    /// Returns `.failure` only when two rules disagree (cannot happen for a validated rule set).
    func resolve(header: String, growthTypeID: String) -> GrowthAliasTarget? {
        let key = GrowthTagDictionary.normalizedHeader(header)
        if let own = Self.canonicalTag(forHeaderKey: key) { return .tag(own) }
        return aliasTable[growthTypeID]?[key] ?? aliasTable["*"]?[key]
    }

    private static func canonicalTag(forHeaderKey key: String) -> String? {
        GrowthTagDictionary.tags.first {
            GrowthTagDictionary.normalizedHeader($0.id) == key || GrowthTagDictionary.normalizedHeader($0.label) == key
        }?.id
    }

    func config(for growthTypeID: String) -> GrowthTypeConfig? { types[growthTypeID] }

    /// Loads Growth rules from a Rules Book file's data. A file below the Growth rules version
    /// (today every real user file) contributes nothing, so V1 behaviour is unchanged.
    static func load(rulesFileData: Data?) throws -> GrowthRules {
        guard let rulesFileData,
              let object = rulesFileObject(rulesFileData),
              let version = object["version"] as? Int, version >= minimumRulesFileVersion,
              let section = object["growthRules"] else {
            return try make(increment: nil)
        }
        let sectionData = try JSONSerialization.data(withJSONObject: section)
        return try make(increment: try JSONDecoder().decode(GrowthRulesIncrement.self, from: sectionData))
    }

    /// The Rules Book file as a JSON object, or nil when it is not one. Not JSON at all is logged:
    /// the built-in Growth rules are used, and the log says why.
    private static func rulesFileObject(_ data: Data) -> [String: Any]? {
        do {
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            AppLogger.shared.warning(.import, "GrowthRules: Rules Book file is not JSON; using the built-in Growth rules",
                                     metadata: ["reason": error.localizedDescription])
            return nil
        }
    }
}
