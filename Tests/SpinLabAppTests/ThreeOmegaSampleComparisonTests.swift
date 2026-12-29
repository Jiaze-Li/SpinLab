import Testing
@testable import SpinLabApp

@Suite("ThreeOmega Sample comparison")
struct ThreeOmegaSampleComparisonTests {

    private func sweep(_ device: String, _ t: Double, rahe: Double, current: Double = 1e-4) -> ThreeOmegaFieldSweepResult {
        ThreeOmegaFieldSweepResult(
            temperatureK: t, device: device,
            sourceFilePath: "\(device)-\(t)-\(rahe)-\(current)",
            hField: [-1, 0, 1], r1omega: [0, 0, 0], r3omega: [0, 0, 0],
            iRms: current,
            rahe1omega: rahe, rahe1omegaWA: rahe,
            hc1omega: nil, hc3omega: nil,
            v3omegaWindow: rahe * current, v3omegaFit: rahe * current
        )
    }

    private func compute(_ sweeps: [ThreeOmegaFieldSweepResult]) -> ThreeOmegaSampleComparison.Result {
        ThreeOmegaSampleComparison.compute(sweeps: sweeps, quantity: .rahe1omega, method: .highField)
    }

    @Test("a temperature on 2 of 3 devices compares exactly those 2")
    func partialOverlap() {
        let r = compute([
            sweep("0deg", 10, rahe: 1), sweep("30deg", 10, rahe: 2), sweep("60deg", 10, rahe: 3),
            sweep("0deg", 20, rahe: 1), sweep("30deg", 20, rahe: 2),
        ])
        #expect(r.comparableGroups.count == 2)
        let g20 = r.comparableGroups.first { abs($0.temperatureK - 20) < 0.1 }
        #expect(g20?.devicesWithAngle == ["0deg", "30deg"])
        let notes = ThreeOmegaSampleComparison.notes(r, view: .byTemperature).joined(separator: "\n")
        #expect(notes.contains("20 K: devices 0°, 30°"))
    }

    @Test("temperatures 10.0, 10.4, 10.8 never chain: 10.8 is its own group, labelled with actual temperatures")
    func toleranceDoesNotChain() {
        let r = compute([
            sweep("0deg", 10.0, rahe: 1), sweep("30deg", 10.4, rahe: 2),
            sweep("0deg", 10.8, rahe: 3), sweep("30deg", 10.8, rahe: 4),
        ])
        #expect((r.comparableGroups + r.notComparableGroups).count == 2)
        #expect((r.comparableGroups + r.notComparableGroups).allSatisfy { $0.temperatureRangeK.upperBound - $0.temperatureRangeK.lowerBound <= 0.5 })
        let notes = ThreeOmegaSampleComparison.notes(r, view: .byTemperature).joined(separator: "\n")
        #expect(notes.contains("10.2 K (10–10.4 K)"))
        #expect(notes.contains("10.8 K: devices"))
        #expect(r.comparableGroups.count == 2)
    }

    @Test("plotted source refs follow the view: unreadable angle and single-device temperatures are not in by-temperature")
    func plottedRefsAgreeWithView() {
        let sweeps = [
            sweep("0deg", 10, rahe: 1), sweep("30deg", 10, rahe: 2),
            sweep("0deg", 5, rahe: 1), sweep("wafer", 10, rahe: 9),
        ]
        let r = compute(sweeps)
        let byT = r.plottedSourceRefs(view: .byTemperature)
        #expect(byT == Set(sweeps.prefix(2).map(\.stableSourceRef)))
        #expect(r.plottedSourceRefs(view: .byDevice) == Set(sweeps.map(\.stableSourceRef)))
    }

    @Test("a temperature on a single device is listed, not dropped")
    func singleDeviceTemperature() {
        let r = compute([sweep("0deg", 10, rahe: 1), sweep("30deg", 10, rahe: 2), sweep("0deg", 5, rahe: 1)])
        #expect(r.comparableGroups.count == 1)
        #expect(r.notComparableGroups.count == 1)
        #expect(ThreeOmegaSampleComparison.notes(r, view: .byTemperature).joined().contains("one device only"))
    }

    @Test("different excitation currents never share a group")
    func currentMismatch() {
        let r = compute([
            sweep("0deg", 10, rahe: 1, current: 1e-4), sweep("30deg", 10, rahe: 2, current: 1e-4),
            sweep("0deg", 10, rahe: 1.1, current: 2e-4), sweep("30deg", 10, rahe: 2.1, current: 2e-4),
        ])
        #expect(r.comparableGroups.count == 2)
        #expect(r.hasMultipleCurrents)
        #expect(Set(r.comparableGroups.map(\.currentA)).count == 2)
        let r2 = compute([sweep("0deg", 10, rahe: 1, current: 1e-4), sweep("30deg", 10, rahe: 2, current: 2e-4)])
        #expect(r2.comparableGroups.isEmpty)
        #expect(r2.notComparableGroups.count == 2)
    }

    @Test("repeats are all kept and their spread is reported")
    func repeatsKept() throws {
        let r = compute([sweep("0deg", 10, rahe: 1.0), sweep("0deg", 10.1, rahe: 1.2), sweep("30deg", 10, rahe: 2)])
        let group = try #require(r.comparableGroups.first)
        #expect(group.points.count == 3)
        let rep = try #require(r.repeatsByGroup[group]?.first)
        #expect(rep.device == "0deg" && rep.count == 2)
        #expect(abs(rep.absoluteSpread - 0.2) < 1e-9)
        #expect(abs((rep.relativeSpread ?? 0) - 0.2 / 1.1) < 1e-9)
    }

    @Test("temperatures further apart than the tolerance stay distinct")
    func temperatureTolerance() {
        let r = compute([sweep("0deg", 10, rahe: 1), sweep("30deg", 10.6, rahe: 2)])
        #expect(r.comparableGroups.isEmpty)
        #expect((r.comparableGroups + r.notComparableGroups).count == 2)
    }

    @Test("a device without a readable angle is excluded from the angle view with a reason")
    func unparseableAngle() {
        let r = compute([sweep("0deg", 10, rahe: 1), sweep("30deg", 10, rahe: 2), sweep("bridge", 10, rahe: 9)])
        #expect(r.excludedFromAngleView.map(\.device) == ["bridge"])
        #expect(r.comparableGroups.first?.devicesWithAngle == ["0deg", "30deg"])
        #expect(r.deviceSeries.contains { $0.device == "bridge" })
    }

    @Test("single-temperature Sample and empty input")
    func edgeCases() {
        let one = compute([sweep("0deg", 10, rahe: 1), sweep("30deg", 10, rahe: 2)])
        #expect(one.comparableGroups.count == 1)
        let empty = compute([])
        #expect(empty.comparableGroups.isEmpty && empty.notComparableGroups.isEmpty && empty.deviceSeries.isEmpty)
        #expect(ThreeOmegaPlotRenderer().makeSampleComparisonPayload(result: empty, view: .byTemperature, device: "D", method: .highField) == nil)
    }

    @Test("by-device view has one series per device in ascending temperature")
    func byDevice() throws {
        let sweeps = [sweep("0deg", 20, rahe: 1), sweep("0deg", 10, rahe: 2), sweep("30deg", 10, rahe: 3)]
        let payload = try #require(ThreeOmegaPlotRenderer().makeRAHEVsDevicePayload(
            harmonic: 1, sweeps: sweeps, device: "D", method: .highField, view: .byDevice))
        #expect(payload.series.count == 2)
        #expect(payload.series[0].x == [10, 20])
        #expect(payload.series[0].y == [2, 1])
    }

    @Test("the computation payload and notes are what the Workbench route uses")
    func parity() throws {
        let sweeps = [sweep("0deg", 10, rahe: 1), sweep("30deg", 10, rahe: 2), sweep("0deg", 20, rahe: 1), sweep("30deg", 20, rahe: 3)]
        let ingestion = ThreeOmegaIngestionResult(fieldSweeps: sweeps, device: "D")
        for view in ThreeOmegaSampleComparison.View.allCases {
            var methods = ThreeOmegaPlotComputation.Methods()
            methods.comparisonView = view
            let shown = try #require(ThreeOmegaPlotComputation.displayPayload(.rahe1omegaVsDevice, ingestion: ingestion, methods: methods))
            let direct = ThreeOmegaPlotRenderer().makeRAHEVsDevicePayload(
                harmonic: 1, sweeps: sweeps, device: "D", method: .highField, view: view)
            #expect(shown.payload == direct)
            #expect(shown.warnings == ThreeOmegaSampleComparison.notes(
                ThreeOmegaPlotComputation.sampleComparison(.rahe1omegaVsDevice, ingestion: ingestion, methods: methods), view: view))
        }
    }

    @Test("A selected second harmonic keeps its physical order across sweep and comparison plots")
    func secondHarmonicLabels() throws {
        let sweeps = ["0deg", "45deg"].enumerated().map { index, device in
            var row = sweep(device, 10, rahe: index == 0 ? -2 : 1)
            row.standardInput = ThreeOmegaStandardInput(
                datasetID: "d\(index)", revision: 1, sourceID: "s\(index)", sampleUID: "sample",
                harmonic: 2, device: device, concerns: []
            )
            return row
        }
        let input = ThreeOmegaIngestionResult(fieldSweeps: sweeps, device: "D")
        let compared = try #require(ThreeOmegaPlotComputation.manifestPayload(.rahe3omegaVsDevice, ingestion: input))
        #expect(compared.axisMapping.yField.contains("2ω"))
        #expect(compared.semanticParams["harmonic"] == "2ω")
        #expect(compared.semanticParams["tabKey"] == "rahe3omegaVsDevice")
        let values = try #require(compared.series.first?.y)
        #expect(values.count == 2 && values[0] < 0 && values[1] > 0)
        let fieldInput = ThreeOmegaIngestionResult(fieldSweeps: [sweeps[0]], device: "0deg")
        let field = try #require(ThreeOmegaPlotComputation.manifestPayload(.fieldSweep3omega, ingestion: fieldInput))
        #expect(field.axisMapping.yField.contains("2ω"))
        #expect(ThreeOmegaWorkbenchTab.rahe3omegaVsDevice.displayName(harmonic: 2).contains("2ω"))
    }

    @Test("the RAHE-vs-device tabs keep their stable keys so saved plots still open")
    func legacyKeys() {
        #expect(ThreeOmegaWorkbenchTab.tab(forStableKey: "rahe1omegaVsDevice") == .rahe1omegaVsDevice)
        #expect(ThreeOmegaWorkbenchTab.tab(forStableKey: "rahe3omegaVsDevice") == .rahe3omegaVsDevice)
        let sweeps = [sweep("0deg", 10, rahe: 1), sweep("30deg", 10, rahe: 2)]
        let payload = ThreeOmegaPlotRenderer().makeRAHE3omegaVsDevicePayload(sweeps: sweeps, device: "D", method: .highField)
        #expect(payload?.semanticParams["tabKey"] == "rahe3omegaVsDevice")
        #expect(payload?.axisMapping.xField == "Ψ (deg)")
    }

    @Test("a Plot saved from the old single-temperature tab keeps its series identity")
    func legacySeriesIdentity() throws {
        let sweeps = [sweep("0deg", 10, rahe: 1), sweep("30deg", 10, rahe: 2)]
        for harmonic in [1, 3] {
            let payload = try #require(ThreeOmegaPlotRenderer().makeRAHEVsDevicePayload(
                harmonic: harmonic, sweeps: sweeps, device: "D", method: .highField))
            #expect(payload.series.count == 1)
            let key = try #require(payload.series[0].metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey])
            let tab = harmonic == 1 ? "rahe-1omega-vs-device" : "rahe-3omega-vs-device"
            #expect(key == "3w:\(tab):series:rahe-\(harmonic)omega")
        }
        // Several groups are new series and get their own ids.
        let many = [sweep("0deg", 10, rahe: 1), sweep("30deg", 10, rahe: 2), sweep("0deg", 20, rahe: 1), sweep("30deg", 20, rahe: 2)]
        let payload = try #require(ThreeOmegaPlotRenderer().makeRAHE1omegaVsDevicePayload(sweeps: many, device: "D", method: .highField))
        #expect(payload.series.count == 2)
        #expect(!payload.series.contains { $0.metadata[WorkbenchSeriesOrderKeyResolver.seriesIdentityMetadataKey]?.hasSuffix(":rahe-1omega") == true })
    }

    @Test("different excitation frequencies never merge into one comparable group")
    func frequenciesStaySeparate() {
        var s0Fast = sweep("0deg", 70, rahe: 1.0)
        s0Fast.sourceFilePath = "0-fast"
        s0Fast.frequencyHz = 317.3
        var s30Fast = sweep("30deg", 70, rahe: 2.0)
        s30Fast.sourceFilePath = "30-fast"
        s30Fast.frequencyHz = 317.5
        var s0Slow = sweep("0deg", 70, rahe: 3.0)
        s0Slow.sourceFilePath = "0-slow"
        s0Slow.frequencyHz = 17.0
        var s30Unknown = sweep("30deg", 70, rahe: 4.0)
        s30Unknown.sourceFilePath = "30-unk"
        s30Unknown.frequencyHz = nil

        let r = ThreeOmegaSampleComparison.compute(
            sweeps: [s0Fast, s30Fast, s0Slow, s30Unknown], quantity: .rahe3omega, method: .highField
        )
        #expect(r.hasMultipleFrequencies)
        #expect(r.comparableGroups.count == 1)
        #expect(r.comparableGroups[0].devicesWithAngle == ["0deg", "30deg"])
        #expect(r.notComparableGroups.count == 2)
        let notes = ThreeOmegaSampleComparison.notes(r, view: .byTemperature)
        #expect(notes.contains { $0.contains("317") })
        #expect(notes.contains { $0.contains("17") })
        #expect(notes.contains { $0.contains("freq unknown") })
    }

    @Test("two distinct devices at the same crystal angle are not treated as a cross-direction comparison")
    func sameAngleTwoDevicesNotCrossDirection() {
        var sA = sweep("0deg_A", 70, rahe: 1.0)
        sA.sourceFilePath = "a"
        var sB = sweep("0deg_B", 70, rahe: 1.5)
        sB.sourceFilePath = "b"
        let r = ThreeOmegaSampleComparison.compute(sweeps: [sA, sB], quantity: .rahe3omega, method: .highField)
        #expect(r.comparableGroups.isEmpty)
        #expect(r.notComparableGroups.count == 1)
        #expect(r.notComparableGroups[0].devicesWithAngle == ["0deg_A", "0deg_B"])
        #expect(r.notComparableGroups[0].distinctAngles == [0.0])
        #expect(r.deviceSeries.count == 2)
        let notes = ThreeOmegaSampleComparison.notes(r, view: .byTemperature)
        #expect(!notes.contains { $0.contains("No temperature was measured") })
        #expect(notes.contains { $0.contains("one crystal angle only") && $0.contains("0deg_A") && $0.contains("0deg_B") })
    }

    @Test("saved field-sweep manifest payload carries 2ω title, axis label, and harmonic semantic param")
    func savedFieldSweepManifestCarriesHarmonic() {
        var s = sweep("30deg", 70, rahe: -1.2)
        s.sourceFilePath = "ds-2w"
        s.standardInput = ThreeOmegaStandardInput(
            datasetID: "ds-2w", revision: 1, sourceID: "src-1", sampleUID: "smp-1",
            harmonic: 2, device: "30deg", concerns: []
        )
        s.sampleID = "S1#70"
        let manifest2w = ThreeOmegaFormalFigure.fieldSweepManifestPayload(
            .fieldSweep3omega, workflowID: "3w", device: "30deg", deviceMode: "single", devices: ["30deg"],
            inputFiles: ["ds-2w"], fieldSweeps: [s], seriesOrder: nil,
            titleTemplate: "#tab #device #sample", titleTokens: ["sample": "S1"]
        )
        #expect(manifest2w.series.map(\.sourceRef) == ["ds-2w"])
        #expect(manifest2w.series.map(\.sampleID) == ["S1#70"])
        #expect(manifest2w.title.contains("R(2ω)"))
        #expect(manifest2w.axisMapping.yField.contains("R(2ω)"))
        #expect(manifest2w.semanticParams["harmonic"] == "2ω")
    }

    // MARK: - #532 Regression Reproductions

    @Test("T, I, f tolerance boundaries keep two pairs separate and never chain across reordered input")
    func toleranceBoundariesAndOrderIndependence() {
        // Scenario 3 (temperature): first pair 70.0/70.4 K, second pair 70.6/70.6 K (existing 0.5 K rule)
        let pair1_0 = sweep("0deg", 70.0, rahe: 1.0, current: 1e-3)
        let pair1_30 = sweep("30deg", 70.4, rahe: 1.01, current: 1e-3)
        let pair2_0 = sweep("0deg", 70.6, rahe: 2.0, current: 1e-3)
        let pair2_30 = sweep("30deg", 70.6, rahe: 1.91, current: 1e-3)

        let forward = ThreeOmegaSampleComparison.compute(
            sweeps: [pair1_0, pair1_30, pair2_0, pair2_30], quantity: .rahe3omega, method: .window
        )
        let reversed = ThreeOmegaSampleComparison.compute(
            sweeps: [pair2_30, pair2_0, pair1_30, pair1_0], quantity: .rahe3omega, method: .window
        )
        #expect(forward.comparableGroups.count == 2)
        #expect(reversed.comparableGroups.count == 2)
        #expect(forward.comparableGroups == reversed.comparableGroups)

        // Current boundary (2%): 1.00 mA / 1.015 mA vs 1.03 mA / 1.03 mA
        let i1_0 = sweep("0deg", 70.0, rahe: 1.0, current: 1.00e-3)
        let i1_30 = sweep("30deg", 70.0, rahe: 1.01, current: 1.015e-3)
        let i2_0 = sweep("0deg", 70.0, rahe: 2.0, current: 1.03e-3)
        let i2_30 = sweep("30deg", 70.0, rahe: 1.91, current: 1.03e-3)
        let iResult = ThreeOmegaSampleComparison.compute(
            sweeps: [i1_0, i1_30, i2_0, i2_30], quantity: .rahe3omega, method: .window
        )
        #expect(iResult.comparableGroups.count == 2)
        #expect(iResult.hasMultipleCurrents)

        // Frequency boundary (2%): 100 Hz / 101.5 Hz vs 103 Hz / 103 Hz
        var f1_0 = sweep("0deg", 70.0, rahe: 1.0, current: 1e-3); f1_0.frequencyHz = 100.0; f1_0.sourceFilePath = "f1_0"
        var f1_30 = sweep("30deg", 70.0, rahe: 1.01, current: 1e-3); f1_30.frequencyHz = 101.5; f1_30.sourceFilePath = "f1_30"
        var f2_0 = sweep("0deg", 70.0, rahe: 2.0, current: 1e-3); f2_0.frequencyHz = 103.0; f2_0.sourceFilePath = "f2_0"
        var f2_30 = sweep("30deg", 70.0, rahe: 1.91, current: 1e-3); f2_30.frequencyHz = 103.0; f2_30.sourceFilePath = "f2_30"
        let fResult = ThreeOmegaSampleComparison.compute(
            sweeps: [f1_0, f1_30, f2_0, f2_30], quantity: .rahe3omega, method: .window
        )
        #expect(fResult.comparableGroups.count == 2)
        #expect(fResult.hasMultipleFrequencies)
    }

    @Test("HFE fit failure never silently falls back to WA or mixes methods across angles")
    func hfeFitFailureNeverMixesWithWA() {
        var s0Failed = sweep("0deg", 70.0, rahe: 1.0, current: 1e-3)
        s0Failed.sourceFilePath = "0-fail"
        s0Failed.v3omegaWindow = 10e-9
        s0Failed.v3omegaFit = nil

        var s30OK = sweep("30deg", 70.0, rahe: 2.0, current: 1e-3)
        s30OK.sourceFilePath = "30-ok"
        s30OK.v3omegaWindow = 25e-9
        s30OK.v3omegaFit = 40e-9

        // One angle fails HFE: HFE comparison must NOT pair 30° HFE with 0° WA
        let partialHFE = ThreeOmegaSampleComparison.compute(
            sweeps: [s0Failed, s30OK], quantity: .rahe3omega, method: .highField
        )
        #expect(partialHFE.comparableGroups.isEmpty)
        let notesPartial = ThreeOmegaSampleComparison.notes(partialHFE, view: .byTemperature).joined(separator: "\n")
        #expect(notesPartial.lowercased().contains("hfe"))

        // Both angles fail HFE: HFE comparison must NOT masquerade WA as HFE
        var s30Failed = s30OK
        s30Failed.sourceFilePath = "30-fail"
        s30Failed.v3omegaFit = nil
        let bothFailedHFE = ThreeOmegaSampleComparison.compute(
            sweeps: [s0Failed, s30Failed], quantity: .rahe3omega, method: .highField
        )
        #expect(bothFailedHFE.comparableGroups.isEmpty)
        #expect(bothFailedHFE.notComparableGroups.isEmpty)

        // Meanwhile WA comparison still succeeds with both pure WA values
        let waOK = ThreeOmegaSampleComparison.compute(
            sweeps: [s0Failed, s30Failed], quantity: .rahe3omega, method: .window
        )
        #expect(waOK.comparableGroups.count == 1)
    }

    @Test("Multi-angle partial HFE fit failure preserves 60° − 0° group and reports 30° missing fit")
    func multiAnglePartialHFEFitFailure() throws {
        var s0 = sweep("0deg", 70.0, rahe: 1.0, current: 1e-3)
        s0.sourceFilePath = "0-ok"
        s0.v3omegaWindow = 10e-9
        s0.v3omegaFit = 12e-9

        var s30Fail = sweep("30deg", 70.0, rahe: 2.0, current: 1e-3)
        s30Fail.sourceFilePath = "30-fail"
        s30Fail.v3omegaWindow = 30e-9
        s30Fail.v3omegaFit = nil

        var s60 = sweep("60deg", 70.0, rahe: 3.0, current: 1e-3)
        s60.sourceFilePath = "60-ok"
        s60.v3omegaWindow = 70e-9
        s60.v3omegaFit = 82e-9

        let hfe = ThreeOmegaSampleComparison.compute(
            sweeps: [s0, s30Fail, s60], quantity: .rahe3omega, method: .highField
        )
        let grp = try #require(hfe.comparableGroups.first)
        #expect(grp.distinctAngles == [0.0, 60.0])
        #expect(Set(grp.points.map(\.sourceRef)) == ["0-ok", "60-ok"])
        #expect(hfe.missingFitItems.map(\.sourceRef) == ["30-fail"])
        #expect(hfe.missingFitItems.first?.angle == 30.0)
        let notes = ThreeOmegaSampleComparison.notes(hfe, view: .byTemperature).joined(separator: "\n")
        #expect(notes.contains("30°"))
        #expect(notes.lowercased().contains("hfe"))
    }
}
