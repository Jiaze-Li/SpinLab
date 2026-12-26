import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("Unified axis unit conversion via UnitBook (#485)")
struct V721UnifiedAxisUnitConversionTests {

    @Test("All convertible WorkbenchPhysicalQuantity cases are registered; dimensionless RSM cases stay out")
    func axisUnitSpecsCoverage() {
        let excluded: Set<WorkbenchPhysicalQuantity> = [
            .reciprocalH, .reciprocalK, .reciprocalL, .diffractionIntensity,
        ]
        for quantity in WorkbenchPhysicalQuantity.allCases {
            let spec = WorkbenchPlotDisplayVocabulary.unitSpec(for: quantity)
            if excluded.contains(quantity) {
                #expect(spec == nil, "\(quantity) is dimensionless and must stay out of axisUnitSpecs")
            } else {
                #expect(spec != nil, "\(quantity) must be registered in axisUnitSpecs")
                if let spec {
                    #expect(UnitBook.parse(spec.storedUnit) != nil, "\(quantity) storedUnit \(spec.storedUnit)")
                    #expect(UnitBook.parse(spec.defaultDisplayUnit) != nil, "\(quantity) defaultDisplayUnit \(spec.defaultDisplayUnit)")
                }
            }
        }
    }

    @Test("Standard unit conversions (Ω↔mΩ, V↔mV, A↔mA, T↔Oe, T↔mT, K↔°C, deg↔rad) validate and convert via UnitBook")
    func standardUnitConversions() throws {
        let cases: [(WorkbenchPhysicalQuantity, String, Double, Double)] = [
            (.rxx, "mΩ", 1.5, 1500.0),
            (.rxy, "kΩ", 2500.0, 2.5),
            (.raheCombined, "mΩ", 0.25, 250.0),
            (.resistance1omega, "mΩ", 0.5, 500.0),
            (.resistance3omega, "mΩ", 0.1, 100.0),
            (.voltage, "mV", 0.012, 12.0),
            (.current, "A", 0.005, 0.005),
            (.current, "mA", 0.005, 5.0),
            (.externalMagneticField, "Oe", 1.0, 10_000.0),
            (.externalMagneticField, "mT", 0.5, 500.0),
            (.coerciveField, "T", 0.05, 0.05),
            (.coerciveField, "mT", 0.05, 50.0),
            (.temperature, "°C", 273.15, 0.0),
            (.temperature, "mK", 1.0, 1000.0),
            (.deviceAngle, "rad", 180.0, Double.pi),
            (.angleOffset, "rad", 90.0, Double.pi / 2.0),
        ]
        for (quantity, target, input, expected) in cases {
            let spec = try #require(WorkbenchPlotDisplayVocabulary.unitSpec(for: quantity))
            guard case .success(let accepted) = spec.validate(target) else {
                Issue.record("Expected \(target) to validate for \(quantity)")
                continue
            }
            #expect(accepted == target)
            let actual = spec.convertFromStored(input, to: accepted)
            #expect(abs(actual - expected) < 1e-9, "\(quantity) \(input) \(spec.storedUnit) -> \(target): got \(actual), expected \(expected)")
            let label = WorkbenchPlotDisplayVocabulary.plotLabel(for: quantity, displayUnit: target)
            #expect(label.contains("(\(target)"), "Expected label '\(label)' to include (\(target))")
        }
    }

    @Test("Default label outputs are unchanged when displayUnit is nil")
    func defaultLabelsUnchanged() {
        #expect(WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .externalMagneticField) == "μ₀H (T)")
        #expect(WorkbenchPlotDisplayVocabulary.plainTextLabel(for: .coerciveField) == "μ₀Hc (T)")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .coerciveField) == "μ₀Hc (T)")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .temperature) == "Temperature (K)")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .deviceAngle) == "Ψ (deg)")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .angleOffset) == "φ (deg)")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .rxx) == #"math:R_{xx} (Ω)"#)
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .rxy) == #"math:R_{xy} (Ω)"#)
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .raheCombined) == #"math:R_{AHE} (Ω)"#)
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .hallResistance) == #"math:R_{H} (Ω)"#)
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .current, currentBasis: .peak) == "Current (mA, peak)")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .current, currentBasis: .rms) == "Current (mA, RMS)")
        #expect(WorkbenchPlotDisplayVocabulary.plotLabel(for: .voltage) == "V (V)")
    }

    @Test("AHE payload converts x (T↔Oe) and y (Ω↔mΩ) and updates labels consistently")
    func ahePayloadUnitConversion() {
        let series = WorkbenchPlotSeries(
            label: "300 K",
            x: [-1.0, 0.0, 1.0],
            y: [-0.2, 0.0, 0.2]
        )
        let ingestion = AHEIngestionResult(
            defaultAxisMapping: WorkbenchAxisMapping(xField: "H (T)", yField: "R_H (Ω)"),
            series: [series],
            sourceFiles: nil,
            warnings: []
        )
        let payloads = BuildAHEPlotPayloadUseCase().executePayloads(
            ingestion: ingestion,
            title: "AHE Test",
            displayUnits: [.externalMagneticField: "Oe", .raheCombined: "mΩ"]
        )
        #expect(payloads.displayPayload.axisMapping.xField == "μ₀H (Oe)")
        #expect(payloads.displayPayload.axisMapping.yField == #"math:R_{AHE} (mΩ)"#)
        #expect(payloads.manifestPayload.axisMapping.xField == "μ₀H (Oe)")
        #expect(payloads.manifestPayload.axisMapping.yField == "RAHE (mΩ)")
        #expect(payloads.displayPayload.series[0].x == [-10_000.0, 0.0, 10_000.0])
        #expect(payloads.displayPayload.series[0].y[0] == -200.0)
        #expect(payloads.displayPayload.series[0].y[2] == 200.0)
    }

    @Test("RT payload converts temperature (K↔°C) and Rxx (Ω↔mΩ)")
    func rtPayloadUnitConversion() throws {
        let result = RTAnalysisResult(
            workflowID: WorkflowKey.rt.rawValue,
            sourceFilePath: "f",
            sidecarPath: "sc",
            sampleKey: "S1",
            sampleID: "S1",
            format: .ppmsDat,
            channelID: "ch1",
            bridgeIndex: nil,
            device: "d1",
            conditions: [:],
            sampleMetadata: nil,
            temperatureK: [273.15, 300.0],
            rxx: [1.0, 2.0],
            warnings: []
        )
        var renderer = RTPlotRenderer()
        renderer.displayUnits = [.temperature: "°C", .rxx: "mΩ"]
        let payloads = try #require(renderer.makePayloads(results: [result]))
        #expect(payloads.displayPayload.axisMapping.xField == "Temperature (°C)")
        #expect(payloads.displayPayload.axisMapping.yField == #"math:R_{xx} (mΩ)"#)
        #expect(abs(payloads.displayPayload.series[0].x[0] - 0.0) < 1e-9)
        #expect(abs(payloads.displayPayload.series[0].x[1] - 26.85) < 1e-9)
        #expect(payloads.displayPayload.series[0].y == [1000.0, 2000.0])
    }

    @Test("IV payload converts current (mA↔A) and voltage (mV↔V) in .none mode")
    func ivPayloadUnitConversion() throws {
        let sweep = IVSweep(
            stem: "s1",
            temperatureK: 300,
            fieldT: 0,
            current: [0.001, 0.002], // A
            ch1X: [0.005, 0.010],    // V
            ch1Y: [0.0, 0.0],
            ch2X: [0.0, 0.0],
            ch2Y: [0.0, 0.0],
            measurementFilePath: nil,
            sampleMetadata: nil,
            sourceHitID: nil
        )
        var renderer = IVPlotRenderer()
        renderer.displayUnits = [.current: "A", .voltage: "V"]
        let maybePayloads = renderer.makeFirstHarmonicPayloads(sweeps: [sweep], device: "d1")
        let payloads = try #require(maybePayloads)
        #expect(payloads.displayPayload.axisMapping.xField == "Current (A, peak)")
        #expect(payloads.displayPayload.axisMapping.yField == "V (V)")
        #expect(abs(payloads.displayPayload.series[0].x[0] - 0.001) < 1e-12)
        #expect(abs(payloads.displayPayload.series[0].y[0] - 0.005) < 1e-12)
    }

    @Test("XY Rotation payload converts φ (deg↔rad) and Rxx (Ω↔mΩ)")
    func xyRotationPayloadUnitConversion() throws {
        let sweep = XYRotationAngleSweep(
            temperatureK: 300,
            stem: "sw1",
            sourceKind: .dat,
            angleDeg: [0, 90, 180],
            resistanceXX: [1.0, 2.0, 3.0],
            resistanceXY: nil,
            defaultPhiOffset: 0,
            measurementFilePath: nil,
            sampleMetadata: nil
        )
        var renderer = XYRotationPlotRenderer()
        renderer.displayUnits = [.angleOffset: "rad", .rxx: "mΩ"]
        let result = try #require(renderer.makeRxxVsPhiDisplayPayload(sweeps: [sweep], device: "d1"))
        #expect(result.payload.axisMapping.xField == "φ (rad)")
        #expect(result.payload.axisMapping.yField == #"math:R_{xx} (mΩ)"#)
        #expect(abs(result.payload.series[0].x[1] - Double.pi / 2.0) < 1e-9)
        #expect(result.payload.series[0].y == [1000.0, 2000.0, 3000.0])
    }

    /// The saved spelling of every key. Packs on disk hold these strings, so an entry here may be
    /// added but never changed.
    private static let savedUnits: [String: (quantity: WorkbenchPhysicalQuantity, unit: String)] = [
        "externalMagneticField": (.externalMagneticField, "Oe"),
        "coerciveField": (.coerciveField, "Oe"),
        "temperature": (.temperature, "°C"),
        "deviceAngle": (.deviceAngle, "rad"),
        "angleOffset": (.angleOffset, "rad"),
        "resistance1omega": (.resistance1omega, "mΩ"),
        "resistance3omega": (.resistance3omega, "mΩ"),
        "rahe1omega": (.rahe1omega, "mΩ"),
        "rahe3omega": (.rahe3omega, "mΩ"),
        "raheCombined": (.raheCombined, "mΩ"),
        "rxx": (.rxx, "mΩ"),
        "rxy": (.rxy, "mΩ"),
        "hallResistance": (.hallResistance, "mΩ"),
        "sigmaXX": (.sigmaXX, "S/cm"),
        "scalingLawX": (.scalingLawX, "S²/cm²"),
        "scalingLawY": (.scalingLawY, "Ω·μm³/V²"),
        "temperatureDependenceERatio": (.temperatureDependenceERatio, "m²/V²"),
        "current": (.current, "A"),
        "voltage": (.voltage, "mV"),
    ]

    @Test("Units saved under the existing keys are read back and saved again unchanged, for every convertible quantity")
    func savedUnitKeysStayReadable() {
        let raw = Self.savedUnits.mapValues(\.unit)
        var settings = WorkbenchDisplayUnitSettings()
        settings.restore(raw)

        for (key, saved) in Self.savedUnits {
            #expect(settings.units[saved.quantity] == saved.unit, "\(key)")
        }
        #expect(settings.persisted() == raw)
        #expect(Set(settings.units.keys) == Set(WorkbenchPlotDisplayVocabulary.axisUnitSpecs.keys))
    }

    @Test("Legacy ThreeOmegaPackConfig without displayUnits decodes safely; unknown keys are dropped")
    func legacyDecodeCompatibility() throws {
        let legacyJSON = """
        {
          "device": "dev",
          "geometry": { "lxx": 26, "lxy": 21, "dNm": 30 },
          "fitRanges": [],
          "v3Method": "highField",
          "rahe1Method": "highField",
          "rahe3Method": "highField",
          "sampleBatchAndSubstrate": "PN1",
          "activeTab": "scaling",
          "titleTemplate": "#tab",
          "minGapFraction": 0.15,
          "showPlotGrid": true,
          "plotLegendAnchor": ""
        }
        """
        let decoded = try JSONDecoder().decode(ThreeOmegaPackConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.displayUnits == nil)

        var settings = WorkbenchDisplayUnitSettings()
        settings.restore([
            "sigmaXX": "S/cm",
            "rxx": "mΩ",
            "unknownLegacyKey": "furlongs",
            "temperature": "not-a-unit",
        ])
        #expect(settings.unit(for: .sigmaXX) == "S/cm")
        #expect(settings.unit(for: .rxx) == "mΩ")
        #expect(settings.unit(for: .temperature) == "K")
        let persisted = try #require(settings.persisted())
        #expect(persisted["sigmaXX"] == "S/cm")
        #expect(persisted["rxx"] == "mΩ")
        #expect(persisted["unknownLegacyKey"] == nil)
        #expect(persisted["temperature"] == nil)
    }

    @Test("Temperature K↔°C preserves the 273.15 offset across spec, settings, and ThreeOmega renderers; slopes reject °C")
    func temperatureOffsetPreservedAndSlopesRejected() throws {
        let spec = try #require(WorkbenchPlotDisplayVocabulary.unitSpec(for: .temperature))
        let samples: [(kelvin: Double, celsius: Double)] = [
            (0.0, -273.15),
            (273.15, 0.0),
            (300.0, 26.85),
            (373.15, 100.0),
        ]
        for (k, c) in samples {
            for spelling in ["°C", "C", "℃", "degC"] {
                guard case .success(let valid) = spec.validate(spelling) else {
                    Issue.record("Expected \(spelling) to validate for .temperature")
                    continue
                }
                let converted = spec.convertFromStored(k, to: valid)
                #expect(abs(converted - c) < 1e-9, "\(k) K -> \(spelling): got \(converted), expected \(c)")
                let roundTrip = UnitBook.convert(converted, fromSymbol: valid, toSymbol: "K")
                #expect(abs(roundTrip - k) < 1e-9, "\(converted) \(spelling) -> K: got \(roundTrip), expected \(k)")
            }
        }
        let convertedArray = WorkbenchDisplayUnitSettings.convert(samples.map(\.kelvin), for: .temperature, to: "°C")
        for (actual, expected) in zip(convertedArray, samples.map(\.celsius)) {
            #expect(abs(actual - expected) < 1e-9)
        }
        #expect(abs(spec.convertFromStored(1.0, to: "mK") - 1000.0) < 1e-9)
        #expect(UnitBook.convertSlope(1.0, fromX: "K", fromY: "Ω", toX: "°C", toY: "Ω") == nil)

        var renderer = ThreeOmegaPlotRenderer()
        renderer.displayUnits = [.temperature: "°C"]
        let rtPayload = try #require(renderer.makeRTPayload(rt: ThreeOmegaRTResult(
            device: "d1",
            temperatureK: [273.15, 300.0],
            rxx: [1.0, 2.0]
        )))
        #expect(rtPayload.axisMapping.xField == "Temperature (°C)")
        #expect(abs(rtPayload.series[0].x[0] - 0.0) < 1e-9)
        #expect(abs(rtPayload.series[0].x[1] - 26.85) < 1e-9)

        let tdPayload = try #require(renderer.makeTemperatureDependencePayload(result: ThreeOmegaScalingResult(
            points: [
                ThreeOmegaScalingPoint(temperatureK: 273.15, sigma2xx: 1.0, scalingY: 1.0),
                ThreeOmegaScalingPoint(temperatureK: 300.0, sigma2xx: 4.0, scalingY: 1.0),
            ],
            segments: []
        )))
        #expect(tdPayload.xLabel == "Temperature (°C)")
        #expect(abs(tdPayload.leftSeries[0].x[0] - 0.0) < 1e-9)
        #expect(abs(tdPayload.leftSeries[0].x[1] - 26.85) < 1e-9)
        #expect(abs(tdPayload.rightSeries[0].x[0] - 0.0) < 1e-9)
        #expect(abs(tdPayload.rightSeries[0].x[1] - 26.85) < 1e-9)
    }

    @Test("IV fit mode keeps x in mA^n and converts both y series and fit-line overlay to picked voltage unit")
    func ivFitModeAxisLabelsMatchPlottedValues() throws {
        let sweep = IVSweep(
            stem: "s1",
            temperatureK: 300,
            fieldT: 0,
            current: [0.001, 0.002, 0.003], // A -> 1, 2, 3 mA
            ch1X: [0.010, 0.020, 0.030],    // V -> 10, 20, 30 mV -> 0.01, 0.02, 0.03 V
            ch1Y: [0.0, 0.0, 0.0],
            ch2X: [0.0, 0.0, 0.0],
            ch2Y: [0.0, 0.0, 0.0],
            measurementFilePath: nil,
            sampleMetadata: nil,
            sourceHitID: nil
        )
        var renderer = IVPlotRenderer()
        renderer.fitMode = .one
        renderer.displayUnits = [.current: "A", .voltage: "V"]
        let maybePayloads = renderer.makeFirstHarmonicPayloads(sweeps: [sweep], device: "d1")
        let payloads = try #require(maybePayloads)

        #expect(payloads.displayPayload.axisMapping.xField == "math:I_x^{ω} (mA)")
        #expect(payloads.manifestPayload.axisMapping.xField == "I_x^{ω} (mA)")
        #expect(abs(payloads.displayPayload.series[0].x[0] - 1.0) < 1e-9)
        #expect(abs(payloads.displayPayload.series[0].x[2] - 3.0) < 1e-9)

        #expect(payloads.displayPayload.axisMapping.yField == "math:V_{x}^{1ω} (V)")
        #expect(payloads.manifestPayload.axisMapping.yField == "V(1ω) (V)")
        #expect(abs(payloads.displayPayload.series[0].y[0] - 0.010) < 1e-9)
        #expect(abs(payloads.displayPayload.series[0].y[2] - 0.030) < 1e-9)

        let overlay = try #require(payloads.displayPayload.seriesOverlays.first)
        #expect(abs(overlay.series.y[0] - 0.010) < 1e-6)
        #expect(abs(overlay.series.y[overlay.series.y.count - 1] - 0.030) < 1e-6)
    }

    @Test("IV angular plot converts scatter and harmonic-fit overlay x to rad without disturbing the fit")
    func ivAngularPlotRadMatchesDegFitAndOverlay() throws {
        let anglesDeg: [Double] = [0, 90, 180, 270]
        let sweeps: [IVSweep] = anglesDeg.enumerated().map { idx, angle in
            let rad = angle * .pi / 180.0
            let expectedSlopeMVPerMA = 1.0 + 0.5 * cos(rad) + 0.25 * sin(rad)
            let currentsA = [0.001, 0.002, 0.003] // 1, 2, 3 mA (peak)
            let voltagesV = currentsA.map { $0 * expectedSlopeMVPerMA } // mA * (mV/mA) = mV -> * 1e-3 = V
            return IVSweep(
                stem: "s\(idx)",
                temperatureK: 300,
                fieldT: 0,
                current: currentsA,
                ch1X: voltagesV,
                ch1Y: [0.0, 0.0, 0.0],
                ch2X: [0.0, 0.0, 0.0],
                ch2Y: [0.0, 0.0, 0.0],
                measurementFilePath: nil,
                sampleMetadata: ["device": "\(Int(angle))deg"],
                sourceHitID: nil
            )
        }

        var degRenderer = IVPlotRenderer()
        degRenderer.fitMode = .one
        degRenderer.angularPlotEnabled = true
        degRenderer.angularFitMode = .harmonic
        degRenderer.angularFitFold = 1
        degRenderer.displayUnits = [.deviceAngle: "deg"]
        let maybeDegPayloads = degRenderer.makeFirstHarmonicPayloads(sweeps: sweeps, device: "d1")
        let degPayloads = try #require(maybeDegPayloads)

        var radRenderer = degRenderer
        radRenderer.displayUnits = [.deviceAngle: "rad"]
        let maybeRadPayloads = radRenderer.makeFirstHarmonicPayloads(sweeps: sweeps, device: "d1")
        let radPayloads = try #require(maybeRadPayloads)

        #expect(radPayloads.displayPayload.axisMapping.xField == "Ψ (rad)")
        #expect(radPayloads.manifestPayload.axisMapping.xField == "Ψ (rad)")

        let degX = degPayloads.displayPayload.series[0].x
        let degY = degPayloads.displayPayload.series[0].y
        let radDisplayX = radPayloads.displayPayload.series[0].x
        let radManifestX = radPayloads.manifestPayload.series[0].x
        let radY = radPayloads.displayPayload.series[0].y

        #expect(degX.count == 4)
        for i in 0..<4 {
            let expectedRad = degX[i] * .pi / 180.0
            #expect(abs(radDisplayX[i] - expectedRad) < 1e-9)
            #expect(abs(radManifestX[i] - expectedRad) < 1e-9)
            #expect(abs(radY[i] - degY[i]) < 1e-9)
        }

        let degOverlay = try #require(degPayloads.displayPayload.seriesOverlays.first)
        let radOverlay = try #require(radPayloads.displayPayload.seriesOverlays.first)
        #expect(degOverlay.series.x.count == radOverlay.series.x.count)
        for i in 0..<degOverlay.series.x.count {
            #expect(abs(radOverlay.series.x[i] - degOverlay.series.x[i] * .pi / 180.0) < 1e-9)
            #expect(abs(radOverlay.series.y[i] - degOverlay.series.y[i]) < 1e-9)
        }
        #expect(abs(radOverlay.series.x.first! - radDisplayX.first!) < 1e-9)
        #expect(abs(radOverlay.series.x.last! - radDisplayX.last!) < 1e-9)
        #expect(abs(radOverlay.series.y.first! - radY.first!) < 1e-6)
        #expect(abs(radOverlay.series.y.last! - radY.last!) < 1e-6)
    }
}
