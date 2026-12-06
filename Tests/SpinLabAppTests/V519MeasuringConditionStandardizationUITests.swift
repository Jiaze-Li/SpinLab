import Foundation
import Testing
@testable import SpinLabApp

@Suite("V5.1.9 MeasuringCondition Standardization — UI Logic")
struct V519MeasuringConditionStandardizationUITests {

    // MARK: - Unit options derivation

    private func unitOptions(from rules: [MapRule]) -> [String] {
        MeasuringConditionRuleProjection.standardUnitOptions(from: rules)
    }

    @Test("standard unit options come only from unit-suffix and regex rows")
    func standardUnitOptionsComeOnlyFromUnitSuffixAndRegexRows() {
        let rules: [MapRule] = [
            MapRule(match: .init(type: "unit-suffix", value: "mA"), value: "$MATCH"),
            MapRule(match: .init(type: "equals", value: "DC"), value: "DC"),
            MapRule(match: .init(type: "contains", value: "AC"), value: "AC"),
            MapRule(match: .init(type: "regex", value: "uA"), value: "$MATCH")
        ]
        let options = unitOptions(from: rules)
        #expect(options.contains("mA"))
        #expect(options.contains("uA"))
        #expect(!options.contains("DC"))
        #expect(!options.contains("AC"))
    }

    @Test("standard unit options preserve source order and user casing")
    func standardUnitOptionsPreserveSourceOrderAndUserCasing() {
        let rules: [MapRule] = [
            MapRule(match: .init(type: "unit-suffix", value: "mA"), value: "$MATCH"),
            MapRule(match: .init(type: "unit-suffix", value: "A"), value: "$MATCH"),
            MapRule(match: .init(type: "unit-suffix", value: "uA"), value: "$MATCH")
        ]
        let options = unitOptions(from: rules)
        #expect(options == ["mA", "A", "uA"], "source order and casing must be preserved")
    }

    @Test("standard unit picker shows no options when no unit rows exist")
    func standardUnitPickerDisabledWhenNoUnitRowsExist() {
        let rules: [MapRule] = [
            MapRule(match: .init(type: "equals", value: "wafer"), value: "Wafer")
        ]
        let options = unitOptions(from: rules)
        #expect(options.isEmpty, "no unit-suffix/regex rows → no picker options")
    }

    // MARK: - Precision/transform normalization

    @Test("invalid precision string produces nil parsedPrecision")
    func precisionInvalidBlocksSaveWithAlert() {
        let standardization = ConditionStandardization(standardUnit: "mA", precision: "abc")
        #expect(standardization.parsedPrecision == nil, "non-numeric precision → parsedPrecision is nil")
    }

    @Test("negative precision produces nil parsedPrecision")
    func negativePrecisionIsInvalid() {
        let standardization = ConditionStandardization(standardUnit: "mA", precision: "-0.1")
        #expect(standardization.parsedPrecision == nil, "negative precision is invalid")
    }

    @Test("valid precision parses correctly")
    func validPrecisionParsesCorrectly() {
        let standardization = ConditionStandardization(standardUnit: "mA", precision: "0.1")
        #expect(standardization.parsedPrecision == Decimal(string: "0.1"))
    }

    // MARK: - Standardization codable round-trip

    @Test("ConditionStandardization round-trip: both nil")
    func standardizationBothNilRoundTrip() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let original = ConditionStandardization(standardUnit: nil, precision: nil)
        let data = try enc.encode(original)
        let decoded = try JSONDecoder().decode(ConditionStandardization.self, from: data)
        #expect(decoded.standardUnit == nil)
        #expect(decoded.precision == nil)
    }

    @Test("ConditionStandardization round-trip: values present")
    func standardizationWithValuesRoundTrip() throws {
        let enc = JSONEncoder()
        let original = ConditionStandardization(standardUnit: "mA", precision: "0.5")
        let data = try enc.encode(original)
        let decoded = try JSONDecoder().decode(ConditionStandardization.self, from: data)
        #expect(decoded.standardUnit == "mA")
        #expect(decoded.precision == "0.5")
    }
}
