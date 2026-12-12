import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("v6.30 - Plot display units via UnitBook")
struct V630PlotDisplayUnitTests {

    @Test("Default display labels and SI-to-display conversions match the 5-quantity table")
    func defaultUnitsAndConversions() throws {
        // 1. σxx: S/m -> kS/cm (1e5 S/m = 1 kS/cm)
        let sigmaSpec = try #require(WorkbenchPlotDisplayVocabulary.unitSpec(for: .sigmaXX))
        #expect(sigmaSpec.defaultDisplayUnit == "kS/cm")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .sigmaXX) == #"math:σ_{xx} (kS/cm)"#)
        #expect(abs(sigmaSpec.convertFromStored(1e5, to: sigmaSpec.defaultDisplayUnit) - 1.0) < 1e-12)

        // 2. σxx²: S²/m² -> kS²/cm² (1e10 S²/m² = 1 kS²/cm²)
        let xSpec = try #require(WorkbenchPlotDisplayVocabulary.unitSpec(for: .scalingLawX))
        #expect(xSpec.defaultDisplayUnit == "kS²/cm²")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .scalingLawX) == #"math:σ_{xx}^{2} (kS²/cm²)"#)
        #expect(abs(xSpec.convertFromStored(1e10, to: xSpec.defaultDisplayUnit) - 1.0) < 1e-12)

        // 3. E_AHE^3ω / (E_xx³·σxx): Ω·m³/V² -> mΩ·μm³/V² (1e-21 Ω·m³/V² = 1 mΩ·μm³/V²)
        let ySpec = try #require(WorkbenchPlotDisplayVocabulary.unitSpec(for: .scalingLawY))
        #expect(ySpec.defaultDisplayUnit == "mΩ·μm³/V²")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .scalingLawY) == #"math:E_{AHE}^{3ω} / (E_{xx}^{3}·σ_{xx}) (mΩ·μm³/V²)"#)
        #expect(abs(ySpec.convertFromStored(1e-21, to: ySpec.defaultDisplayUnit) - 1.0) < 1e-12)

        // 4. E_AHE^3ω / E_xx³: m²/V² -> μm²/V² (1e-12 m²/V² = 1 μm²/V²)
        let eRatioSpec = try #require(WorkbenchPlotDisplayVocabulary.unitSpec(for: .temperatureDependenceERatio))
        #expect(eRatioSpec.defaultDisplayUnit == "μm²/V²")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .temperatureDependenceERatio) == #"math:E_{AHE}^{3ω} / E_{xx}^{3} (μm²/V²)"#)
        #expect(abs(eRatioSpec.convertFromStored(1e-12, to: eRatioSpec.defaultDisplayUnit) - 1.0) < 1e-12)

        // 5. α (fit slope): Ω·m⁵·V⁻²·S⁻² -> y unit / x unit = mΩ·μm³·cm²·V⁻²·kS⁻² (1e-31 -> 1.0)
        let alphaFromSlope = try #require(UnitBook.convertSlope(
            1e-31,
            fromX: xSpec.storedUnit,
            fromY: ySpec.storedUnit,
            toX: xSpec.defaultDisplayUnit,
            toY: ySpec.defaultDisplayUnit
        ))
        let alphaDirect = UnitBook.convert(1e-31, fromSymbol: "Ω·m⁵·V⁻²·S⁻²", toSymbol: "mΩ·μm³·cm²·V⁻²·kS⁻²")
        #expect(abs(alphaFromSlope - 1.0) < 1e-12)
        #expect(abs(alphaDirect - alphaFromSlope) < 1e-12)
    }

    @Test("Scaling Law fit line agrees with changed axis display units")
    func scalingLawFitAgreesWithCustomUnits() throws {
        let xSI: [Double] = [1e10, 2e10, 3e10]
        let alphaSI = 2e-31
        let betaSI = 5e-21
        let points = xSI.enumerated().map { idx, x in
            ThreeOmegaScalingPoint(temperatureK: Double(100 + idx * 50), sigma2xx: x, scalingY: alphaSI * x + betaSI)
        }
        let seg = ThreeOmegaScalingSegment(
            id: UUID(),
            tLo: 100,
            tHi: 200,
            alpha: alphaSI,
            beta: betaSI,
            rSquared: 1.0,
            pointCount: points.count,
            participatingXValues: xSI
        )
        let result = ThreeOmegaScalingResult(points: points, segments: [seg])

        var renderer = ThreeOmegaPlotRenderer()
        renderer.displayUnits[.scalingLawX] = "S^2/cm^2"
        renderer.displayUnits[.scalingLawY] = "Ω·μm³/V²"

        let payload = try #require(renderer.makeScalingPayload(result: result))
        #expect(payload.axisMapping.xField == #"math:σ_{xx}^{2} (S^{2}/cm^{2})"#)
        #expect(payload.axisMapping.yField == #"math:E_{AHE}^{3ω} / (E_{xx}^{3}·σ_{xx}) (Ω·μm³/V²)"#)

        let dataSeries = try #require(payload.series.first { $0.label == "Experiment Data" })
        // 1e10 S²/m² = 1e6 S²/cm²; 7e-21 Ω·m³/V² = 7e-3 Ω·μm³/V²
        #expect(abs(dataSeries.x[0] - 1e6) < 1e-6)
        #expect(abs(dataSeries.y[0] - 7e-3) < 1e-12)

        let fitSeries = try #require(payload.series.last)
        let expectedAlphaD = try #require(UnitBook.convertSlope(
            alphaSI, fromX: "S²/m²", fromY: "Ω·m³/V²", toX: "S^2/cm^2", toY: "Ω·μm³/V²"
        ))
        let expectedBetaD = UnitBook.convert(betaSI, fromSymbol: "Ω·m³/V²", toSymbol: "Ω·μm³/V²")
        for (x, y) in zip(fitSeries.x, fitSeries.y) {
            #expect(abs(y - (expectedAlphaD * x + expectedBetaD)) < 1e-9)
        }
    }

    @Test("A non-default accepted unit drives both the label and the converted values")
    func acceptedNonDefaultUnitLabelAndValuesAgree() throws {
        let spec = try #require(WorkbenchPlotDisplayVocabulary.unitSpec(for: .sigmaXX))
        // Same dimension, different scale: accepted as typed.
        guard case .success(let accepted) = spec.validate("S/cm") else {
            Issue.record("S/cm should be accepted for sigma_xx")
            return
        }
        #expect(accepted == "S/cm")
        #expect(WorkbenchPlotDisplayVocabulary.label(for: .sigmaXX, context: .plotAxis, displayUnit: accepted).contains("(S/cm)"))
        // 1e5 S/m stored = 1e3 S/cm shown; the default kS/cm would show 1.
        #expect(abs(spec.convertFromStored(1e5, to: accepted) - 1e3) < 1e-9)
        #expect(abs(spec.convertFromStored(1e5, to: spec.defaultDisplayUnit) - 1.0) < 1e-12)
        // Same value expressed through UnitBook directly.
        #expect(spec.convertFromStored(1e5, to: accepted) == UnitBook.convert(1e5, fromSymbol: "S/m", toSymbol: "S/cm"))
    }

    @Test("A refused axis unit puts the last accepted unit back in the field")
    func refusedUnitRestoresLastAccepted() {
        var state = PlotAxisUnitEditState(currentUnit: "kS/cm")
        state.edit("T")
        let reason = state.commit { _ in "Dimension mismatch" }
        #expect(reason == "Dimension mismatch")
        #expect(state.text == "kS/cm")
        #expect(!state.isDirty)

        // Accepted: field waits for the model's new unit, even while focused.
        state.edit("S/cm")
        #expect(state.commit { _ in nil } == nil)
        state.sync(currentUnit: "S/cm", isEditing: true)
        #expect(state.text == "S/cm")
        #expect(state.lastAccepted == "S/cm")

        // A later refusal restores the newly accepted unit, not the first one.
        state.edit("bogus")
        _ = state.commit { _ in "cannot read" }
        #expect(state.text == "S/cm")

        // Model updates are kept out of a field the user is typing in.
        state.edit("x")
        state.sync(currentUnit: "kS/cm", isEditing: true)
        #expect(state.text == "x")
    }

    @MainActor
    @Test("Wrong-dimension and unreadable units are refused and previous unit is kept")
    func invalidUnitsRefusedAndPreviousKept() {
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        #expect(store.updateDisplayUnit("S^2/cm^2", for: .scalingLawX) == nil)
        #expect(store.displayUnitSettings.unit(for: .scalingLawX) == "S^2/cm^2")

        // Wrong dimension: Tesla is magnetic flux density, not σxx²; message must name the active unit
        let dimError = store.updateDisplayUnit("T", for: .scalingLawX)
        #expect(dimError == #"Dimension mismatch: "T" cannot convert to S^2/cm^2."#)
        #expect(store.displayUnitSettings.unit(for: .scalingLawX) == "S^2/cm^2")

        // Unreadable unit text
        let parseError = store.updateDisplayUnit("not-a-unit", for: .scalingLawX)
        #expect(parseError != nil)
        #expect(parseError?.contains("cannot read") == true)
        #expect(store.displayUnitSettings.unit(for: .scalingLawX) == "S^2/cm^2")
    }

    @MainActor
    @Test("Changed display units persist and reload via interaction snapshot and pack config")
    func displayUnitsPersistAndReload() throws {
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        #expect(store.updateDisplayUnit("S^2/cm^2", for: .scalingLawX) == nil)
        #expect(store.updateDisplayUnit("S/cm", for: .sigmaXX) == nil)

        // 1. Store snapshot round-trip
        let persisted = store.displayUnitSettings.persisted() ?? [:]
        #expect(persisted["scalingLawX"] == "S^2/cm^2")
        #expect(persisted["sigmaXX"] == "S/cm")

        let reloaded = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        reloaded.displayUnitSettings.restore(persisted)
        #expect(reloaded.displayUnitSettings.unit(for: .scalingLawX) == "S^2/cm^2")
        #expect(reloaded.displayUnitSettings.unit(for: .sigmaXX) == "S/cm")

        // 2. Pack config JSON round-trip
        let packConfig = ThreeOmegaPackConfig(
            device: "dev",
            geometry: ThreeOmegaGeometry(),
            fitRanges: [],
            v3Method: "highField",
            rahe1Method: "highField",
            rahe3Method: "highField",
            rtFilePath: nil,
            sampleBatchAndSubstrate: "PN1",
            activeTab: "scaling",
            titleTemplate: "#tab",
            minGapFraction: 0.15,
            showPlotGrid: true,
            plotLegendAnchor: "",
            displayUnits: persisted
        )
        let data = try JSONEncoder().encode(packConfig)
        let decoded = try JSONDecoder().decode(ThreeOmegaPackConfig.self, from: data)
        #expect(decoded.displayUnits == persisted)
    }

    @Test("Scaling Law Fit Results display values follow active axis units without altering stored SI")
    func scalingFitDisplayValuesFollowAxisUnits() {
        let seg = ThreeOmegaScalingSegment(
            id: UUID(),
            tLo: 100,
            tHi: 300,
            alpha: 2e-31, // 2.0 in (mΩ·μm³/V²) / (kS²/cm²)
            beta: 5e-21,  // 5.0 in mΩ·μm³/V²
            rSquared: 0.999,
            pointCount: 4,
            participatingXValues: [1e10, 2e10, 3e10, 4e10]
        )

        var settings = ThreeOmegaDisplayUnitSettings()
        let defaultDisplay = settings.scalingFitDisplayValues(for: seg)
        #expect(abs(defaultDisplay.alphaValue - 2.0) < 1e-12)
        #expect(defaultDisplay.alphaUnit == "(mΩ·μm³/V²) / (kS²/cm²)")
        #expect(abs(defaultDisplay.betaValue - 5.0) < 1e-12)
        #expect(defaultDisplay.betaUnit == "mΩ·μm³/V²")

        // Change X to S²/cm² (1 kS²/cm² = 1e6 S²/cm², so slope divides by 1e6) and Y to Ω·μm³/V² (1 mΩ = 1e-3 Ω)
        #expect(try! settings.update("S²/cm²", for: .scalingLawX).get())
        #expect(try! settings.update("Ω·μm³/V²", for: .scalingLawY).get())
        let updatedDisplay = settings.scalingFitDisplayValues(for: seg)
        #expect(abs(updatedDisplay.alphaValue - 2e-9) < 1e-21)
        #expect(updatedDisplay.alphaUnit == "(Ω·μm³/V²) / (S²/cm²)")
        #expect(abs(updatedDisplay.betaValue - 5e-3) < 1e-15)
        #expect(updatedDisplay.betaUnit == "Ω·μm³/V²")

        // Stored/canonical values remain unchanged
        #expect(seg.alpha == 2e-31)
        #expect(seg.beta == 5e-21)
        #expect(ThreeOmegaResultMetric.alpha.unit == "Ω·μm³·cm²·V⁻²·S⁻²")
        #expect(ThreeOmegaResultMetric.beta.unit == "Ω·μm³·V⁻²")
    }
}
