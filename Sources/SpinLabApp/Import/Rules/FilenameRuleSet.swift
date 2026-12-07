import Foundation

struct FilenameRuleSet: Decodable {
    // MARK: - Schema typealiases (physical location: Domain/Routing/FilenameRuleSetSchema.swift)
    typealias Operation = FilenameRuleSetSchema.Operation
    typealias MatchSpec = FilenameRuleSetSchema.MatchSpec
    typealias ConditionStandardization = FilenameRuleSetSchema.ConditionStandardization
    typealias MapRule = FilenameRuleSetSchema.MapRule
    typealias ConditionDefinition = FilenameRuleSetSchema.ConditionDefinition
    typealias Tokenization = FilenameRuleSetSchema.Tokenization
    typealias Source = FilenameRuleSetSchema.Source
    typealias SampleIdRules = FilenameRuleSetSchema.SampleIdRules
    typealias ChannelRules = FilenameRuleSetSchema.ChannelRules
    typealias ConditionRules = FilenameRuleSetSchema.ConditionRules
    typealias RegistryRules = FilenameRuleSetSchema.RegistryRules
    typealias ImportRules = FilenameRuleSetSchema.ImportRules
    typealias SubstrateEntry = FilenameRuleSetSchema.SubstrateEntry
    typealias SubstrateConfig = FilenameRuleSetSchema.SubstrateConfig

    // MARK: - Runtime-only result types (not Codable, evaluator output)

    struct ExtraConditionEvaluation {
        var values: [String: String]
        var warnings: [String]
    }

    struct SourcedConditionValue {
        var value: String
        var ruleRef: String
    }

    struct ExtraConditionEvaluationWithSources {
        var sourcedValues: [String: SourcedConditionValue]
        var warnings: [String]
        var values: [String: String] { sourcedValues.mapValues(\.value) }
    }

    // MARK: - Compiled substrate entry

    struct CompiledSubstrateEntry {
        var displayName: String
        var equalsKeysNormalized: Set<String>
        var containsNeedlesNormalized: [String]

        /// Set for materials: a `.contains` needle buried inside a longer word is not a hit
        /// ("Custom" does not name STO). "NbSTO", "NSTO111" and "STOsubstrate" still do.
        var ignoresMidWordContains = false

        /// Single-token/value hit test: `.equals` rules require an exact match against the
        /// normalized token itself; `.contains` rules require the token to contain the needle.
        /// This is the canonical equals-vs-contains semantics shared by every sample-identity
        /// matching entry point.
        func matches(token: String) -> Bool {
            equalsKeysNormalized.contains(FilenameRuleSet.normalizeForSubstrate(token))
                || containsNeedlesNormalized.contains(where: { contains($0, in: token) })
        }

        /// Whether the normalized `needle` occurs in `text` in a place that counts for this entry.
        func contains(_ needle: String, in text: String) -> Bool {
            guard ignoresMidWordContains else {
                return FilenameRuleSet.normalizeForSubstrate(text).contains(needle)
            }
            let raw = Array(text)
            // Each normalized character with the position it came from in `text`.
            let kept = raw.indices.flatMap { index in
                FilenameRuleSet.normalizeForSubstrate(String(raw[index])).map { (character: $0, source: index) }
            }
            let target = Array(needle)
            guard !target.isEmpty, kept.count >= target.count else { return false }
            func isLatinLetter(_ index: Int) -> Bool {
                raw.indices.contains(index) && raw[index].isASCII && raw[index].isLetter
            }
            return (0...(kept.count - target.count)).contains { start in
                let span = kept[start..<(start + target.count)]
                guard span.map(\.character) == target else { return false }
                return !(isLatinLetter(span.first!.source - 1) && isLatinLetter(span.last!.source + 1))
            }
        }

        /// Compound-segment hit test (e.g. a Registry substrate cell like "HF STO(111)"
        /// combining treatment + material + orientation in one string): `.equals` rules
        /// require an exact hit among `normalizedSegmentTokens` (the segment's word-split
        /// tokens); `.contains` rules test substring containment against the whole
        /// `normalizedSegment` text.
        func matches(normalizedSegmentTokens: [String], normalizedSegment: String) -> Bool {
            if normalizedSegmentTokens.contains(where: { equalsKeysNormalized.contains($0) }) {
                return true
            }
            return containsNeedlesNormalized.contains(where: { normalizedSegment.contains($0) })
        }
    }

    // MARK: - Compiled rule types

    struct CompiledMatchSpec {
        var spec: MatchSpec
        var generatedRegex: NSRegularExpression?
    }

    struct CompiledMapRule {
        var match: CompiledMatchSpec
        var value: String
        var transform: String?
    }

    struct MeasurementNameMatch {
        var value: String
        var ruleIndex: Int
        var ignoredLowerMatches: [String]
    }

    struct CompiledConditionDefinition {
        var standardization: ConditionStandardization?
        var rules: [CompiledMapRule]
    }

    struct CompiledRules {
        var sampleIdSpecs: [CompiledMatchSpec] = []
        var measurementNameRules: [CompiledMapRule] = []
        var measurementTagRules: [CompiledMapRule] = []
        var channelAliases: [String: String] = [:]
        var conditionRules: [String: CompiledConditionDefinition] = [:]
        var substrateMaterialEntries: [CompiledSubstrateEntry] = []
        var substrateTreatmentEntries: [CompiledSubstrateEntry] = []
        var substrateOrientationEntries: [CompiledSubstrateEntry] = []
        var originTreatmentDisplayNames: Set<String> = []
    }

    var version: Int
    var tokenization: Tokenization
    var sources: [Source]
    var sampleId: SampleIdRules
    var measurementNameRules: [MapRule]
    var measurementTagRules: [MapRule]
    var channel: ChannelRules
    var conditions: ConditionRules
    var conditionDefinitions: [ConditionDefinition]
    var registry: RegistryRules?
    var importRules: ImportRules?
    var substrateConfig: SubstrateConfig?

    var compiled: CompiledRules = CompiledRules()
    var loadWarnings: [String] = []

    private enum CodingKeys: String, CodingKey {
        case version
        case tokenization
        case sources
        case sampleId
        case measurementNameRules
        case measurementTagRules
        case channel
        case conditions
        case conditionDefinitions
        case registry
        case importRules
        case substrateConfig
    }

    init(
        version: Int,
        tokenization: Tokenization,
        sources: [Source],
        sampleId: SampleIdRules,
        measurementNameRules: [MapRule],
        measurementTagRules: [MapRule],
        channel: ChannelRules,
        conditions: ConditionRules,
        conditionDefinitions: [ConditionDefinition] = [],
        registry: RegistryRules?,
        importRules: ImportRules?,
        substrateConfig: SubstrateConfig?
    ) {
        self.version = version
        self.tokenization = tokenization
        self.sources = sources
        self.sampleId = sampleId
        self.measurementNameRules = measurementNameRules
        self.measurementTagRules = measurementTagRules
        self.channel = channel
        self.conditions = conditions
        self.conditionDefinitions = conditionDefinitions
        self.registry = registry
        self.importRules = importRules
        self.substrateConfig = substrateConfig
        compiled = CompiledRules()
        loadWarnings = []
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        tokenization = try container.decode(Tokenization.self, forKey: .tokenization)
        sources = try container.decode([Source].self, forKey: .sources)
        sampleId = try container.decodeIfPresent(SampleIdRules.self, forKey: .sampleId) ?? SampleIdRules()
        measurementNameRules = try container.decodeIfPresent([MapRule].self, forKey: .measurementNameRules) ?? []
        measurementTagRules = try container.decodeIfPresent([MapRule].self, forKey: .measurementTagRules) ?? []
        channel = try container.decode(ChannelRules.self, forKey: .channel)
        conditions = try container.decodeIfPresent(ConditionRules.self, forKey: .conditions) ?? ConditionRules()
        conditionDefinitions = try container.decodeIfPresent([ConditionDefinition].self, forKey: .conditionDefinitions) ?? []
        registry = try container.decodeIfPresent(RegistryRules.self, forKey: .registry)
        importRules = try container.decodeIfPresent(ImportRules.self, forKey: .importRules)
        substrateConfig = try container.decodeIfPresent(SubstrateConfig.self, forKey: .substrateConfig)
        compiled = CompiledRules()
        loadWarnings = []
    }

    mutating func compile() -> [String] {
        var warnings: [String] = []

        compiled.sampleIdSpecs = sampleId.matches.compactMap { spec -> CompiledMatchSpec? in
            guard spec.type == .startsWith else {
                warnings.append("sampleId: op '\(spec.type.rawValue)' is not valid for batch ID; rule skipped")
                return nil
            }
            let c = compileMatchSpec(spec, warnings: &warnings, label: "sampleId")
            return c.generatedRegex != nil ? c : nil
        }
        compiled.measurementNameRules = compileMapRules(measurementNameRules, warnings: &warnings, label: "measurementNameRules")
        compiled.measurementTagRules = compileMapRules(measurementTagRules, warnings: &warnings, label: "measurementTagRules")
        compileConditionDefinitions(warnings: &warnings)
        compileSubstrateConfigNeedles()

        compiled.channelAliases = channel.aliases.reduce(into: [:]) { partial, entry in
            partial[entry.key.lowercased()] = entry.value
        }

        return warnings
    }

    func sampleIDs(from tokens: [String]) -> [String] {
        var seen: Set<String> = []
        return tokens.compactMap { token in
            guard let normalized = normalizeSampleIDToken(token) else {
                return nil
            }
            guard seen.insert(normalized).inserted else {
                return nil
            }
            return normalized
        }
    }

    func sampleIDsWithSources(from tokens: [String]) -> [(value: String, ruleRef: String)] {
        var seen: Set<String> = []
        return tokens.compactMap { token in
            guard let result = normalizeSampleIDTokenWithSource(token) else {
                return nil
            }
            guard seen.insert(result.value).inserted else {
                return nil
            }
            return result
        }
    }

    func measurementName(from tokens: [String], fileExtension: String? = nil) -> String? {
        firstMatchWithIndex(from: compiled.measurementNameRules, tokens: tokens, fileExtension: fileExtension)?.value
    }

    func measurementNameWithSource(from tokens: [String], fileExtension: String? = nil) -> (value: String, ruleRef: String)? {
        guard let result = measurementNameMatch(from: tokens, fileExtension: fileExtension) else { return nil }
        return (result.value, RuleRef.measurementNameRule(index: result.ruleIndex))
    }

    func measurementNameMatch(from tokens: [String], fileExtension: String? = nil) -> MeasurementNameMatch? {
        guard let winner = firstMatchWithIndex(from: compiled.measurementNameRules, tokens: tokens, fileExtension: fileExtension) else {
            return nil
        }

        var ignored: [String] = []
        var seenIgnored: Set<String> = []

        for (idx, rule) in compiled.measurementNameRules.enumerated() where idx > winner.ruleIndex {
            guard ruleMatches(tokens: tokens, fileExtension: fileExtension, rule: rule) else {
                continue
            }
            guard rule.value != winner.value,
                  seenIgnored.insert(rule.value).inserted else {
                continue
            }
            ignored.append(rule.value)
        }

        return MeasurementNameMatch(
            value: winner.value,
            ruleIndex: winner.ruleIndex,
            ignoredLowerMatches: ignored
        )
    }

    func measurementTags(from tokens: [String]) -> [String] {
        collectMatchedRules(from: compiled.measurementTagRules, tokens: tokens).map(\.value)
    }

    func measurementTagsWithSources(from tokens: [String]) -> [(value: String, ruleRef: String)] {
        collectMatchedRules(from: compiled.measurementTagRules, tokens: tokens).map {
            ($0.value, RuleRef.measurementTagRule(index: $0.ruleIndex))
        }
    }

    func substrateTags(from tokens: [String]) -> [String] {
        var result: [String] = []
        for entry in compiled.substrateMaterialEntries
            + compiled.substrateTreatmentEntries
            + compiled.substrateOrientationEntries
        {
            if anyTokenHits(entry, tokens: tokens) {
                result.append(entry.displayName)
            }
        }
        return result
    }

    func substrateTagsWithSources(from tokens: [String]) -> [(value: String, ruleRef: String)] {
        var result: [(value: String, ruleRef: String)] = []
        for (idx, entry) in compiled.substrateMaterialEntries.enumerated() {
            if anyTokenHits(entry, tokens: tokens) {
                result.append((entry.displayName, RuleRef.substrateMaterial(index: idx)))
            }
        }
        for (idx, entry) in compiled.substrateTreatmentEntries.enumerated() {
            if anyTokenHits(entry, tokens: tokens) {
                result.append((entry.displayName, RuleRef.substrateTreatment(index: idx)))
            }
        }
        for (idx, entry) in compiled.substrateOrientationEntries.enumerated() {
            if anyTokenHits(entry, tokens: tokens) {
                result.append((entry.displayName, RuleRef.substrateOrientation(index: idx)))
            }
        }
        return result
    }

    func deviceName(from tokens: [String]) -> String? {
        conditionValue(for: ConditionFieldCatalog.deviceID, from: tokens)
    }

    func temperature(from tokens: [String]) -> String? {
        conditionValue(for: ConditionFieldCatalog.temperatureID, from: tokens)
    }

    func current(from tokens: [String]) -> String? {
        conditionValue(for: ConditionFieldCatalog.currentID, from: tokens)
    }

    func field(from tokens: [String]) -> String? {
        conditionValue(for: ConditionFieldCatalog.fieldID, from: tokens)
    }

    func extraConditionValues(from tokens: [String]) -> [String: String] {
        extraConditionEvaluation(from: tokens).values
    }

    func conditionEvaluation(from tokens: [String]) -> ExtraConditionEvaluation {
        let sourced = conditionEvaluationWithSources(from: tokens)
        return ExtraConditionEvaluation(values: sourced.values, warnings: sourced.warnings)
    }

    func conditionEvaluationWithSources(from tokens: [String]) -> ExtraConditionEvaluationWithSources {
        let allRuleIDs = compiled.conditionRules.keys.sorted()
        var sourcedValues: [String: SourcedConditionValue] = [:]
        var warnings: [String] = []

        for ruleID in allRuleIDs {
            guard let condDef = compiled.conditionRules[ruleID] else { continue }
            for (ruleIndex, rule) in condDef.rules.enumerated() {
                guard let matched = tokens.first(where: { tokenMatches(text: $0, compiled: rule.match) }) else { continue }
                let value: String
                let op = rule.match.spec.type
                if rule.value != "$MATCH" {
                    value = rule.value
                } else if op == .regex {
                    value = applyStandardization(
                        matched: matched,
                        transform: rule.transform,
                        standardization: condDef.standardization,
                        ruleID: ruleID,
                        ruleIndex: ruleIndex,
                        warnings: &warnings
                    )
                } else {
                    value = matched
                }
                let ref = RuleRef.conditionRule(id: ruleID, ruleIndex: ruleIndex)
                sourcedValues[ruleID] = SourcedConditionValue(value: value, ruleRef: ref)
                break
            }
        }

        return ExtraConditionEvaluationWithSources(sourcedValues: sourcedValues, warnings: warnings)
    }

    func extraConditionEvaluation(from tokens: [String]) -> ExtraConditionEvaluation {
        let evaluated = conditionEvaluation(from: tokens)
        var filtered = evaluated.values
        filtered.removeValue(forKey: ConditionFieldCatalog.deviceID)
        for id in ConditionFieldCatalog.builtInConditionIDs {
            filtered.removeValue(forKey: id)
        }
        return ExtraConditionEvaluation(values: filtered, warnings: evaluated.warnings)
    }

    func normalizeChannel(_ token: String) -> String? {
        compiled.channelAliases[token.lowercased()]
    }

    func normalizeChannelWithSource(_ token: String) -> (value: String, ruleRef: String)? {
        let key = token.lowercased()
        guard let value = compiled.channelAliases[key] else {
            return nil
        }
        return (value, RuleRef.channelAlias(normalizedKey: key))
    }

    // MARK: - Normalization (shared for substrate matching and FileRoutingSemanticRules)

    static func normalizeForSubstrate(_ token: String) -> String {
        token.uppercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: "（", with: "")
            .replacingOccurrences(of: "）", with: "")
    }

    // MARK: - Private compile helpers

    private func compileMatchSpec(_ spec: MatchSpec, warnings: inout [String], label: String) -> CompiledMatchSpec {
        var result = CompiledMatchSpec(spec: spec, generatedRegex: nil)
        let trimmed = spec.value.trimmingCharacters(in: .whitespacesAndNewlines)

        switch spec.type {
        case .equals, .contains, .fileExtension:
            if trimmed.isEmpty { warnings.append("\(label): empty value; rule never matches") }

        case .startsWith:
            guard !trimmed.isEmpty,
                  trimmed.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else {
                warnings.append("\(label): invalid starts-with value '\(spec.value)'; rule never matches")
                return result
            }
            let pattern = "^\(NSRegularExpression.escapedPattern(for: trimmed))\\d+$"
            result.generatedRegex = compileRegex(pattern, warnings: &warnings, label: label)

        case .unitSuffix:
            guard !trimmed.isEmpty else {
                warnings.append("\(label): empty unit-suffix value; rule never matches")
                return result
            }
            let pattern = "^-?\\d+(?:\\.\\d+)?(?:\(NSRegularExpression.escapedPattern(for: trimmed)))$"
            result.generatedRegex = compileRegex(pattern, warnings: &warnings, label: label)

        case .regex:
            guard !trimmed.isEmpty else {
                warnings.append("\(label): empty regex pattern; rule never matches")
                return result
            }
            // Regex semantics: pattern represents the unit suffix. Token must be
            // <signed number><optional whitespace><pattern>, anchored end-to-end.
            // Pattern itself is a regex sub-expression (alternation/character class allowed),
            // wrapped in a non-capturing group so anchoring isn't broken.
            let pattern = "^-?\\d+(?:\\.\\d+)?\\s*(?:\(trimmed))$"
            result.generatedRegex = compileRegex(pattern, warnings: &warnings, label: label)
        }

        return result
    }

    private func compileRegex(_ pattern: String, warnings: inout [String], label: String) -> NSRegularExpression? {
        guard !pattern.isEmpty else { return nil }
        do {
            return try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        } catch {
            warnings.append("Failed to compile regex for \(label): \(pattern)")
            return nil
        }
    }

    private func compileMapRules(_ rules: [MapRule], warnings: inout [String], label: String) -> [CompiledMapRule] {
        rules.map { rule in
            CompiledMapRule(
                match: compileMatchSpec(rule.match, warnings: &warnings, label: label),
                value: rule.value,
                transform: rule.transform
            )
        }
    }

    private mutating func compileConditionDefinitions(warnings: inout [String]) {
        compiled.conditionRules = [:]
        for definition in conditionDefinitions {
            let id = definition.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { continue }
            compiled.conditionRules[id] = CompiledConditionDefinition(
                standardization: definition.standardization,
                rules: compileMapRules(definition.matches, warnings: &warnings, label: id)
            )
        }
    }

    private mutating func compileSubstrateConfigNeedles() {
        compiled.substrateMaterialEntries = []
        compiled.substrateTreatmentEntries = []
        compiled.substrateOrientationEntries = []
        compiled.originTreatmentDisplayNames = []

        guard let substrateConfig else { return }

        compiled.substrateMaterialEntries = substrateConfig.materials.map {
            var entry = compileSubstrateEntry($0)
            entry.ignoresMidWordContains = true
            return entry
        }
        compiled.substrateTreatmentEntries = substrateConfig.treatments.map(compileSubstrateEntry)
        compiled.substrateOrientationEntries = substrateConfig.orientations.map(compileSubstrateEntry)

        // Detect origin treatment: displayName or any match value normalizes to "O"
        for entry in substrateConfig.treatments {
            let isOrigin = Self.normalizeForSubstrate(entry.displayName) == "O"
                || entry.matches.contains { Self.normalizeForSubstrate($0.value) == "O" }
            if isOrigin {
                compiled.originTreatmentDisplayNames.insert(entry.displayName)
            }
        }
    }

    private func compileSubstrateEntry(_ entry: SubstrateEntry) -> CompiledSubstrateEntry {
        var equalsKeys: Set<String> = []
        var containsNeedles: [String] = []

        let normalizedDisplayName = Self.normalizeForSubstrate(entry.displayName)
        if !normalizedDisplayName.isEmpty {
            equalsKeys.insert(normalizedDisplayName)
        }

        for match in entry.matches {
            let normalized = Self.normalizeForSubstrate(match.value)
            guard !normalized.isEmpty else { continue }
            switch match.type {
            case .equals:
                equalsKeys.insert(normalized)
            case .contains:
                containsNeedles.append(normalized)
            default:
                break
            }
        }

        return CompiledSubstrateEntry(
            displayName: entry.displayName,
            equalsKeysNormalized: equalsKeys,
            containsNeedlesNormalized: containsNeedles
        )
    }

    private func anyTokenHits(_ entry: CompiledSubstrateEntry, tokens: [String]) -> Bool {
        tokens.contains(where: entry.matches(token:))
    }

    private func normalizeSampleIDToken(_ token: String) -> String? {
        sampleIDMatch(in: token)?.value
    }

    private func normalizeSampleIDTokenWithSource(_ token: String) -> (value: String, ruleRef: String)? {
        sampleIDMatch(in: token)
    }

    /// Sample IDs stay token-based, but we also accept glued tokens like
    /// `20260430140313PN80` by scanning for a prefix + digits fragment.
    private func sampleIDMatch(in token: String) -> (value: String, ruleRef: String)? {
        let uppercased = token.uppercased()
        let usesBatchPrefixes = sampleId.matches.contains { $0.type == .startsWith }

        for (idx, spec) in compiled.sampleIdSpecs.enumerated() {
            if tokenMatches(text: uppercased, compiled: spec) {
                let ref = usesBatchPrefixes
                    ? RuleRef.sampleIdBatchPrefix(index: idx)
                    : RuleRef.sampleIdPattern(index: idx)
                return (uppercased, ref)
            }
        }

        for (idx, spec) in compiled.sampleIdSpecs.enumerated() {
            guard spec.spec.type == .startsWith else { continue }
            let prefix = spec.spec.value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !prefix.isEmpty else { continue }

            let pattern = "(?:^|[^A-Z])(\(NSRegularExpression.escapedPattern(for: prefix))\\d+)"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }

            let range = NSRange(uppercased.startIndex..<uppercased.endIndex, in: uppercased)
            guard let match = regex.firstMatch(in: uppercased, options: [], range: range),
                  match.numberOfRanges > 1,
                  let matchRange = Range(match.range(at: 1), in: uppercased) else {
                continue
            }

            let ref = usesBatchPrefixes
                ? RuleRef.sampleIdBatchPrefix(index: idx)
                : RuleRef.sampleIdPattern(index: idx)
            return (String(uppercased[matchRange]), ref)
        }

        return nil
    }

    private func firstMatchWithIndex(
        from rules: [CompiledMapRule],
        tokens: [String],
        fileExtension: String? = nil
    ) -> (value: String, ruleIndex: Int)? {
        for (idx, rule) in rules.enumerated() {
            if rule.match.spec.type == .fileExtension {
                if Self.matchesFileExtension(fileExtension, rawRuleValue: rule.match.spec.value) {
                    return (rule.value, idx)
                }
            } else {
                for token in tokens where tokenMatches(token: token, rule: rule) {
                    return (rule.value == "$MATCH" ? token : rule.value, idx)
                }
            }
        }
        return nil
    }

    private func ruleMatches(tokens: [String], fileExtension: String?, rule: CompiledMapRule) -> Bool {
        if rule.match.spec.type == .fileExtension {
            return Self.matchesFileExtension(fileExtension, rawRuleValue: rule.match.spec.value)
        }
        return tokens.contains(where: { tokenMatches(token: $0, rule: rule) })
    }

    private static func matchesFileExtension(_ fileExtension: String?, rawRuleValue: String) -> Bool {
        guard let ext = fileExtension?.trimmingCharacters(in: .whitespacesAndNewlines), !ext.isEmpty else {
            return false
        }
        let trimmedRule = rawRuleValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedRule = trimmedRule.hasPrefix(".") ? String(trimmedRule.dropFirst()) : trimmedRule
        guard !normalizedRule.isEmpty else { return false }
        let normalizedExt = ext.hasPrefix(".") ? String(ext.dropFirst()) : ext
        return normalizedExt.lowercased() == normalizedRule.lowercased()
    }

    private func collectMatchedRules(from rules: [CompiledMapRule], tokens: [String]) -> [(value: String, ruleIndex: Int)] {
        rules.enumerated().compactMap { (idx, rule) in
            tokens.contains(where: { tokenMatches(token: $0, rule: rule) }) ? (rule.value, idx) : nil
        }
    }

    private func tokenMatches(token: String, rule: CompiledMapRule) -> Bool {
        tokenMatches(text: token, compiled: rule.match)
    }

    private func tokenMatches(text: String, compiled: CompiledMatchSpec) -> Bool {
        let value = compiled.spec.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return false }

        switch compiled.spec.type {
        case .equals:
            return text.lowercased() == value.lowercased()
        case .contains:
            return text.lowercased().contains(value.lowercased())
        case .startsWith, .unitSuffix, .regex:
            guard let regex = compiled.generatedRegex else { return false }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            return regex.firstMatch(in: text, options: [], range: range) != nil
        case .fileExtension:
            return false
        }
    }

    private func conditionValue(for ruleID: String, from tokens: [String]) -> String? {
        conditionEvaluationWithSources(from: tokens).sourcedValues[ruleID]?.value
    }

    private func applyStandardization(
        matched: String,
        transform: String?,
        standardization: ConditionStandardization?,
        ruleID: String,
        ruleIndex: Int,
        warnings: inout [String]
    ) -> String {
        guard let standardization, let standardUnit = standardization.standardUnit else {
            return matched
        }
        guard let split = splitNumericUnitToken(matched),
              let numericValue = Double(split.number) else {
            return matched
        }
        let trimmedTransform = transform?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var workingValue = numericValue
        if !trimmedTransform.isEmpty {
            let evaluator = ConditionTransformExpressionEvaluator()
            do {
                workingValue = try evaluator.evaluate(trimmedTransform, value: numericValue)
            } catch {
                warnings.append("condition '\(ruleID)' rule \(ruleIndex): transform '\(trimmedTransform)' invalid: \(error)")
                return matched
            }
        }
        var finalDecimal = Decimal(string: String(workingValue)) ?? Decimal(workingValue)
        if let precision = standardization.parsedPrecision {
            finalDecimal = roundToPrecision(finalDecimal, precision: precision)
        }
        return "\(formatDecimal(finalDecimal))\(standardUnit)"
    }

    private func roundToPrecision(_ value: Decimal, precision: Decimal) -> Decimal {
        var v = value
        var p = precision
        var ratio = Decimal()
        NSDecimalDivide(&ratio, &v, &p, .plain)
        var rounded = Decimal()
        var ratioSource = ratio
        NSDecimalRound(&rounded, &ratioSource, 0, .plain)
        var result = Decimal()
        NSDecimalMultiply(&result, &rounded, &p, .plain)
        return result
    }

    private func splitNumericUnitToken(_ token: String) -> (number: String, unit: String)? {
        let pattern = #"^(-?\d+(?:\.\d+)?)(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(token.startIndex..<token.endIndex, in: token)
        guard let match = regex.firstMatch(in: token, options: [], range: range),
              match.numberOfRanges == 3,
              let numberRange = Range(match.range(at: 1), in: token),
              let unitRange = Range(match.range(at: 2), in: token) else {
            return nil
        }
        let number = String(token[numberRange])
        let unit = String(token[unitRange])
        guard !number.isEmpty, !unit.isEmpty else {
            return nil
        }
        return (number: number, unit: unit)
    }

    private func formatDecimal(_ value: Decimal) -> String {
        var mutable = value
        let raw = NSDecimalString(&mutable, Locale(identifier: "en_US_POSIX"))
        guard raw.contains(".") else {
            return raw
        }
        var normalized = raw
        while normalized.hasSuffix("0") {
            normalized.removeLast()
        }
        if normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        return normalized
    }

    static func fallback() -> FilenameRuleSet {
        FilenameRuleSet(
            version: 1,
            tokenization: Tokenization(separators: "_- ()", caseFold: "preserve"),
            sources: [.file, .parent, .grandparent],
            sampleId: SampleIdRules(matches: [
                MatchSpec(type: .startsWith, value: "PN"),
                MatchSpec(type: .startsWith, value: "PT"),
                MatchSpec(type: .startsWith, value: "SL")
            ]),
            measurementNameRules: [],
            measurementTagRules: [],
            channel: ChannelRules(aliases: [:]),
            conditions: ConditionRules(
                extraConditions: [
                    ConditionFieldCatalog.temperatureID: "",
                    ConditionFieldCatalog.currentID: "",
                    ConditionFieldCatalog.fieldID: ""
                ],
                tokenMapRules: [
                    ConditionFieldCatalog.deviceID: []
                ],
                displayLabels: ConditionFieldCatalog.builtInConditionLabels
            ),
            conditionDefinitions: [
                ConditionDefinition(
                    id: ConditionFieldCatalog.temperatureID,
                    displayName: ConditionFieldCatalog.builtInConditionLabels[ConditionFieldCatalog.temperatureID],
                    matches: []
                ),
                ConditionDefinition(
                    id: ConditionFieldCatalog.currentID,
                    displayName: ConditionFieldCatalog.builtInConditionLabels[ConditionFieldCatalog.currentID],
                    matches: []
                ),
                ConditionDefinition(
                    id: ConditionFieldCatalog.fieldID,
                    displayName: ConditionFieldCatalog.builtInConditionLabels[ConditionFieldCatalog.fieldID],
                    matches: []
                ),
                ConditionDefinition(
                    id: ConditionFieldCatalog.deviceID,
                    displayName: ConditionFieldCatalog.builtInConditionLabels[ConditionFieldCatalog.deviceID],
                    matches: []
                )
            ],
            registry: nil,
            importRules: ImportRules(
                supportedFileExtensions: ["csv", "txt", "dat", "lvm", "ibw"],
                ignoredFileExtensions: ["gph"]
            ),
            substrateConfig: nil
        )
    }

    /// A fully inert rule set: no sample-ID patterns, no supported/ignored extensions, no
    /// workflow/condition/substrate rules. Used only when the active Rule Book is unavailable
    /// (unconfigured, incomplete, or undecodable) in normal production runtime — deliberately
    /// distinct from `fallback()`, which carries real usable defaults and exists solely for
    /// tests, dev fixtures, and migration tooling. An empty rule set makes every downstream
    /// consumer fail closed (nothing matches, nothing imports) instead of silently producing
    /// plausible-looking decisions from built-in data the user never configured.
    static func empty() -> FilenameRuleSet {
        FilenameRuleSet(
            version: 0,
            tokenization: Tokenization(separators: "_- ()", caseFold: "preserve"),
            sources: [.file],
            sampleId: SampleIdRules(matches: []),
            measurementNameRules: [],
            measurementTagRules: [],
            channel: ChannelRules(aliases: [:]),
            conditions: ConditionRules(),
            conditionDefinitions: [],
            registry: nil,
            importRules: ImportRules(supportedFileExtensions: [], ignoredFileExtensions: []),
            substrateConfig: nil
        )
    }
}
