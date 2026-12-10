import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// #404: the one unit book — compound units are parsed, never listed.
@Suite("Unit book")
struct V627UnitBookTests {

    private func convert(_ value: Double, _ from: String, _ to: String) -> Double? {
        guard let source = UnitBook.parse(from), let target = UnitBook.parse(to) else { return nil }
        return UnitBook.convert(value, from: source, to: target)
    }

    @Test("prefixes and compound units convert")
    func prefixesAndCompounds() {
        #expect(convert(0.001, "Ω·μm³·V⁻²", "mΩ·μm³·V⁻²") == 1)
        #expect(convert(1, "Ω·m³·V⁻²", "Ω·μm³·V⁻²") == 1e18)
        #expect(convert(1, "Ω·m⁵·V⁻²·S⁻²", "Ω·μm³·cm²·V⁻²·S⁻²") == 1e22)
        #expect(convert(100, "S/m", "S/cm") == 1)
        #expect(convert(1, "V/A", "Ω") == 1)          // same dimension, no compound is listed
        #expect(convert(1, "Hz", "s⁻¹") == 1)
        #expect(convert(1500, "g", "kg") == 1.5)
    }

    @Test("notation variants name the same unit")
    func notation() {
        let reference = UnitBook.parse("mΩ·μm³·V⁻²")
        #expect(reference != nil)
        for text in ["mΩ*μm^3*V^-2", "mΩ μm³ V⁻²", "mohm·um³/V²", "mOhm·µm^3 / V^2", "m\u{2126}⋅μm³⋅V⁻²"] {
            #expect(UnitBook.parse(text) == reference, "\(text)")
        }
    }

    @Test("prefix case matters and siemens is not a second")
    func caseMatters() {
        #expect(convert(1, "MΩ", "mΩ") == 1e9)
        #expect(UnitBook.parse("S")?.dimension != UnitBook.parse("s")?.dimension)
        #expect(UnitBook.parse("mS") != UnitBook.parse("ms"))
        #expect(UnitBook.parse("k") == nil)
    }

    @Test("different dimensions are refused")
    func dimensionMismatch() {
        #expect(convert(1, "T", "Ω") == nil)
        #expect(convert(1, "Ω·μm³·V⁻²", "Ω·μm³·cm²·V⁻²·S⁻²") == nil)
        #expect(convert(1, "deg", "K") == nil)
    }

    @Test("conventions: oersted, Celsius at 273.15, radian")
    func conventions() {
        #expect(convert(10_000, "Oe", "T") == 1)
        #expect(convert(0.05, "T", "Oe") == 500)
        #expect(convert(25, "°C", "K") == 298.15)
        #expect(convert(273.15, "K", "C") == 0)
        #expect(convert(Double.pi, "rad", "deg") == 180)
    }

    @Test("a number followed by a bare k is kelvin, elsewhere k is only a prefix")
    func bareKelvin() {
        #expect(UnitBook.parseAfterNumber("k") == UnitBook.parse("K"))
        #expect(UnitBook.parseAfterNumber("kΩ") == UnitBook.parse("kΩ"))
        #expect(SidecarConditionNormalizer.normalizedCanonicalValue(quantity: .temperature, rawValue: "300k") == 300)
    }

    @Test("what is not a unit stays unread: factors, ambiguous division, prefixed conventions")
    func unreadable() {
        for text in ["", " ", "10⁻² Ω", "×10² Ω", "J/kg·K", "/s", "m//s", "kOe", "m°C", "°C/s", "m^0", "gauss", "%"] {
            #expect(UnitBook.parse(text) == nil, "\(text)")
        }
    }

    @Test("every stored table unit and every Workbench metric unit is read by the book")
    func appUnitsAreInTheBook() {
        let stored = MagneticFieldUnit.allCases.map(\.symbol) + TemperatureUnit.allCases.map(\.symbol)
            + CurrentUnit.allCases.map(\.symbol) + ResistanceUnit.allCases.map(\.symbol)
            + VoltageUnit.allCases.map(\.symbol) + AngleUnit.allCases.map(\.symbol) + FrequencyUnit.allCases.map(\.symbol)
        let metrics = [ThreeOmegaResultMetric.alpha, .beta]
        for metric in metrics {
            #expect(UnitBook.parse(metric.fitUnit)?.dimension == UnitBook.parse(metric.unit)?.dimension, "\(metric.fitUnit)")
        }
        let workbench = metrics.map(\.unit) + AHEResultMetric.allCases.map(\.canonicalUnit)
        for symbol in stored + workbench {
            #expect(UnitBook.parse(symbol) != nil, "\(symbol)")
        }
        for symbol in stored {
            #expect(PhysicalQuantityUnitTag.typedUnit(symbol)?.symbol == symbol, "\(symbol)")
        }
    }

    @Test("every spelling accepted before the unit book still means the same stored unit")
    func fileSpellings() {
        let spellings: [(PhysicalQuantityUnitTag, [String])] = [
            (.resistance(.ohm), ["ohm", "ohms", "Ohm", "Ohms", "Ω"]),
            (.resistance(.kiloohm), ["kohm", "kOhm", "kOhms"]),
            (.resistance(.milliohm), ["mohm", "mOhm", "mOhms"]),
            (.voltage(.volt), ["V"]), (.voltage(.millivolt), ["mV"]),
            (.voltage(.microvolt), ["uV"]), (.voltage(.nanovolt), ["nV"]),
            (.current(.ampere), ["A"]), (.current(.milliampere), ["mA"]), (.current(.microampere), ["uA", "µA"]),
            (.angle(.degree), ["degree", "deg"]), (.angle(.radian), ["radian", "rad"]),
            (.frequency(.hertz), ["hertz", "Hz"]), (.frequency(.kilohertz), ["kilohertz", "kHz"]),
            (.temperature(.kelvin), ["K"]), (.temperature(.celsius), ["C"]),
            (.magneticField(.tesla), ["T"]), (.magneticField(.millitesla), ["mT"]), (.magneticField(.oersted), ["Oe"])
        ]
        for (tag, texts) in spellings {
            for text in texts {
                #expect(PhysicalQuantityUnitTag.typedUnit(text) == tag, "\(text)")
                #expect(MeasurementUnitCatalog.isCompatible(declared: .raw(text), mapped: tag), "\(text)")
            }
        }
        #expect(!MeasurementUnitCatalog.isCompatible(declared: .raw("mOhm"), mapped: .resistance(.ohm)))
        #expect(PhysicalQuantityUnitTag.typedUnit("MOhm") == nil)
        #expect(PhysicalQuantityUnitTag.typedUnit("boolean") == nil)
    }

    @Test("stored units keep the symbol a Mapping Book has always shown")
    func storedSymbols() {
        let symbols = MagneticFieldUnit.allCases.map(\.symbol) + TemperatureUnit.allCases.map(\.symbol)
            + CurrentUnit.allCases.map(\.symbol) + ResistanceUnit.allCases.map(\.symbol)
            + VoltageUnit.allCases.map(\.symbol) + AngleUnit.allCases.map(\.symbol) + FrequencyUnit.allCases.map(\.symbol)
        #expect(Set(symbols) == ["Oe", "T", "mT", "K", "C", "A", "mA", "uA", "ohm", "kohm", "mohm",
                                 "V", "mV", "uV", "nV", "degree", "radian", "hertz", "kilohertz"])
    }

    @Test("a computed unit the book cannot read is refused, not offered for confirmation")
    func unreadableComputedUnit() {
        #expect(ResultUnitConversion.convert(1, from: "gauss", to: "T").writableValue == nil)
    }

    @Test("a hand-written transform still applies where the book cannot relate the two units")
    func transformForUnrelatedUnits() {
        // Gram and tesla measure different things: the user's own `g` (gauss) rule keeps working.
        var warnings: [String] = []
        let value = ConditionValueStandardization.apply(
            matched: "5000g", ruleUnit: "g", transform: "*0.0001",
            standardization: .init(standardUnit: "T", precision: nil),
            ruleID: "field", ruleIndex: 0, warnings: &warnings)
        #expect(value == "0.5T")
        #expect(warnings.isEmpty)
    }

    @Test("a condition rule converts through the book, whatever its old hand-written transform says")
    func conditionRules() throws {
        let json = """
        {"version": 7, "tokenization": {"separators": "_", "caseFold": "lower"}, "sources": ["file"],
         "sampleId": {"matches": []}, "measurementNameRules": [], "measurementTagRules": [], "channel": {"aliases": {}},
         "conditions": {"extraConditions": {}, "tokenMapRules": {}, "displayLabels": {}},
         "conditionDefinitions": [{"id": "temperature", "standardization": {"standardUnit": "K", "precision": null},
           "matches": [{"match": {"type": "regex", "value": "K"}, "value": "$MATCH"},
                       {"match": {"type": "regex", "value": "C"}, "value": "$MATCH", "transform": "+273"}]}]}
        """
        var rules = try JSONDecoder().decode(FilenameRuleSet.self, from: Data(json.utf8))
        _ = rules.compile()
        #expect(rules.conditionEvaluation(from: ["25C"]).values["temperature"] == "298.15K")
        #expect(rules.conditionEvaluation(from: ["300k"]).values["temperature"] == "300K")
    }
}
