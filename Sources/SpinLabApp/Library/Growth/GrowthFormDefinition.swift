import Foundation

/// The one form definition (design-growth-data-contract §5): Tag Dictionary + Growth Type
/// configuration (+ the Rules Book option lists). Desktop renders it with SwiftUI and the phone page
/// receives it as JSON; neither keeps a PLD field list of its own.
struct GrowthFormField: Hashable, Sendable, Identifiable {
    var tagID: String
    var label: String
    var kind: GrowthValueKind
    var unit: String?
    var isRequired: Bool
    /// Controlled choices for text Tags (Lab, Material). A typed value outside the list is accepted
    /// and kept as pending, never lost.
    var options: [String]
    /// Text shown pre-filled for a *new* Growth (a confirmed default from the Growth Type), else nil.
    var defaultText: String?

    var id: String { tagID }
    var displayLabel: String { unit.map { "\(label) (\($0))" } ?? label }
}

struct GrowthFormDefinition: Hashable, Sendable {
    var growthTypeID: String
    var growthTypeLabel: String
    var rulesVersion: String
    var fields: [GrowthFormField]

    static func availableTypes(rules: GrowthRules) -> [(id: String, label: String)] {
        let order = [GrowthTypeID.pld, GrowthTypeID.sputtering]
        return rules.types.values
            .sorted { (order.firstIndex(of: $0.id) ?? Int.max, $0.id) < (order.firstIndex(of: $1.id) ?? Int.max, $1.id) }
            .map { ($0.id, $0.label) }
    }

    static func make(rules: GrowthRules, growthTypeID: String, labOptions: [String] = [], materialOptions: [String] = []) -> GrowthFormDefinition? {
        guard let config = rules.config(for: growthTypeID) else { return nil }
        let fields: [GrowthFormField] = config.tagIDs.compactMap { tagID in
            guard let tag = GrowthTagDictionary.tag(tagID) else { return nil }
            var options = config.options[tagID] ?? []
            if options.isEmpty {
                if tagID == "lab" { options = labOptions }
                if tagID == "material" { options = materialOptions }
            }
            return GrowthFormField(
                tagID: tagID, label: tag.label, kind: tag.kind, unit: tag.canonicalUnit,
                isRequired: config.requiredTagIDs.contains(tagID), options: options,
                defaultText: config.defaults[tagID].flatMap(defaultText(for:)))
        }
        return GrowthFormDefinition(growthTypeID: config.id, growthTypeLabel: config.label, rulesVersion: rules.version, fields: fields)
    }

    private static func defaultText(for value: GrowthValue) -> String? {
        switch value {
        case .text(let text): return text
        case .double(let number): return number.rounded() == number ? String(Int(number)) : String(number)
        case .integer(let number): return String(number)
        case .boolean(let flag): return flag ? "yes" : "no"
        case .unknown: return nil
        }
    }

    /// Raw form input → the submission fields. Blank inputs are left out (unknown, not zero).
    func rawFields(from inputs: [String: String]) -> [GrowthRawField] {
        fields.compactMap { field in
            let text = (inputs[field.tagID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : GrowthRawField(field.tagID, text)
        }
    }

    /// Inputs that pre-fill an Edit form from a stored Growth (stored canonical values, nothing guessed).
    func inputs(from growth: LibraryGrowth) -> [String: String] {
        var inputs: [String: String] = [:]
        for field in fields {
            if field.tagID == GrowthTagDictionary.growthDateTagID {
                if let date = growth.occurredOn { inputs[field.tagID] = date }
            } else if let value = growth.parameters[field.tagID], let text = Self.defaultText(for: value) {
                inputs[field.tagID] = text
            }
        }
        return inputs
    }

    /// Initial inputs of a brand-new form: only confirmed defaults.
    var initialInputs: [String: String] {
        fields.reduce(into: [:]) { if let text = $1.defaultText { $0[$1.tagID] = text } }
    }

    /// JSON published to the phone page: the same fields, labels, units, options and required flags.
    func publishedJSON() -> [String: Any] {
        [
            "growthType": growthTypeID, "label": growthTypeLabel, "rulesVersion": rulesVersion,
            "fields": fields.map { f -> [String: Any] in
                var item: [String: Any] = ["tag": f.tagID, "label": f.label, "kind": f.kind.rawValue, "required": f.isRequired]
                if let unit = f.unit { item["unit"] = unit }
                if !f.options.isEmpty { item["options"] = f.options }
                if let d = f.defaultText { item["default"] = d }
                return item
            }
        ]
    }
}

/// The single read entry for the effective Growth rules (built-in Tag defaults ⊕ the user's increment
/// from the Rules Book file). An invalid Rules Book is reported, never silently replaced by defaults.
enum GrowthRulesSource {
    static func current(paths: RulesConfigPaths? = RuleLoader.currentBookPaths) -> Result<GrowthRules, Error> {
        guard let paths, FileManager.default.fileExists(atPath: paths.libraryImportRulesURL.path) else {
            return .success(.builtin)
        }
        do { return .success(try GrowthRules.load(rulesFileData: try Data(contentsOf: paths.libraryImportRulesURL))) }
        catch { return .failure(error) }
    }
}
