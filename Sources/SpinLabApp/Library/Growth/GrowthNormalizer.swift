import Foundation

struct GrowthRawField: Hashable, Sendable {
    var key: String
    var value: String

    init(_ key: String, _ value: String) {
        self.key = key
        self.value = value
    }
}

/// Where the raw input came from. Interactive input (a form) must be correct; historical input
/// (Excel/Registry/old records) keeps ambiguous text as pending instead of guessing or rejecting
/// the whole record. Confirmed PLD historical conventions (2 Hz, no attenuator mentioned = none)
/// apply only when a historical adapter asks for them, with their source recorded.
enum GrowthInputOrigin: Hashable, Sendable {
    case interactive
    case historical(pldConventions: Bool)

    var isHistorical: Bool {
        if case .historical = self { return true }
        return false
    }

    var appliesPLDConventions: Bool {
        if case .historical(let pld) = self { return pld }
        return false
    }
}

struct GrowthIssue: Hashable, Sendable, LocalizedError {
    enum Code: String, Hashable, Sendable {
        case unknownGrowthType
        case tagNotInType
        case missingRequired
        case nonFiniteValue
        case notWholeNumber
        case belowMinimum
        case unsupportedUnit
        case unparseable
        case missingYear
        case conflictingValues
        case invalidOccurrenceDate
    }

    var code: Code
    var key: String
    var detail: String

    var errorDescription: String? { "\(key): \(detail)" }
}

struct GrowthNormalizationResult: Sendable {
    var occurredOn: String?
    var parameters: [String: GrowthValue] = [:]
    var provenance: [String: GrowthProvenance] = [:]
    var pending: [GrowthPendingItem] = []
    var issues: [GrowthIssue] = []

    var isValid: Bool { issues.isEmpty }
}

/// Canonical normalisation: raw, source-specific fields → Tag IDs, types and canonical units.
/// Unambiguous conversion is automatic; ambiguous optional text is kept raw and pending; definitely
/// illegal values (non-finite, fractional integers, below range, conflicting duplicates) are
/// rejected. Nothing is guessed.
enum GrowthNormalizer {
    private static let rankExplicit = 2
    private static let rankInferred = 1
    private static let rankDefault = 0

    private struct Candidate {
        var value: GrowthValue
        var provenance: GrowthProvenance
        var rank: Int
    }

    private enum Parsed {
        case value(GrowthValue, GrowthProvenance)
        case pending(GrowthPendingItem.Reason)
        case issue(GrowthIssue.Code, String)
    }

    private struct Builder {
        var candidates: [String: Candidate] = [:]
        var occurredOn: Candidate?
        var pending: [GrowthPendingItem] = []
        var issues: [GrowthIssue] = []

        mutating func assign(_ tagID: String, _ candidate: Candidate, key: String) {
            if tagID == GrowthTagDictionary.growthDateTagID {
                occurredOn = merged(existing: occurredOn, incoming: candidate, tagID: tagID, key: key)
            } else {
                candidates[tagID] = merged(existing: candidates[tagID], incoming: candidate, tagID: tagID, key: key)
            }
        }

        private mutating func merged(existing: Candidate?, incoming: Candidate, tagID: String, key: String) -> Candidate {
            guard let existing else { return incoming }
            if existing.value == incoming.value { return existing.rank >= incoming.rank ? existing : incoming }
            if existing.rank != incoming.rank { return existing.rank > incoming.rank ? existing : incoming }
            issues.append(GrowthIssue(code: .conflictingValues, key: key,
                                      detail: "\(tagID) was given two different values (\(existing.value.canonicalText) and \(incoming.value.canonicalText))."))
            return existing
        }
    }

    static func normalize(
        fields: [GrowthRawField],
        growthTypeID: String,
        origin: GrowthInputOrigin,
        rules: GrowthRules,
        enforceRequired: Bool,
        allowedExtraTagIDs: Set<String> = []
    ) -> GrowthNormalizationResult {
        guard let config = rules.config(for: growthTypeID) else {
            return GrowthNormalizationResult(issues: [GrowthIssue(code: .unknownGrowthType, key: growthTypeID, detail: "Unknown Growth Type.")])
        }
        var builder = Builder()

        for field in fields {
            let raw = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let target = rules.resolve(header: field.key, growthTypeID: growthTypeID) else {
                builder.pending.append(GrowthPendingItem(key: field.key, raw: raw, reason: .unrecognizedField))
                continue
            }
            switch target {
            case .tag(let tagID):
                guard let tag = GrowthTagDictionary.tag(tagID) else { continue }
                if isUnknownText(raw) {
                    if tag.kind == .boolean, !raw.isEmpty { builder.assign(tagID, explicit(.unknown, raw: raw, kind: .entered), key: field.key) }
                    continue
                }
                apply(parse(tag: tag, raw: raw, config: config, origin: origin), tag: tag, key: field.key, raw: raw, config: config, origin: origin, builder: &builder)
            case .energyComposite:
                if isUnknownText(raw) { continue }
                applyEnergy(raw: raw, key: field.key, origin: origin, builder: &builder)
            case .pulseComposite:
                if isUnknownText(raw) { continue }
                applyPulses(raw: raw, key: field.key, growthTypeID: growthTypeID, origin: origin, builder: &builder)
            }
        }

        applyConventionsAndDefaults(config: config, rules: rules, growthTypeID: growthTypeID, origin: origin, builder: &builder)

        let allowed = Set(config.tagIDs).union(allowedExtraTagIDs)
        for (tagID, candidate) in builder.candidates where !allowed.contains(tagID) && candidate.provenance.kind != .defaulted {
            builder.issues.append(GrowthIssue(code: .tagNotInType, key: tagID, detail: "\(tagID) is not a field of Growth Type \(growthTypeID)."))
        }
        if enforceRequired {
            for tagID in config.requiredTagIDs {
                let present: Bool
                if tagID == GrowthTagDictionary.growthDateTagID {
                    present = builder.occurredOn != nil
                } else if let candidate = builder.candidates[tagID], candidate.value != .unknown {
                    present = true
                } else {
                    present = false
                }
                if !present {
                    builder.issues.append(GrowthIssue(code: .missingRequired, key: tagID, detail: "\(tagID) is required for Growth Type \(growthTypeID)."))
                }
            }
        }

        var result = GrowthNormalizationResult()
        if case .text(let date)? = builder.occurredOn?.value { result.occurredOn = date }
        if let dateCandidate = builder.occurredOn { result.provenance[GrowthTagDictionary.growthDateTagID] = dateCandidate.provenance }
        for (tagID, candidate) in builder.candidates where allowed.contains(tagID) || candidate.provenance.kind == .defaulted {
            result.parameters[tagID] = candidate.value
            result.provenance[tagID] = candidate.provenance
        }
        result.pending = builder.pending
        result.issues = builder.issues
        return result
    }

    // MARK: - Applying parse outcomes

    private static func explicit(_ value: GrowthValue, raw: String, kind: GrowthProvenance.Kind) -> Candidate {
        Candidate(value: value, provenance: GrowthProvenance(kind: kind, raw: raw, rule: nil), rank: rankExplicit)
    }

    private static func apply(_ parsed: Parsed, tag: GrowthTagDefinition, key: String, raw: String, config: GrowthTypeConfig,
                              origin: GrowthInputOrigin, builder: inout Builder) {
        switch parsed {
        case .value(let value, let provenance):
            builder.assign(tag.id, Candidate(value: value, provenance: provenance, rank: rankExplicit), key: key)
            if tag.kind == .text, let options = config.options[tag.id], !options.isEmpty,
               !options.contains(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) {
                builder.pending.append(GrowthPendingItem(key: key, raw: raw, reason: .notInConfiguredOptions))
            }
        case .pending(let reason):
            if origin.isHistorical {
                builder.pending.append(GrowthPendingItem(key: key, raw: raw, reason: reason))
            } else {
                builder.issues.append(GrowthIssue(code: issueCode(for: reason), key: key, detail: "Could not read '\(raw)' as \(tag.label)."))
            }
        case .issue(let code, let detail):
            builder.issues.append(GrowthIssue(code: code, key: key, detail: detail))
        }
    }

    private static func issueCode(for reason: GrowthPendingItem.Reason) -> GrowthIssue.Code {
        switch reason {
        case .unsupportedUnit: return .unsupportedUnit
        case .missingYear: return .missingYear
        default: return .unparseable
        }
    }

    // MARK: - Per-Tag parsing

    private static func parse(tag: GrowthTagDefinition, raw: String, config: GrowthTypeConfig, origin: GrowthInputOrigin) -> Parsed {
        switch tag.kind {
        case .double, .integer: return parseNumber(tag: tag, raw: raw, origin: origin)
        case .boolean: return parseBoolean(raw: raw)
        case .date: return parseDate(raw: raw)
        case .text: return .value(.text(canonicalText(raw, options: config.options[tag.id])), GrowthProvenance(kind: .entered, raw: raw, rule: nil))
        }
    }

    private static func canonicalText(_ raw: String, options: [String]?) -> String {
        guard let options, let match = options.first(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) else { return raw }
        return match
    }

    private static let numberPattern = try! NSRegularExpression(pattern: #"^([+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?)\s*(.*)$"#)
    private static let nonFinitePattern = try! NSRegularExpression(pattern: #"^[+-]?(nan|inf|infinity)\b"#, options: [.caseInsensitive])

    private static func parseNumber(tag: GrowthTagDefinition, raw: String, origin: GrowthInputOrigin) -> Parsed {
        let whole = NSRange(raw.startIndex..., in: raw)
        if nonFinitePattern.firstMatch(in: raw, range: whole) != nil {
            return .issue(.nonFiniteValue, "\(tag.label) must be a finite number.")
        }
        guard let match = numberPattern.firstMatch(in: raw, range: whole),
              let numberRange = Range(match.range(at: 1), in: raw),
              let unitRange = Range(match.range(at: 2), in: raw) else {
            return .pending(.unparseable)
        }
        let numberText = String(raw[numberRange])
        let unit = raw[unitRange].lowercased().filter { !$0.isWhitespace }
        guard let factor = tag.acceptedUnits[unit] ?? (origin.isHistorical ? tag.historicalUnits[unit] : nil) else {
            return .pending(.unsupportedUnit)
        }
        guard let number = Decimal(string: numberText) else {
            return .issue(.nonFiniteValue, "\(tag.label) is out of range.")
        }
        let converted = number * factor
        let doubleValue = NSDecimalNumber(decimal: converted).doubleValue
        guard doubleValue.isFinite else { return .issue(.nonFiniteValue, "\(tag.label) must be a finite number.") }
        if !tag.satisfiesMinimum(doubleValue) {
            return .issue(.belowMinimum, "\(tag.label) is below the allowed range.")
        }
        let provenance = GrowthProvenance(kind: unit.isEmpty ? .entered : .converted, raw: raw, rule: nil)
        if tag.kind == .integer {
            var rounded = Decimal()
            var source = converted
            NSDecimalRound(&rounded, &source, 0, .plain)
            guard rounded == converted, abs(doubleValue) < 9_000_000_000_000_000 else {
                return .issue(.notWholeNumber, "\(tag.label) must be a whole number.")
            }
            return .value(.integer(Int(NSDecimalNumber(decimal: converted).int64Value)), provenance)
        }
        return .value(.double(doubleValue), provenance)
    }

    private static let negationPattern = try! NSRegularExpression(pattern: #"(无|没有|没|未|不)\s*(带|用|加)?\s*衰减"#)

    private static func parseBoolean(raw: String) -> Parsed {
        let lowered = raw.lowercased().filter { !$0.isWhitespace }
        let provenance = GrowthProvenance(kind: .entered, raw: raw, rule: nil)
        switch lowered {
        case "true", "yes", "y", "1", "是", "有": return .value(.boolean(true), provenance)
        case "false", "no", "n", "0", "否", "无": return .value(.boolean(false), provenance)
        default: break
        }
        if lowered.contains("衰减") {
            let negated = negationPattern.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil
            return .value(.boolean(!negated), GrowthProvenance(kind: .converted, raw: raw, rule: nil))
        }
        return .pending(.ambiguousValue)
    }

    private static let fullDatePattern = try! NSRegularExpression(pattern: #"^(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*日?$"#)
    private static let noYearPattern = try! NSRegularExpression(pattern: #"^(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*日?$"#)

    private static func parseDate(raw: String) -> Parsed {
        let range = NSRange(raw.startIndex..., in: raw)
        if let match = fullDatePattern.firstMatch(in: raw, range: range) {
            func part(_ i: Int) -> Int? { Range(match.range(at: i), in: raw).flatMap { Int(raw[$0]) } }
            guard let year = part(1), let month = part(2), let day = part(3) else { return .pending(.unparseable) }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC")!
            let components = DateComponents(year: year, month: month, day: day)
            guard let date = calendar.date(from: components),
                  calendar.dateComponents([.year, .month, .day], from: date) == components else {
                return .issue(.invalidOccurrenceDate, "'\(raw)' is not a real calendar date.")
            }
            let text = String(format: "%04d-%02d-%02d", year, month, day)
            return .value(.text(text), GrowthProvenance(kind: text == raw ? .entered : .converted, raw: raw, rule: nil))
        }
        if noYearPattern.firstMatch(in: raw, range: range) != nil { return .pending(.missingYear) }
        return .pending(.unparseable)
    }

    // MARK: - Composite historical columns

    private static func applyEnergy(raw: String, key: String, origin: GrowthInputOrigin, builder: inout Builder) {
        let energyTag = GrowthTagDictionary.tag("frontEnergy")!
        switch parseNumber(tag: energyTag, raw: raw, origin: origin) {
        case .value(let value, let provenance):
            builder.assign(energyTag.id, Candidate(value: value, provenance: provenance, rank: rankExplicit), key: key)
            return
        case .issue(let code, let detail):
            builder.issues.append(GrowthIssue(code: code, key: key, detail: detail))
            return
        case .pending:
            break
        }
        guard let components = RegistryGrowthEnergyMapper.parseRegistry(raw) else {
            reportAmbiguous(raw: raw, key: key, origin: origin, builder: &builder)
            return
        }
        let provenance = GrowthProvenance(kind: .converted, raw: raw, rule: "registry-energy")
        let parts: [(String, Double?)] = [("frontEnergy", components.primary), ("laserOutputEnergy", components.output), ("laserVoltage", components.voltage)]
        for (tagID, value) in parts {
            guard let value, let tag = GrowthTagDictionary.tag(tagID) else { continue }
            guard value.isFinite else {
                builder.issues.append(GrowthIssue(code: .nonFiniteValue, key: key, detail: "\(tag.label) must be a finite number."))
                continue
            }
            builder.assign(tagID, Candidate(value: .double(value), provenance: provenance, rank: rankExplicit), key: key)
        }
        if raw.contains("衰减") {
            let negated = negationPattern.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil
            builder.assign("attenuator", Candidate(value: .boolean(!negated),
                                                  provenance: GrowthProvenance(kind: .inferred, raw: raw, rule: "energy-text-attenuator"),
                                                  rank: rankInferred), key: key)
        }
    }

    private static func applyPulses(raw: String, key: String, growthTypeID: String, origin: GrowthInputOrigin, builder: inout Builder) {
        guard let detail = RegistryGrowthPulseMapper.parseDetailed(raw) else {
            reportAmbiguous(raw: raw, key: key, origin: origin, builder: &builder)
            return
        }
        let provenance = GrowthProvenance(kind: .converted, raw: raw, rule: "registry-pulses")
        builder.assign("prePulseCount", Candidate(value: .integer(detail.pulse.preCount), provenance: provenance, rank: rankExplicit), key: key)
        builder.assign("growthPulseCount", Candidate(value: .integer(detail.pulse.growthCount), provenance: provenance, rank: rankExplicit), key: key)
        let frequencies: [(String, Int, Bool)] = [
            ("prePulseFrequency", detail.pulse.preHz, detail.preHzOmitted),
            ("growthPulseFrequency", detail.pulse.growthHz, detail.growthHzOmitted)
        ]
        for (tagID, hz, omitted) in frequencies {
            if !omitted {
                builder.assign(tagID, Candidate(value: .double(Double(hz)), provenance: provenance, rank: rankExplicit), key: key)
            } else if origin.appliesPLDConventions && growthTypeID == GrowthTypeID.pld {
                builder.assign(tagID, defaultCandidate(.double(Double(hz)), rule: pulseFrequencyRule), key: key)
            }
        }
    }

    private static func reportAmbiguous(raw: String, key: String, origin: GrowthInputOrigin, builder: inout Builder) {
        if origin.isHistorical {
            builder.pending.append(GrowthPendingItem(key: key, raw: raw, reason: .ambiguousValue))
        } else {
            builder.issues.append(GrowthIssue(code: .unparseable, key: key, detail: "Could not read '\(raw)'."))
        }
    }

    // MARK: - Conventions and defaults

    static let pulseFrequencyRule = "pld.historical.pulseFrequency=2Hz"
    static let attenuatorRule = "pld.historical.attenuator=false"

    private static func defaultCandidate(_ value: GrowthValue, rule: String) -> Candidate {
        Candidate(value: value, provenance: GrowthProvenance(kind: .defaulted, raw: nil, rule: rule), rank: rankDefault)
    }

    private static func applyConventionsAndDefaults(config: GrowthTypeConfig, rules: GrowthRules, growthTypeID: String,
                                                    origin: GrowthInputOrigin, builder: inout Builder) {
        if origin.appliesPLDConventions && growthTypeID == GrowthTypeID.pld {
            if builder.candidates["attenuator"] == nil {
                builder.assign("attenuator", defaultCandidate(.boolean(false), rule: attenuatorRule), key: "attenuator")
            }
            for (count, frequency) in [("prePulseCount", "prePulseFrequency"), ("growthPulseCount", "growthPulseFrequency")]
            where builder.candidates[count] != nil && builder.candidates[frequency] == nil {
                builder.assign(frequency, defaultCandidate(.double(2), rule: pulseFrequencyRule), key: frequency)
            }
        }
        // Rules Book defaults fill empty form fields only; they never rewrite historical records.
        guard !origin.isHistorical else { return }
        for (tagID, value) in config.defaults.sorted(by: { $0.key < $1.key }) {
            if tagID == GrowthTagDictionary.growthDateTagID {
                if builder.occurredOn == nil, case .text = value {
                    builder.assign(tagID, defaultCandidate(value, rule: "rules:\(rules.version)"), key: tagID)
                }
            } else if builder.candidates[tagID] == nil {
                builder.assign(tagID, defaultCandidate(value, rule: "rules:\(rules.version)"), key: tagID)
            }
        }
    }

    // MARK: - Stored-value validation

    /// Whether an already-typed value (a Rules Book default) satisfies the same contract that
    /// interactive and file input must satisfy: finite, in range, whole where required, a real
    /// calendar date in canonical form.
    static func isValidStoredValue(_ value: GrowthValue, for tag: GrowthTagDefinition) -> Bool {
        guard let typed = value.coerced(to: tag.kind) else { return false }
        switch typed {
        case .double(let number):
            return number.isFinite && tag.satisfiesMinimum(number)
        case .integer(let number):
            return tag.satisfiesMinimum(Double(number))
        case .text(let text):
            guard tag.kind == .date else { return true }
            if case .value(.text(let canonical), _) = parseDate(raw: text), canonical == text { return true }
            return false
        case .boolean:
            return true
        case .unknown:
            return false
        }
    }

    // MARK: - Helpers

    private static let unknownTokens: Set<String> = ["", "-", "—", "?", "n/a", "na", "unknown", "未知", "未记", "未记录", "不详"]

    static func isUnknownText(_ raw: String) -> Bool {
        unknownTokens.contains(raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}
