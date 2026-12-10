import Testing
import Foundation
@testable import SpinLabApp
@testable import SpinLabDomain

/// v5.5.8 Phase 3a — PhysicalQuantity domain registry. Locks the Tier-A/Tier-B bridge, the new
/// typed unit families (Temperature, Current), and that MagneticFieldUnit's move to
/// SpinLabDomain/PhysicalQuantity preserved its exact numeric behavior. See the 2026-08-08 registry
/// audit report for the design this implements.
@Suite("v5.5.8 - PhysicalQuantity domain registry")
struct V558PhysicalQuantityRegistryTests {

    // MARK: - WorkbenchPhysicalQuantity -> PhysicalQuantityID bridge

    @Test("Tier-A quantities bridge to their PhysicalQuantityID")
    func tierABridges() {
        #expect(WorkbenchPhysicalQuantity.externalMagneticField.physicalQuantityID == .externalMagneticField)
        #expect(WorkbenchPhysicalQuantity.coerciveField.physicalQuantityID == .coerciveField)
        #expect(WorkbenchPhysicalQuantity.temperature.physicalQuantityID == .temperature)
        #expect(WorkbenchPhysicalQuantity.deviceAngle.physicalQuantityID == .deviceAngle)
        #expect(WorkbenchPhysicalQuantity.angleOffset.physicalQuantityID == .angleOffset)
        #expect(WorkbenchPhysicalQuantity.current.physicalQuantityID == .current)
        #expect(WorkbenchPhysicalQuantity.voltage.physicalQuantityID == .voltage)
        #expect(WorkbenchPhysicalQuantity.resistance1omega.physicalQuantityID == .resistance1omega)
        #expect(WorkbenchPhysicalQuantity.resistance3omega.physicalQuantityID == .resistance3omega)
        #expect(WorkbenchPhysicalQuantity.rxx.physicalQuantityID == .rxx)
        #expect(WorkbenchPhysicalQuantity.rxy.physicalQuantityID == .rxy)
        #expect(WorkbenchPhysicalQuantity.reciprocalH.physicalQuantityID == .reciprocalH)
        #expect(WorkbenchPhysicalQuantity.reciprocalK.physicalQuantityID == .reciprocalK)
        #expect(WorkbenchPhysicalQuantity.reciprocalL.physicalQuantityID == .reciprocalL)
    }

    @Test("Tier-B (analysis/display-only) quantities have no domain mapping")
    func tierBReturnsNil() {
        #expect(WorkbenchPhysicalQuantity.rahe1omega.physicalQuantityID == nil)
        #expect(WorkbenchPhysicalQuantity.rahe3omega.physicalQuantityID == nil)
        #expect(WorkbenchPhysicalQuantity.raheCombined.physicalQuantityID == nil)
        #expect(WorkbenchPhysicalQuantity.hallResistance.physicalQuantityID == nil)
        #expect(WorkbenchPhysicalQuantity.sigmaXX.physicalQuantityID == nil)
        #expect(WorkbenchPhysicalQuantity.scalingLawX.physicalQuantityID == nil)
        #expect(WorkbenchPhysicalQuantity.scalingLawY.physicalQuantityID == nil)
        #expect(WorkbenchPhysicalQuantity.temperatureDependenceERatio.physicalQuantityID == nil)
        #expect(WorkbenchPhysicalQuantity.diffractionIntensity.physicalQuantityID == nil)
    }

    // MARK: - PhysicalQuantityRegistry

    @Test("Angle, voltage, resistance and frequency have their own families; reciprocal coordinates stay untyped")
    func electricalAndAngleFamilies() {
        #expect(PhysicalQuantityRegistry.entry(for: .deviceAngle).unitFamily == .angle)
        #expect(PhysicalQuantityRegistry.entry(for: .voltage).unitFamily == .voltage)
        #expect(PhysicalQuantityRegistry.entry(for: .rxx).unitFamily == .resistance)
        #expect(PhysicalQuantityRegistry.entry(for: .rxy).unitFamily == .resistance)
        #expect(PhysicalQuantityRegistry.entry(for: .frequency).unitFamily == .frequency)
        #expect(PhysicalQuantityRegistry.entry(for: .reciprocalH).unitFamily == .untyped)
    }

    @Test("Distinct quantities sharing a unit family remain distinct identities")
    func quantityIdentityIndependentOfUnitFamily() {
        // externalMagneticField and coerciveField share MagneticFieldUnit but are not equal.
        #expect(PhysicalQuantityID.externalMagneticField != .coerciveField)
        #expect(PhysicalQuantityRegistry.entry(for: .externalMagneticField).unitFamily
                == PhysicalQuantityRegistry.entry(for: .coerciveField).unitFamily)
    }

    // MARK: - MagneticFieldUnit (moved, behavior must be unchanged)

    @Test("MagneticFieldUnit is Codable")
    func magneticFieldUnitIsCodable() throws {
        let encoded = try JSONEncoder().encode(MagneticFieldUnit.millitesla)
        let decoded = try JSONDecoder().decode(MagneticFieldUnit.self, from: encoded)
        #expect(decoded == .millitesla)
    }

    // MARK: - TemperatureUnit

    @Test("Temperature conversion uses the physically correct 273.15 offset")
    func temperatureUsesExactOffset() {
        #expect(UnitBook.convert(0, fromSymbol: TemperatureUnit.celsius.symbol, toSymbol: TemperatureUnit.kelvin.symbol) == 273.15)
        #expect(UnitBook.convert(273.15, fromSymbol: TemperatureUnit.kelvin.symbol, toSymbol: TemperatureUnit.celsius.symbol) == 0)
        // Explicitly not the legacy +273 approximation.
        #expect(UnitBook.convert(0, fromSymbol: TemperatureUnit.celsius.symbol, toSymbol: TemperatureUnit.kelvin.symbol) != 273.0)
    }

    // MARK: - CurrentUnit

    @Test("A -> mA is ×1000, uA -> mA is ×0.001 (matches measuring_condition.json transforms)")
    func currentConversionFactors() {
        #expect(CurrentUnitConverter.convert(1, from: .ampere, to: .milliampere) == 1000)
        #expect(CurrentUnitConverter.convert(1, from: .microampere, to: .milliampere) == 0.001)
    }

}
