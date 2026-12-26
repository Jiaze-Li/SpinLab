import Foundation
import Testing
@testable import SpinLabApp

@Suite("Growth normalisation and Tag Dictionary (phase A: AC1, AC2)")
struct GrowthNormalizerTests {
    private func normalize(_ fields: [(String, String)], type: String = GrowthTypeID.pld,
                           origin: GrowthInputOrigin = .interactive, required: Bool = false,
                           rules: GrowthRules = .builtin) -> GrowthNormalizationResult {
        GrowthNormalizer.normalize(fields: fields.map { GrowthRawField($0.0, $0.1) }, growthTypeID: type,
                                   origin: origin, rules: rules, enforceRequired: required)
    }

    // MARK: Dictionary

    @Test("Every dictionary Tag has a unique ID, an English label, and a unit table consistent with its kind")
    func dictionaryIsConsistent() {
        let ids = GrowthTagDictionary.tags.map(\.id)
        #expect(Set(ids).count == ids.count)
        for tag in GrowthTagDictionary.tags {
            #expect(!tag.label.isEmpty && tag.label.allSatisfy { $0.isASCII })
            if tag.kind == .double || tag.kind == .integer { #expect(tag.acceptedUnits[""] == 1) }
            if tag.canonicalUnit != nil { #expect(!tag.acceptedUnits.isEmpty) }
        }
        #expect(GrowthTagDictionary.tag("rheedGrid")?.canonicalUnit == nil, "unconfirmed units are not invented")
        for alias in GrowthTagDictionary.builtinAliases {
            if case .tag(let id) = alias.target { #expect(GrowthTagDictionary.tag(id) != nil) }
        }
    }

    // MARK: Units and conversions

    @Test("Oxygen pressure variants all normalise to 100 mTorr; magnetic-field style units elsewhere are not converted")
    func oxygenPressureVariants() {
        for raw in ["100", "100mT", "100 mt", "100 mTorr", "0.1 Torr", "1e-1 torr"] {
            let result = normalize([("oxygenPressure", raw)])
            #expect(result.isValid, Comment(rawValue: raw))
            #expect(result.parameters["oxygenPressure"] == .double(100), Comment(rawValue: raw))
        }
        let field = normalize([("sampleHeight", "60 mT")], origin: .historical(pldConventions: true))
        #expect(field.parameters["sampleHeight"] == nil)
        #expect(field.pending.first?.reason == .unsupportedUnit && field.pending.first?.raw == "60 mT")
    }

    @Test("Energy: full triple splits into front energy, laser output and voltage; bare main energy is front energy")
    func energyComponents() {
        let triple = normalize([("能量", "镜前60mJ，激光252mJ (22.1kV)")], origin: .historical(pldConventions: true))
        #expect(triple.isValid && triple.pending.isEmpty)
        #expect(triple.parameters["frontEnergy"] == .double(60))
        #expect(triple.parameters["laserOutputEnergy"] == .double(252))
        #expect(triple.parameters["laserVoltage"] == .double(22.1))
        #expect(triple.provenance["frontEnergy"]?.raw == "镜前60mJ，激光252mJ (22.1kV)")

        let bare = normalize([("能量", "160mJ")], origin: .historical(pldConventions: true))
        #expect(bare.parameters["frontEnergy"] == .double(160) && bare.parameters["laserOutputEnergy"] == nil)
        #expect(normalize([("镜前能量", "160")], origin: .historical(pldConventions: true)).parameters["frontEnergy"] == .double(160))
    }

    @Test("Energy text with an unattributable second number stays pending instead of being guessed")
    func ambiguousEnergyIsKeptRaw() {
        let raw = "衰减镜220mJ (25.1kV) 镜前57mJ"
        let historical = normalize([("能量", raw)], origin: .historical(pldConventions: true))
        #expect(historical.isValid)
        #expect(historical.parameters["frontEnergy"] == nil)
        #expect(historical.pending == [GrowthPendingItem(key: "能量", raw: raw, reason: .ambiguousValue)])
        #expect(!normalize([("能量", raw)]).isValid, "interactive input must be correct")
    }

    @Test("Pulses: explicit and omitted frequencies, recorded default source, explicit value wins")
    func pulseColumn() {
        let both = normalize([("预打/生长次数", "1000 (2Hz) / 2000 (5Hz)")], origin: .historical(pldConventions: true))
        #expect(both.parameters["prePulseCount"] == .integer(1000) && both.parameters["growthPulseCount"] == .integer(2000))
        #expect(both.parameters["prePulseFrequency"] == .double(2) && both.parameters["growthPulseFrequency"] == .double(5))
        #expect(both.provenance["prePulseFrequency"]?.kind == .converted)

        let omitted = normalize([("预打/生长次数", "1000/2000")], origin: .historical(pldConventions: true))
        #expect(omitted.parameters["prePulseFrequency"] == .double(2) && omitted.parameters["growthPulseFrequency"] == .double(2))
        #expect(omitted.provenance["growthPulseFrequency"]?.kind == .defaulted)
        #expect(omitted.provenance["growthPulseFrequency"]?.rule == GrowthNormalizer.pulseFrequencyRule)

        // Without the historical PLD convention an omitted frequency is NOT invented.
        let interactive = normalize([("预打/生长次数", "1000/2000")])
        #expect(interactive.parameters["prePulseFrequency"] == nil && interactive.parameters["growthPulseCount"] == .integer(2000))

        // An explicit separate frequency beats the convention default.
        let explicit = normalize([("预打/生长次数", "1000/2000"), ("growthPulseFrequency", "5 Hz")], origin: .historical(pldConventions: true))
        #expect(explicit.isValid && explicit.parameters["growthPulseFrequency"] == .double(5))
    }

    @Test("Historical 厚度 means growth pulses in PLD, even when the old column recorded it as '2000 ps'")
    func historicalThicknessIsPulses() {
        for raw in ["2000", "2000 ps", "2000ps"] {
            let result = normalize([("厚度", raw)], origin: .historical(pldConventions: true))
            #expect(result.parameters["growthPulseCount"] == .integer(2000), Comment(rawValue: raw))
            #expect(result.parameters["filmThickness"] == nil)
        }
        // ps is not a pulse unit for ordinary input and 厚度 means nothing for Sputtering here.
        #expect(!normalize([("growthPulseCount", "2000 ps")]).isValid)
        let sputter = normalize([("厚度", "7")], type: GrowthTypeID.sputtering, origin: .historical(pldConventions: false))
        #expect(sputter.parameters.isEmpty && sputter.pending.first?.reason == .unrecognizedField)
    }

    @Test("Attenuator: omitted = false only under the historical PLD convention; mention, negation and unknown are distinct")
    func attenuatorSemantics() {
        let omitted = normalize([("oxygenPressure", "100")], origin: .historical(pldConventions: true))
        #expect(omitted.parameters["attenuator"] == .boolean(false) && omitted.provenance["attenuator"]?.kind == .defaulted)
        #expect(normalize([("oxygenPressure", "100")]).parameters["attenuator"] == nil)
        #expect(normalize([("oxygenPressure", "100")], origin: .historical(pldConventions: false)).parameters["attenuator"] == nil)

        #expect(normalize([("能量", "衰减镜220mJ (25.1kV)")], origin: .historical(pldConventions: true)).parameters["attenuator"] == .boolean(true))
        #expect(normalize([("能量", "110mJ (20.2kV)，无衰减")], origin: .historical(pldConventions: true)).parameters["attenuator"] == .boolean(false))
        #expect(normalize([("attenuator", "无衰减")]).parameters["attenuator"] == .boolean(false))
        #expect(normalize([("attenuator", "衰减镜")]).parameters["attenuator"] == .boolean(true))
        #expect(normalize([("attenuator", "未知")]).parameters["attenuator"] == GrowthValue.unknown)
        // An explicit value always beats the text inference and the default.
        let explicit = normalize([("能量", "衰减镜220mJ (25.1kV)"), ("attenuator", "false")], origin: .historical(pldConventions: true))
        #expect(explicit.parameters["attenuator"] == .boolean(false))
    }

    // MARK: Rejections and pending

    @Test("Non-finite numbers, fractional integers and out-of-range values are rejected, never truncated or passed")
    func illegalValuesAreRejected() {
        for raw in ["nan", "inf", "-Infinity"] {
            #expect(normalize([("growthTemperature", raw)]).issues.first?.detail.contains("must be a finite number") == true, Comment(rawValue: raw))
            #expect(normalize([("growthTemperature", raw)], origin: .historical(pldConventions: true)).issues.first?.detail.contains("must be a finite number") == true, Comment(rawValue: raw))
        }
        #expect(normalize([("growthPulseCount", "2000.5")]).issues.first?.detail.contains("must be a whole number") == true)
        #expect(normalize([("growthPulseCount", "2000.0")]).parameters["growthPulseCount"] == .integer(2000))
        #expect(normalize([("oxygenPressure", "-5")]).issues.first?.detail.contains("is below the allowed range") == true)
        #expect(normalize([("growthPulseFrequency", "0")]).issues.first?.detail.contains("is below the allowed range") == true)
        let overflow = normalize([("growthTemperature", "1e999")]).issues.first?.detail
        #expect(overflow?.contains("must be a finite number") == true || overflow?.contains("is out of range") == true)
    }

    @Test("Free text in a numeric field: rejected interactively, kept raw and pending for historical input")
    func unparseableText() {
        #expect(normalize([("growthTemperature", "about 600")]).issues.first?.detail.contains("Could not read 'about 600'") == true)
        let historical = normalize([("growthTemperature", "about 600"), ("oxygenPressure", "100")], origin: .historical(pldConventions: false))
        #expect(historical.isValid)
        #expect(historical.parameters["oxygenPressure"] == .double(100) && historical.parameters["growthTemperature"] == nil)
        #expect(historical.pending == [GrowthPendingItem(key: "growthTemperature", raw: "about 600", reason: .unparseable)])
    }

    @Test("Conflicting duplicates are reported; equal duplicates merge; unknown headers never become Tags")
    func duplicatesAndUnknownHeaders() {
        let conflict = normalize([("氧压", "100"), ("oxygenPressure", "200")])
        #expect(conflict.issues.first?.detail.contains("was given two different values") == true)
        let merged = normalize([("氧压", "100 mT"), ("oxygenPressure", "0.1 Torr")])
        #expect(merged.isValid && merged.parameters["oxygenPressure"] == .double(100))
        let unknown = normalize([("某新字段", "42"), ("materiaL", "SRO")])
        #expect(unknown.isValid && unknown.parameters.keys.sorted() == ["material"])
        #expect(unknown.pending == [GrowthPendingItem(key: "某新字段", raw: "42", reason: .unrecognizedField)])
    }

    @Test("Fields belonging to another Growth Type are refused; Sputtering fields stay distinct from PLD ones")
    func typeMembership() {
        #expect(normalize([("sputterPower", "40")], type: GrowthTypeID.pld).issues.first?.detail.contains("sputterPower is not a field of Growth Type pld") == true)
        let sputter = normalize([("material", "Co"), ("sputterPower", "40 W"), ("filmThickness", "0.007 um"), ("workingPressure", "5 mTorr")],
                                type: GrowthTypeID.sputtering, required: true)
        #expect(sputter.isValid)
        #expect(sputter.parameters["filmThickness"] == .double(7) && sputter.parameters["workingPressure"] == .double(5))
        #expect(sputter.parameters["oxygenPressure"] == nil && sputter.parameters["growthPulseCount"] == nil)
        #expect(normalize([], type: "mbe").issues.first?.detail.contains("Unknown Growth Type") == true)
    }

    @Test("Required fields are enforced for new input only; unknown-state text does not satisfy them")
    func requiredFields() {
        #expect(normalize([("oxygenPressure", "100")], required: true).issues.first?.detail.contains("is required for Growth Type") == true)
        #expect(normalize([("material", "未知")], required: true).issues.first?.detail.contains("is required for Growth Type") == true)
        #expect(normalize([("material", "SRO")], required: true).isValid)
        #expect(normalize([("oxygenPressure", "100")], required: false).isValid)
    }

    // MARK: Dates

    @Test("Occurrence date: real dates normalise, missing year stays pending, impossible dates are rejected")
    func occurrenceDate() {
        #expect(normalize([("growthDate", "2026-11-30")]).occurredOn == "2026-11-30")
        #expect(normalize([("生长日期", "2026/1/5")]).occurredOn == "2026-01-05")
        #expect(normalize([("growthDate", "2026年11月30日")]).occurredOn == "2026-11-30")
        #expect(normalize([("growthDate", "2026-02-30")]).issues.first?.detail.contains("'2026-02-30' is not a real calendar date") == true)
        let noYear = normalize([("growthDate", "11/30")], origin: .historical(pldConventions: true))
        #expect(noYear.occurredOn == nil && noYear.pending.first?.reason == .missingYear)
        #expect(normalize([("growthDate", "11/30")]).issues.first?.detail.contains("Could not read '11/30'") == true)
        #expect(normalize([("growthDate", "")]).occurredOn == nil)
        #expect(normalize([("growthDate", "2026-11-30"), ("生长日期", "2026-12-01")]).issues.first?.detail.contains("was given two different values") == true)
    }

    // MARK: Options and defaults

    @Test("Option lists canonicalise case and flag unknown options without losing the value")
    func optionsAreSoft() throws {
        let rules = try GrowthRules.make(increment: GrowthRulesIncrement(types: [
            GrowthTypeConfig(id: GrowthTypeID.pld, label: "PLD", tagIDs: ["material", "lab"], requiredTagIDs: ["material"],
                             options: ["material": ["SRO", "LNO"]])
        ]))
        #expect(normalize([("material", "sro")], rules: rules).parameters["material"] == .text("SRO"))
        let other = normalize([("material", "NNO")], rules: rules)
        #expect(other.parameters["material"] == .text("NNO") && other.pending.first?.reason == .notInConfiguredOptions)
    }

    @Test("Configured defaults fill empty form fields but never rewrite historical records; display configuration cannot change stored values")
    func rulesDefaults() throws {
        let rules = try GrowthRules.make(increment: GrowthRulesIncrement(types: [
            GrowthTypeConfig(id: GrowthTypeID.pld, label: "PLD", tagIDs: ["material", "growthPulseFrequency"],
                             defaults: ["growthPulseFrequency": .double(2)])
        ]))
        let form = normalize([("material", "SRO")], rules: rules)
        #expect(form.parameters["growthPulseFrequency"] == .double(2) && form.provenance["growthPulseFrequency"]?.kind == .defaulted)
        #expect(normalize([("material", "SRO")], origin: .historical(pldConventions: false), rules: rules).parameters["growthPulseFrequency"] == nil)
        #expect(normalize([("material", "SRO"), ("growthPulseFrequency", "5")], rules: rules).parameters["growthPulseFrequency"] == .double(5))
    }

    @Test("Decimal inputs round to the closest Double instead of keeping NSDecimalNumber tail digits (#948)")
    func decimalInputsStoreExactDoubles() {
        let cases: [(String, String, Double)] = [
            ("rheedGrid", "3.98", 3.98),
            ("rheedY2", "3.14", 3.14),
            ("rheedFocus", "5.22", 5.22),
            ("rheedGrid", "3.93", 3.93),
            ("rheedY2", "0.07", 0.07),
            ("oxygenPressure", "0.00398 Torr", 3.98)
        ]
        for (tag, raw, expected) in cases {
            let result = normalize([(tag, raw)])
            #expect(result.isValid, Comment(rawValue: "\(tag)=\(raw)"))
            #expect(result.parameters[tag] == .double(expected), Comment(rawValue: "\(tag)=\(raw) got \(String(describing: result.parameters[tag]))"))
        }
    }
}
