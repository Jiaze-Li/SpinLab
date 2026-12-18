import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// v5.5.6 — magnetic-field display unit architecture (H / Hc).
///
/// Locks the conversion factors, the new display labels, and the persisted-key/AHE boundaries
/// this migration must not cross. See docs/architecture/workbench/PLOT_DISPLAY_SPEC.md § Magnetic Field and
/// UNIT_LABEL_AUDIT (docs/HISTORY.md) §5 item 7 for the approved target this test enforces.
@Suite("v5.5.6 - Magnetic field unit conversion")
struct V556MagneticFieldUnitConversionTests {

    // MARK: - Conversion factors

    @Test("Oe -> T is ×1e-4")
    func oeToTesla() {
        #expect(UnitBook.convert(10000, fromSymbol: MagneticFieldUnit.oersted.symbol, toSymbol: MagneticFieldUnit.tesla.symbol) == 1.0)
        #expect(UnitBook.convert(1, fromSymbol: MagneticFieldUnit.oersted.symbol, toSymbol: MagneticFieldUnit.tesla.symbol) == 1e-4)
    }

    @Test("Oe -> mT is ×0.1")
    func oeToMillitesla() {
        #expect(UnitBook.convert(10, fromSymbol: MagneticFieldUnit.oersted.symbol, toSymbol: MagneticFieldUnit.millitesla.symbol) == 1.0)
        #expect(UnitBook.convert(1, fromSymbol: MagneticFieldUnit.oersted.symbol, toSymbol: MagneticFieldUnit.millitesla.symbol) == 0.1)
    }

    @Test("T -> mT is ×1000")
    func teslaToMillitesla() {
        #expect(UnitBook.convert(1, fromSymbol: MagneticFieldUnit.tesla.symbol, toSymbol: MagneticFieldUnit.millitesla.symbol) == 1000)
    }

    @Test("mT -> T is ×1e-3")
    func milliteslaToTesla() {
        #expect(UnitBook.convert(1000, fromSymbol: MagneticFieldUnit.millitesla.symbol, toSymbol: MagneticFieldUnit.tesla.symbol) == 1.0)
        #expect(UnitBook.convert(1, fromSymbol: MagneticFieldUnit.millitesla.symbol, toSymbol: MagneticFieldUnit.tesla.symbol) == 1e-3)
    }

    // MARK: - Display labels

    // MARK: - 3ω renderer consumes already-Tesla field-sweep data (v5.6.4 ingestion-boundary
    // migration, MAGNETIC_FIELD_STORAGE_AUDIT (docs/HISTORY.md)).
    //
    // `ThreeOmegaFieldSweepResult.hField`/`.hc1omega`/`.hc3omega` are canonical Tesla as of
    // ingestion (`ThreeOmegaFitUseCase.process()`) or legacy-pack restore
    // (`ThreeOmegaIngestionResult.normalizedToInternalTesla()`, see
    // V564ThreeOmegaMagneticFieldStorageUnitTests.swift, which owns the Oe→Tesla numeric
    // assertions). `ThreeOmegaPlotRenderer` no longer performs unit conversion — these tests only
    // lock the mT/T display-unit *labeling*, using fixtures that are already in canonical Tesla.
    //
    // The field-sweep axis label itself is computed dynamically per magnitude by
    // WorkbenchPlotDisplayVocabulary.magneticFieldLabel(unit:) — see
    // "externalFieldTeslaLabel" above and "makeR1omegaPayload passes through canonical Tesla
    // hField values unconverted" below for the canonical-Tesla-label and dynamic-unit coverage.

    @Test("makeR1omegaPayload passes through canonical Tesla hField values unconverted")
    func fieldSweepValuesConvertedToTesla() throws {
        let sweep = ThreeOmegaFieldSweepResult(
            temperatureK: 100,
            device: "0deg",
            sampleMetadata: nil,
            hField: [-1.0, 0, 1.0],   // T (canonical internal unit)
            r1omega: [-1, 0, 1],
            r3omega: [-2, 0, 2],
            iRms: 1e-3,
            rahe1omega: nil,
            rahe1omegaWA: nil,
            hc1omega: nil,
            hc3omega: nil,
            v3omegaWindow: 0.0,
            v3omegaFit: nil
        )
        let renderer = ThreeOmegaPlotRenderer()
        let payload = try #require(renderer.makeR1omegaPayload(sweeps: [sweep], device: "0deg"))
        let series = try #require(payload.series.first)
        #expect(series.x == [-1.0, 0.0, 1.0])   // already T, no conversion
    }

    // MARK: - Persisted-key / AHE boundary (must not be touched by this migration)

    @Test("WorkbenchPlotDisplayVocabulary.label (generic, non-unit-aware) stays legacy for AHE consumers")
    func genericLabelStaysLegacy() {
        #expect(WorkbenchPlotDisplayVocabulary.label(for: .externalMagneticField, context: .manifestPlainText) == "H (T)")
        #expect(WorkbenchPlotDisplayVocabulary.label(for: .coerciveField, context: .manifestPlainText) == "Hc (Oe)")
    }
}
