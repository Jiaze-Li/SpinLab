import Foundation
import ImageIO
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #666 part B: the standard 3ω figure set and its coverage. Synthetic data only; the hand computation is
/// `ThreeOmegaReadOnlyAnalysisTests` (1ω R_AHE 3 Ω, 2ω 1 mΩ, 3ω 2 mΩ at I_rms = 2 mA).
@Suite("3ω standard figure set", .rulesGlobalState)
struct ThreeOmegaStandardFigureSetTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias T = ThreeOmegaReadOnlyAnalysisTests
    typealias S = ThreeOmegaStandardFigureSet
    typealias C = ThreeOmegaStandardFigureContract

    let base = T()

    func figures(_ e: P2a.Env, request: S.Request = S.Request()) throws -> (loaded: ThreeOmegaStandardFigureRun.Loaded, out: S.Output) {
        let loaded = try ThreeOmegaStandardFigureRun.load(selection: .init(sampleUIDs: [e.s.uidA]), rootURL: e.root, service: e.service, extractions: request.needsExtractions)
        return (loaded, S.build(samples: loaded.samples, reads: loaded.reads, request: request))
    }

    /// Everything a request can ask for.
    static let everything = S.Request(views: S.View.allCases, versusTemperature: true)

    func tempFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "spinlab-figures-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// The row of one Sample, temperature and harmonic (a batch row names no single device).
    func row(_ out: S.Output, t: Double? = 30, h: Int) throws -> C.CoverageRow {
        try #require(out.coverage.first { r in
            r.harmonic == h && (t == nil ? r.temperatureK == nil : abs((r.temperatureK ?? -999) - (t ?? 0)) < 0.2)
        }, "no row \(h)ω at \(String(describing: t)): \(out.coverage)")
    }

    /// Every Sample × temperature × harmonic has exactly one row.
    func expectReconciled(_ out: S.Output, temperatures: [Double], sample: String) {
        var expected = Set<String>()
        for t in temperatures { for h in S.standardHarmonics { expected.insert("\(sample)|\(Int(t))|\(h)") } }
        let rows = out.coverage.filter { $0.temperatureK != nil }.map { "\($0.sampleUID)|\(Int(($0.temperatureK ?? 0).rounded()))|\($0.harmonic)" }
        #expect(Set(rows) == expected && rows.count == expected.count, "rows \(rows.sorted()) expected \(expected.sorted())")
    }

    func close(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) <= 1e-9 * abs(b) + 1e-15 } ?? false }

    @Test("Each field direction is its own run, and the two meet at the turning points")
    func branches() {
        let (up, down) = S.branches(field: [1, 0, -1, 0, 1])
        #expect(down == [[0, 1, 2]] && up == [[2, 3, 4]])
        let multi = S.branches(field: [0, 1, 0, -1, 0, 1, 0])
        #expect(multi.up.count == 2 && multi.down.count == 2)
        // A plateau keeps the direction it is in.
        let plateau = S.branches(field: [0, 1, 1, 0])
        #expect(plateau.up == [[0, 1, 2]] && plateau.down == [[2, 3]])
        #expect(S.branches(field: [1]).up.isEmpty)
    }

    @Test("Hand-computed set: 0°, 30° and a 3ω-only 60° are drawn together, one figure per harmonic, nothing missing from the coverage")
    func handComputedSet() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try base.add(e, device: "0deg", csv: T.csv())
        let repeated = try base.add(e, device: "0deg", csv: T.csv(salt: 1))
        let b = try base.add(e, device: "30deg", csv: T.csv())
        let c = try base.add(e, device: "60deg", csv: T.csv(harmonics: ["3", "3", "3"], instruments: ["10"]))
        let before = try base.snapshot(e.root)
        let (loaded, out) = try figures(e)
        #expect(loaded.inputs.analyzed == 4 && loaded.inputs.failed == 0)
        expectReconciled(out, temperatures: [30], sample: e.s.uidA)

        // The default is the processed loops and nothing else: no extraction was run, none is needed.
        #expect(out.figures.count == 3 && out.figures.allSatisfy { $0.figure.kind == "loopOverlay" && $0.figure.view == "processed" })
        #expect(loaded.reads.allSatisfy { $0.outcomes.values.compactMap(\.sweep).allSatisfy { $0.extraction == nil } })
        for h in 1...2 {
            let r = try row(out, h: h)
            #expect(r.state == "drawn" && r.figures.count == 1 && r.devices == ["0deg", "30deg", "60deg"], "\(r)")
            #expect(r.reason.contains(c.dataset), "the 60° Dataset has no \(h)ω: \(r.reason)")
        }
        let third = try #require(out.figures.first { $0.figure.harmonic == 3 })
        #expect(try row(out, h: 3).state == "drawn" && third.figure.devices == ["0deg", "30deg", "60deg"] && third.figure.device == nil)
        let first = try #require(out.figures.first { $0.figure.harmonic == 1 })
        #expect(first.figure.devices == ["0deg", "30deg"])
        #expect(third.figure.repeats == 2 && Set(third.figure.datasets.map(\.id)) == [a.dataset, repeated.dataset, b.dataset, c.dataset])
        #expect(third.figure.caption.contains("0°: 2 sweeps") && third.figure.caption.contains("30°: 1 sweep") && third.figure.caption.contains("60°: 1 sweep"))
        #expect(third.figure.unit == "mΩ" && third.figure.conditions.method == nil && third.figure.temperatureK.map { abs($0 - 30) < 0.02 } == true)
        // One loop is one series: one colour, one solid line, one label, both directions inside it.
        let labels = third.payload.series.map(\.label)
        // A device measured twice keeps its colour; the number and the shade tell its sweeps apart (#1020).
        #expect(labels == ["0° #1", "0° #2", "30°", "60°"], "\(labels)")
        #expect(third.payload.series.allSatisfy { !$0.dashed && $0.x.count == 41 && $0.lineWidth == 2.0 })
        #expect(third.payload.series.map(\.colorSlot) == [0, 0, 1, 2])
        #expect(third.payload.series.map(\.colorShade) == [nil, 0.5, nil, nil])
        let layout = WorkbenchPlotLayout.compute(options: .init(), payload: third.payload, legendPoint: nil)
        #expect(layout.legendRows.map(\.originalLabel) == ["0° #1", "0° #2", "30°", "60°"])
        #expect(third.figure.caption.contains("not the order of measurement"))
        // The values drawn are the stored curve values, whatever the shade.
        for (series, id) in zip(third.payload.series, [a, repeated].map(\.dataset).sorted() + [b.dataset, c.dataset]) {
            #expect(series.sourceRef == id)
        }
        let labelled = Dictionary(grouping: third.data.curves.filter { $0.role == "sweep" }, by: \.label).mapValues { Set($0.compactMap(\.datasetID)) }
        #expect(labelled["0° #1"] == [[a, repeated].map(\.dataset).sorted()[0]] && labelled["0° #2"] == [[a, repeated].map(\.dataset).sorted()[1]])
        // The direction stays in the stored curve values.
        #expect(Set(third.data.curves.filter { $0.role == "sweep" }.compactMap(\.branch)) == ["up", "down"])
        #expect(!third.data.curves.contains { $0.role == "hfe" })
        // 0° is always the first colour; the field axis is shared by a Sample's figures.
        for spec in out.figures {
            for s in spec.payload.series { #expect(s.label.hasPrefix("0°") ? s.colorSlot == 0 : s.colorSlot != 0 && s.colorSlot != nil, "\(s.label)") }
        }
        #expect(Set(out.figures.map { "\($0.fieldRange.lowerBound)|\($0.fieldRange.upperBound)" }).count == 1)
        #expect(third.payload.axisMapping.xField.contains("μ₀H") && third.payload.axisMapping.yField.contains("mΩ") && third.payload.axisMapping.yField.contains("3ω"))
        #expect(third.payload.series.flatMap(\.y).filter(\.isFinite).map(abs).max().map { $0 < 100 } == true, "values are shown in mΩ, not as 2e-3")
        #expect(try base.snapshot(e.root) == before)
    }

    @Test("Asked for, the fit view and R_AHE(T) and Hc(T) are drawn with the numbers of the hand computation")
    func extractionsOnRequest() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "0deg", csv: T.csv(salt: 1))
        _ = try base.add(e, device: "30deg", csv: T.csv())
        let (_, out) = try figures(e, request: Self.everything)
        let loops = out.figures.filter { $0.figure.kind == "loopOverlay" }
        #expect(loops.count == 9 && Set(loops.map(\.figure.view)) == ["raw", "processed", "fit"])
        for spec in loops where spec.figure.view == "fit" {
            let expected = spec.figure.harmonic == 1 ? 3 : spec.figure.harmonic == 2 ? 1e-3 : 2e-3
            #expect(spec.data.sweeps.allSatisfy { close($0.raheHFEOhm, expected) }, "\(spec.figure.harmonic)ω \(spec.data.sweeps)")
            #expect(spec.data.curves.contains { $0.role == "hfe" } && spec.payload.series.contains { $0.label == "30° HFE" })
            #expect(spec.figure.conditions.method == "HFE")
        }
        // The loops of the other views carry no HFE line.
        #expect(loops.filter { $0.figure.view != "fit" }.allSatisfy { !$0.data.curves.contains { $0.role == "hfe" } })
        let rahe = out.figures.filter { $0.figure.kind == "raheVsT" }
        #expect(rahe.count == 3 && rahe.allSatisfy { $0.figure.view == "fit" && $0.figure.conditions.method == "HFE" })
        let rahe3 = try #require(rahe.first { $0.figure.harmonic == 3 })
        #expect(rahe3.data.curves.filter { $0.role == "point" }.count == 3 && rahe3.figure.repeats == 2)
        #expect(rahe3.data.curves.filter { $0.role == "point" }.allSatisfy { close($0.y.first, 2e-3) })
        #expect(rahe3.payload.series.first { $0.label == "0deg" || $0.label == "0°" }?.colorSlot == 0)
        #expect(out.figures.contains { $0.figure.kind == "hcVsT" })
        // Not asked for: no R_AHE(T) and no Hc(T).
        let (_, plain) = try figures(e, request: S.Request(views: S.View.allCases))
        #expect(plain.figures.allSatisfy { $0.figure.kind == "loopOverlay" })
    }

    @Test("The values of a fit figure are the values analyze run reports for the same Datasets")
    func agreesWithAnalyzeRun() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "30deg", csv: T.csv())
        _ = try base.add(e, device: "60deg", csv: T.csv(harmonics: ["3", "3", "3"], instruments: ["10"]))
        let (_, out) = try figures(e, request: S.Request(views: [.fit]))
        let report = try base.analyze(e, samples: [e.s.uidA])
        #expect(out.figures.contains { $0.figure.view == "fit" })
        for spec in out.figures where spec.figure.kind == "loopOverlay" && spec.figure.view == "fit" {
            for facts in spec.data.sweeps {
                let sweep = try #require(report.sweeps.first { $0.datasetID == facts.datasetID && $0.harmonic == max(spec.figure.harmonic, 2) })
                if spec.figure.harmonic == 1 {
                    let hfe = try #require(sweep.rahe1omegaHFEOhm)
                    #expect(close(facts.raheHFEOhm, hfe))
                } else {
                    let hfe = try #require(sweep.raheHFEOhm), wa = try #require(sweep.raheWAOhm)
                    #expect(close(facts.raheHFEOhm, hfe) && close(facts.raheWAOhm, wa))
                    #expect(facts.hcT == sweep.hcT)
                }
            }
        }
    }

    @Test("The processed loop and the HFE lines are the fit's own: (b⁺ − b⁻)/2 is the reported value")
    func linesAreTheFit() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try base.add(e, device: "0deg", csv: T.csv())
        let resolved = try e.service.resolveMeasurementInput(datasetID: a.dataset, expectedSampleUID: e.s.uidA, rootURL: e.root)
        let (result, reading) = try R.v2Result(resolved, harmonic: 3)
        let sweeps = S.sweeps(reading: reading, revision: 1, extraction: ThreeOmegaFitUseCase().analyse(signals: reading.signals))
        let third = try #require(sweeps[3]), first = try #require(sweeps[1])
        let lines = try #require(third.extraction?.lines)
        let value = 0.5 * (lines.positiveIntercept - lines.negativeIntercept)
        #expect(close(value, try #require(result.v3omegaFit) / reading.signals.iRms))
        #expect(close(third.extraction?.raheHFEOhm, value))
        for (p, q) in zip(third.processed, result.r3omega) { #expect(abs(p - q) <= 1e-9 * max(abs(q), 1e-9)) }
        let firstLines = try #require(first.extraction?.lines)
        #expect(close(0.5 * (firstLines.positiveIntercept - firstLines.negativeIntercept), try #require(result.rahe1omega)))
        #expect(third.raw.count == third.field.count && third.raw != third.processed)
        // Loops alone: the same processed values, no fit run.
        let alone = try #require(S.sweeps(reading: reading, revision: 1)[3])
        #expect(alone.extraction == nil && alone.processed == third.processed && alone.raw == third.raw)
    }

    @Test("No 0° device: the other devices are compared together, and no device is picked as a reference")
    func noReferenceIsNeeded() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "30deg", csv: T.csv())
        _ = try base.add(e, device: "60deg", csv: T.csv(scale: 0.5))
        let (_, out) = try figures(e)
        expectReconciled(out, temperatures: [30], sample: e.s.uidA)
        #expect(out.coverage.allSatisfy { $0.state == "drawn" && $0.figures.count == 1 && $0.devices == ["30deg", "60deg"] })
        #expect(out.figures.count == 3 && out.figures.allSatisfy { $0.figure.devices == ["30deg", "60deg"] && $0.figure.referenceDevice == nil })
        // The first device has the first colour only when it is at 0°; here the colours are the devices' own.
        #expect(out.figures[0].payload.series.map(\.colorSlot) == [1, 2])

        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "0deg#2", csv: T.csv(salt: 5))
        let (_, two) = try figures(e)
        // Two devices at 0°: all are drawn, the first keeps the 0° colour, and the Sample says so.
        #expect(two.coverage.allSatisfy { $0.state == "drawn" } && two.notes.contains { $0.contains("more than one device is at 0°") })
        #expect(two.figures[0].payload.series.filter { $0.colorSlot == 0 }.count == 1)
    }

    @Test("An ambiguous channel (#398) and an unreadable Dataset are what they are, never a missing measurement")
    func failuresAreNamed() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        let ambiguous = try base.add(e, device: "30deg", csv: T.csv(harmonics: ["1", "3", "3"]))
        let broken = try base.add(e, device: "60deg", csv: T.csv(salt: 2))
        let record = try #require(try e.service.listAssets(forSampleUID: e.s.uidA, rootURL: e.root).first { $0.id == broken.dataset })
        for stored in record.files { try Data("not a dataset".utf8).write(to: e.root.appending(path: record.storageRelPath + "/" + stored.name)) }
        let (loaded, out) = try figures(e)
        #expect(loaded.inputs.failed == 2)
        expectReconciled(out, temperatures: [30], sample: e.s.uidA)
        // The unreadable Dataset holds back every harmonic: drawn from the rest the figure would look complete.
        for h in 1...3 {
            let r = try row(out, h: h)
            #expect(r.state == "readFailure" && r.reason.contains(broken.dataset) && r.figures.isEmpty, "\(r)")
        }
        #expect(out.figures.isEmpty)
        #expect(ambiguous.dataset != broken.dataset)
    }

    @Test("An ambiguous channel is named as such; a device without the harmonic is listed, the others are still drawn")
    func ambiguousAndMissing() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        let ambiguous = try base.add(e, device: "30deg", csv: T.csv(harmonics: ["1", "3", "3"]))
        let (_, out) = try figures(e)
        for h in [1, 3] {
            let r = try row(out, h: h)
            #expect(r.state == "ambiguous" && r.reason.contains(ambiguous.dataset) && r.figures.isEmpty, "\(r)")
        }
        #expect(try row(out, h: 3).reason.contains("two lock-ins record 3ω"))
        // 2ω: the 30° Dataset records none, and only the 0° device does, so there is nothing to compare.
        #expect(try row(out, h: 2).state == "missingHarmonic" && row(out, h: 2).reason.contains("only 0deg records 2ω"))
    }

    @Test("A sweep with no high-field fit still has its loops; only the fit view is missing, and only when asked for")
    func fitFailure() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let coarse = [10000.0, 5000, 0, -5000, -10000, -5000, 0, 5000, 10000]
        _ = try base.add(e, device: "0deg", csv: R.csv(coarse, temperature: "30"))
        _ = try base.add(e, device: "30deg", csv: R.csv(coarse, temperature: "30"))
        // Loops alone never fail because an extraction could not be made.
        let (_, plain) = try figures(e)
        #expect(try row(plain, h: 3).state == "drawn" && plain.figures.count >= 1)
        let (_, out) = try figures(e, request: S.Request(views: [.raw, .processed, .fit]))
        let r = try row(out, h: 3)
        #expect(r.state == "fitFailure" && r.figures.count == 2 && r.reason.contains("window average does not stand in"), "\(r)")
        let views = out.figures.filter { r.figures.contains($0.figure.id) }.map(\.figure.view)
        #expect(Set(views) == ["raw", "processed"])
    }

    @Test("Another current is notComparable with its reason; a temperature with one device is listed as such")
    func conditions() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "30deg", csv: T.csv(salt: 1, current: 4.0))
        _ = try base.add(e, device: "0deg", csv: T.csv(salt: 2, temperature: "60"), temperature: "60")
        _ = try base.add(e, device: "30deg", csv: T.csv(salt: 3, temperature: "90"), temperature: "90")
        let (_, out) = try figures(e)
        expectReconciled(out, temperatures: [30, 60, 90], sample: e.s.uidA)
        for h in 1...3 {
            let current = try row(out, t: 30, h: h)
            #expect(current.state == "notComparable" && current.reason.contains("excitation current"), "\(current)")
            for t in [60.0, 90.0] {
                let alone = try row(out, t: t, h: h)
                #expect(alone.state == "notComparable" && alone.reason.contains("only one device"), "\(alone)")
            }
        }
        #expect(out.figures.isEmpty)
    }

    @Test("Several angles at several temperatures: one figure per temperature and harmonic with every device in it")
    func manyAnglesManyTemperatures() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        for (n, t) in ["30", "50", "70"].enumerated() {
            for (m, device) in ["0deg", "30deg"].enumerated() {
                _ = try base.add(e, device: device, csv: T.csv(salt: n * 4 + m, temperature: t, scale: 1 - 0.3 * Double(m)), temperature: t)
            }
        }
        _ = try base.add(e, device: "60deg", csv: T.csv(salt: 40, temperature: "30", scale: 0.4), temperature: "30")
        let (_, out) = try figures(e)
        expectReconciled(out, temperatures: [30, 50, 70], sample: e.s.uidA)
        #expect(out.figures.count == 9 && out.coverage.allSatisfy { $0.state == "drawn" })
        #expect(out.figures.filter { abs(($0.figure.temperatureK ?? 0) - 30) < 0.1 }.allSatisfy { $0.figure.devices == ["0deg", "30deg", "60deg"] })
        #expect(out.figures.filter { abs(($0.figure.temperatureK ?? 0) - 50) < 0.1 }.allSatisfy { $0.figure.devices == ["0deg", "30deg"] })
    }

    @Test("Hc is compared across devices through the same Sample comparison as R_AHE")
    func coerciveFieldComparison() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try base.add(e, device: "0deg", csv: T.csv())
        let b = try base.add(e, device: "30deg", csv: T.csv())
        let results = try [a, b].map { d -> ThreeOmegaFieldSweepResult in
            let resolved = try e.service.resolveMeasurementInput(datasetID: d.dataset, expectedSampleUID: e.s.uidA, rootURL: e.root)
            let (_, reading) = try R.v2Result(resolved, harmonic: 3)
            return S.sweeps(reading: reading, revision: 1, extraction: ThreeOmegaFitUseCase().analyse(signals: reading.signals))[3]!.extraction!.result
        }
        let hc = ThreeOmegaPlotComputation.comparison(.hcNomega, sweeps: results)
        let hc1 = ThreeOmegaPlotComputation.comparison(.hc1omega, sweeps: results)
        #expect(hc.signalHarmonic == 3 && hc1.signalHarmonic == 1)
        #expect(hc.comparableGroups.count == 1 && hc.comparableGroups[0].points.count == 2)
        #expect(hc.comparableGroups[0].points.allSatisfy { $0.value == results[0].hc3omega })
        #expect(hc1.comparableGroups[0].points.allSatisfy { $0.value == results[0].hc1omega })
        #expect(hc.missingFitItems.isEmpty)
        // R_AHE is unchanged by it.
        let rahe = ThreeOmegaPlotComputation.comparison(.rahe3omega, sweeps: results)
        #expect(rahe.comparableGroups[0].points.allSatisfy { close($0.value, 2e-3) })
    }

    @Test("Hc(2ω) is the 2ω loop's coercive field, not the 3ω one, in the sweep and in the Hc against temperature figure")
    func coerciveFieldFollowsItsHarmonic() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv(hcOe2: 5000))
        _ = try base.add(e, device: "30deg", csv: T.csv(salt: 1, hcOe2: 5000))
        let (loaded, out) = try figures(e, request: Self.everything)
        var hc: [Int: Double] = [:]
        for read in loaded.reads {
            for h in [2, 3] {
                let sweep = try #require(read.outcome(h).sweep)
                // Independent of the sweep's own number: the fit's Hc routine on this harmonic's processed loop.
                let direct = try #require(ThreeOmegaLoopExtraction.coerciveField(field: sweep.field, loop: sweep.processed).value)
                #expect(close(sweep.extraction?.hcT, direct), "\(h)ω \(String(describing: sweep.extraction?.hcT)) vs \(direct)")
                hc[h] = direct
            }
        }
        let hc2 = try #require(hc[2]), hc3 = try #require(hc[3])
        #expect(abs(hc2 - hc3) > 0.1)
        for h in [2, 3] {
            let expected = h == 2 ? hc2 : hc3
            let figure = try #require(out.figures.first { $0.figure.kind == "hcVsT" && $0.figure.harmonic == h })
            #expect(figure.data.curves.filter { $0.role == "point" }.allSatisfy { close($0.y.first, expected) }, "\(h)ω")
            #expect(figure.figure.caption.contains("Hc(\(h)ω)"))
        }
    }

    @Test("analyze figures writes only its folder, a contact sheet and a short summary, and refuses a used folder or the Library")
    func command() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "30deg", csv: T.csv())
        let before = try base.snapshot(e.root)
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = ProcessInfo.processInfo.environment["SPINLAB_FIGURES_KEEP"].map { URL(fileURLWithPath: $0, isDirectory: true).appending(path: "run-\(UUID().uuidString.prefix(6))") }
        let target = kept ?? folder
        let result = try base.cli(["figures", "--sample", e.s.uidA, "--out", target.path], library: e.root)
        #expect(result.exitCode == 0)
        let summary = try JSONDecoder().decode(ThreeOmegaStandardFigureRun.Summary.self, from: Data(try #require(result.output).utf8))
        let report = try JSONDecoder().decode(C.Report.self, from: Data(contentsOf: target.appending(path: "report.json")))
        #expect(summary.state == "done" && report.state == "done" && summary.figures == report.figures.count && summary.figures == 3)
        #expect(summary.budget.actual.images == report.figures.count && summary.budget.actual.imageBytes > 0)
        #expect(summary.budget.projected.loopFigures == 180 * 1 && summary.budget.projected.bytes > 0)
        #expect(report.contactSheets == ["contact-sheet.png"] && summary.contactSheets.count == 1)
        let sheet = try Data(contentsOf: target.appending(path: "contact-sheet.png"))
        #expect(sheet.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        for figure in report.figures {
            let png = try Data(contentsOf: target.appending(path: figure.image))
            #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
            // PNG header: width and height are big-endian at bytes 16 and 20.
            let width = png[16..<20].reduce(0) { $0 << 8 | Int($1) }, height = png[20..<24].reduce(0) { $0 << 8 | Int($1) }
            #expect(width == figure.width && height == figure.height)
            let data = try JSONDecoder().decode(C.FigureData.self, from: Data(contentsOf: target.appending(path: figure.data)))
            #expect(data.figureID == figure.id && !data.curves.isEmpty)
        }
        #expect(try base.snapshot(e.root) == before)
        #expect(try e.service.listPlots(rootURL: e.root).isEmpty)

        // The folder is new: a second run into it is refused, and so is the Library.
        #expect(throws: (any Error).self) { try base.cli(["figures", "--sample", e.s.uidA, "--out", target.path], library: e.root) }
        #expect(throws: (any Error).self) { try base.cli(["figures", "--sample", e.s.uidA, "--out", e.root.appending(path: "figs").path], library: e.root) }
        #expect(throws: (any Error).self) { try base.cli(["figures", "--sample", e.s.uidA], library: e.root) }
        #expect(throws: (any Error).self) { try base.cli(["figures", "--out", tempFolder().path], library: e.root) }
        #expect(throws: (any Error).self) { try base.cli(["figures", "--sample", e.s.uidA, "--views", "bogus", "--out", tempFolder().path], library: e.root) }
        #expect(throws: (any Error).self) { try base.cli(["figures", "--sample", e.s.uidA, "--with", "alpha", "--out", tempFolder().path], library: e.root) }
        #expect(try ThreeOmegaStandardFigureRun.parseViews("fit,raw") == [.raw, .fit])
        #expect(try ThreeOmegaStandardFigureRun.parseViews(nil) == [.processed])
        let asked = try ThreeOmegaStandardFigureRun.parseRequest(views: nil, with: "rahe-hc", offset: "gap")
        #expect(asked.versusTemperature && asked.offsetGapFraction != nil && asked.needsExtractions)
        #expect(try base.snapshot(e.root) == before)
    }

    @Test("analyze extract writes one table of R_AHE by HFE, by WA and Hc, for any subset, draws nothing and saves nothing")
    func extractCommand() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "30deg", csv: T.csv(scale: 0.7))
        let before = try base.snapshot(e.root)
        let folder = tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let table = folder.appending(path: "table.csv")
        let result = try base.cli(["extract", "--sample", e.s.uidA, "--out", table.path], library: e.root)
        #expect(result.exitCode == 0)
        let text = try #require(result.output)
        #expect(text.utf8.count < 4000, "the printed summary is \(text.utf8.count) bytes")
        let summary = try JSONDecoder().decode(ThreeOmegaExtractionTable.Summary.self, from: Data(text.utf8))
        #expect(summary.state == "done" && summary.rows == 2 * 3 * 3 && summary.methods == ["HFE", "WA", "Hc"])
        if let keep = ProcessInfo.processInfo.environment["SPINLAB_FIGURES_KEEP"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) {
            try? FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: table, to: keep.appending(path: "extract-table.csv"))
            try? text.write(to: keep.appending(path: "extract-summary.json"), atomically: true, encoding: .utf8)
        }
        let lines = try String(contentsOf: table, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.first == ThreeOmegaExtractionTable.header.joined(separator: ",") && lines.count == 1 + summary.rows)
        // sample, device, temperature, harmonic, method, value, unit, dataset, reason
        let cells = lines.dropFirst().map { $0.components(separatedBy: ",") }
        func value(_ device: String, _ harmonic: Int, _ method: String) -> (value: Double?, unit: String)? {
            cells.first { $0[1] == device && $0[3] == "\(harmonic)" && $0[4] == method }.map { (Double($0[5]), $0[6]) }
        }
        // The hand computation (1ω 3 Ω, 2ω 1 mΩ, 3ω 2 mΩ) for the unscaled device, by HFE, in Ω.
        #expect(close(value("0deg", 1, "HFE")?.value, 3) && close(value("0deg", 2, "HFE")?.value, 1e-3) && close(value("0deg", 3, "HFE")?.value, 2e-3))
        #expect(value("0deg", 3, "HFE")?.unit == "Ω" && value("0deg", 3, "Hc")?.unit == "T" && value("0deg", 3, "WA")?.value != nil)
        // The same numbers the figures are drawn from.
        let (loaded, _) = try figures(e, request: Self.everything)
        for read in loaded.reads {
            let sweep = try #require(read.outcomes[3]?.sweep?.extraction)
            #expect(close(value(read.device ?? "", 3, "Hc")?.value, try #require(sweep.hcT)))
            #expect(close(value(read.device ?? "", 3, "WA")?.value, try #require(sweep.raheWAOhm)))
        }
        // A subset is a filter of the same numbers; a new file is needed; unknown words and a missing --out are refused.
        let hcOnly = folder.appending(path: "hc.csv")
        let subset = try base.cli(["extract", "--sample", e.s.uidA, "--only", "hc", "--out", hcOnly.path], library: e.root)
        let subsetSummary = try JSONDecoder().decode(ThreeOmegaExtractionTable.Summary.self, from: Data(try #require(subset.output).utf8))
        #expect(subsetSummary.rows == 6 && subsetSummary.methods == ["Hc"])
        let hcRows = try String(contentsOf: hcOnly, encoding: .utf8).split(separator: "\n").dropFirst().map { $0.components(separatedBy: ",") }
        #expect(hcRows.allSatisfy { $0[4] == "Hc" })
        #expect(throws: (any Error).self) { try base.cli(["extract", "--sample", e.s.uidA, "--out", table.path], library: e.root) }
        #expect(throws: (any Error).self) { try base.cli(["extract", "--sample", e.s.uidA, "--only", "alpha", "--out", folder.appending(path: "a.csv").path], library: e.root) }
        #expect(throws: (any Error).self) { try base.cli(["extract", "--sample", e.s.uidA], library: e.root) }
        #expect(throws: (any Error).self) { try base.cli(["extract", "--sample", e.s.uidA, "--out", e.root.appending(path: "t.csv").path], library: e.root) }
        #expect(try ThreeOmegaExtractionTable.parseMethods("wa,hfe") == [.hfe, .wa])
        #expect(try base.snapshot(e.root) == before)
        #expect(try e.service.listPlots(rootURL: e.root).isEmpty)
    }

    @Test("A long name is wrapped on the contact sheet and never wider than its tile")
    func contactSheetCaptionsFitTheirTile() {
        func width(_ text: String) -> CGFloat { CGFloat(text.count) * 5 }
        let limit = ThreeOmegaContactSheet.captionWidth
        let names = [
            "S1 3ω 30 K 0° 30°",
            "A very long sample name that has many words in it 3ω 30 K 0° 30° 60° 90°",
            String(repeating: "N", count: 200),
            "Short " + String(repeating: "x", count: 90) + " tail",
        ]
        for name in names {
            let lines = ThreeOmegaContactSheet.captionLines(name, measure: width)
            #expect(!lines.isEmpty && lines.count <= 2, "\(name): \(lines)")
            #expect(lines.allSatisfy { width($0) <= limit }, "\(name): \(lines)")
        }
        #expect(ThreeOmegaContactSheet.captionLines(names[0], measure: width) == [names[0]])
        let cut = ThreeOmegaContactSheet.captionLines(names[2], measure: width)
        #expect(cut.count == 2 && cut[1].hasSuffix("…"))
        // A page with such captions is still one PNG.
        let png = ThreeOmegaContactSheet.pages(names.map { .init(png: Data(), caption: $0) })
        #expect(png.count == 1 && png[0].starts(with: [0x89, 0x50, 0x4E, 0x47]))
        if let keep = ProcessInfo.processInfo.environment["SPINLAB_FIGURES_KEEP"].map({ URL(fileURLWithPath: $0, isDirectory: true) }),
           let sample = (try? FileManager.default.contentsOfDirectory(at: keep.appending(path: "mixed/figures"), includingPropertiesForKeys: nil))?.first(where: { $0.pathExtension == "png" }),
           let data = try? Data(contentsOf: sample) {
            let tiles = (names + names + names).map { ThreeOmegaContactSheet.Tile(png: data, caption: $0) }
            try? ThreeOmegaContactSheet.pages(tiles).first?.write(to: keep.appending(path: "contact-sheet-long-names.png"))
        }
    }

    @Test("The printed summary groups the inputs that were not used by reason, with counts")
    func unusedInputsAreGrouped() {
        var items: [C.InputItem] = []
        for i in 0..<40 { items.append(C.InputItem(datasetID: "d\(i)", sourceID: "s", sampleUID: "u", status: "excluded", reasons: ["not confirmed as a 3ω measurement"])) }
        for i in 0..<5 { items.append(C.InputItem(datasetID: "f\(i)", sourceID: "s", sampleUID: "u", status: "failed", reasons: ["2ω: unreadable"])) }
        items.append(C.InputItem(datasetID: "ok", sourceID: "s", sampleUID: "u", status: "analyzed", reasons: []))
        let groups = ThreeOmegaStandardFigureRun.unusedGroups(items)
        #expect(groups.shown.map(\.count) == [40, 5] && groups.more == 0)
        #expect(groups.shown[0].examples.count == 3 && groups.shown[0].reason == "not confirmed as a 3ω measurement")
    }

    @Test("A repeated sweep has the same number in every harmonic, also when one harmonic of the other sweep is missing")
    func repeatNumbersAcrossHarmonics() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let full = try base.add(e, device: "0deg", csv: T.csv())
        let partial = try (0..<3).map { try base.add(e, device: "0deg", csv: T.csv(harmonics: ["3", "3", "3"], instruments: ["10"], salt: 10 + $0)) }
        _ = try base.add(e, device: "30deg", csv: T.csv())
        let out = try figures(e).1
        let order = ([full] + partial).map(\.dataset).sorted()
        let number = try #require(order.firstIndex(of: full.dataset)) + 1
        for spec in out.figures {
            let label = try #require(spec.payload.series.first { $0.sourceRef == full.dataset }?.label)
            #expect(label == "0° #\(number)", "\(spec.figure.harmonic)ω")
        }
        let third = try #require(out.figures.first { $0.figure.harmonic == 3 })
        #expect(third.payload.series.map(\.colorShade) == [nil, 0.5, -0.4, 0.25, nil], "four sweeps of one device, four shades")
    }

    @Test("The fit lines of a repeated sweep have the sweep's shade")
    func fitLinesFollowTheShade() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        for salt in 1...2 { _ = try base.add(e, device: "0deg", csv: T.csv(salt: salt)) }
        _ = try base.add(e, device: "30deg", csv: T.csv())
        let out = try figures(e, request: S.Request(views: [.fit])).1
        let series = try #require(out.figures.first { $0.figure.harmonic == 3 }).payload.series
        #expect(series.first { $0.label == "0° #2 HFE" }?.colorShade == 0.5 && series.first { $0.label == "0° #1 HFE" }?.colorShade == nil)
    }

    /// Devices that differ from each other, with a background and an offset to remove, several Samples with different angles
    /// and temperatures, for looking at the figures. Set SPINLAB_FIGURES_KEEP to a folder to keep what is drawn.
    @Test("A mixed batch of Samples is drawn in one run with a contact sheet and a short summary")
    func mixedBatch() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        // Sample A: 0/30/60 at 30 and 70 K, repeats at 0°.
        for t in ["30", "70"] {
            let k = t == "30" ? 1.0 : 0.6
            _ = try base.add(e, device: "0deg", csv: T.csv(salt: 1, temperature: t, scale: k, slope: 0.08, offset: 0.3, hcOe: 1500, noise: 0.01), temperature: t)
            _ = try base.add(e, device: "0deg", csv: T.csv(salt: 2, temperature: t, scale: 1.04 * k, slope: 0.08, offset: 0.3, hcOe: 1500, noise: 0.01), temperature: t)
            _ = try base.add(e, device: "30deg", csv: T.csv(salt: 3, temperature: t, scale: 0.6 * k, slope: -0.05, offset: -0.2, hcOe: 2500, noise: 0.01), temperature: t)
            _ = try base.add(e, device: "60deg", csv: T.csv(salt: 4, temperature: t, scale: -0.4 * k, slope: 0.02, offset: 0.1, hcOe: 3500, noise: 0.01), temperature: t)
        }
        // Sample B: 0/30 at 30, 50 and 70 K, small 3ω signals with different recorded offsets.
        for t in ["30", "50", "70"] {
            _ = try base.add(e, device: "0deg", csv: T.csv(salt: 5, temperature: t, scale: 0.01, offset: 40), temperature: t, sampleUID: e.s.uidB)
            _ = try base.add(e, device: "30deg", csv: T.csv(salt: 6, temperature: t, scale: 0.008, offset: -40), temperature: t, sampleUID: e.s.uidB)
        }
        let keep = ProcessInfo.processInfo.environment["SPINLAB_FIGURES_KEEP"].map { URL(fileURLWithPath: $0, isDirectory: true).appending(path: "mixed") }
        let folder = keep ?? tempFolder()
        defer { if keep == nil { try? FileManager.default.removeItem(at: folder) } }
        try? FileManager.default.removeItem(at: folder)
        let request = S.Request(views: [.processed, .raw])
        let report = try ThreeOmegaStandardFigureRun.run(
            selection: .init(sampleUIDs: [e.s.uidA, e.s.uidB]), request: request, rootURL: e.root, service: e.service, outputFolder: folder
        )
        #expect(report.state == "done")
        // A: 2 temperatures x 3 harmonics; B: 3 temperatures x 3 harmonics; each in processed and raw.
        #expect(report.coverage.filter { $0.state == "drawn" }.count == 15 + 0 && report.figures.count == 30)
        #expect(report.contactSheets == ["contact-sheet.png"])
        // A screening reads the 1ω check of each device pair here, before anything is saved (#1018).
        for figure in report.figures where figure.kind == "loopOverlay" {
            let values = try JSONDecoder().decode(ThreeOmegaStandardFigureContract.FigureData.self, from: Data(contentsOf: folder.appending(path: figure.data)))
            #expect((values.harmonicReport != nil) == (figure.view == "processed"), "\(figure.id)")
            if figure.view == "processed", figure.harmonic == 1 { #expect(values.harmonicReport?.screening == .current) }
        }
        let summary = try ThreeOmegaStandardFigureRun.encodeSummary(ThreeOmegaStandardFigureRun.summary(report, folder: folder))
        #expect(summary.utf8.count < 4000, "the printed answer stays short: \(summary.utf8.count) bytes")
        for figure in report.figures {
            let data = try Data(contentsOf: folder.appending(path: figure.image))
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(properties[kCGImagePropertyPixelWidth] as? Int == figure.width && properties[kCGImagePropertyPixelHeight] as? Int == figure.height)
        }
        if keep != nil {
            // A third Sample with one angle only, and one without 0°, for the pictures of those cases.
            _ = try base.add(e, device: "0deg", csv: T.csv(salt: 7), temperature: "30", sampleUID: e.s.uidB)
        }
    }

    @Test("A Sample without 0° still has its devices compared; a Sample with 0° only is listed; the offset option is drawn")
    func specialCases() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        for t in ["30", "70"] {
            _ = try base.add(e, device: "30deg", csv: T.csv(salt: 1, temperature: t, scale: 0.7, slope: 0.05, offset: 0.2), temperature: t)
            _ = try base.add(e, device: "60deg", csv: T.csv(salt: 2, temperature: t, scale: -0.5, slope: 0.02, offset: -0.1, hcOe: 3000), temperature: t)
            _ = try base.add(e, device: "90deg", csv: T.csv(salt: 3, temperature: t, scale: 0.3, hcOe: 4000), temperature: t)
        }
        _ = try base.add(e, device: "0deg", csv: T.csv(salt: 4), temperature: "30", sampleUID: e.s.uidB)
        let keep = ProcessInfo.processInfo.environment["SPINLAB_FIGURES_KEEP"].map { URL(fileURLWithPath: $0, isDirectory: true).appending(path: "special") }
        let folder = keep ?? tempFolder()
        defer { if keep == nil { try? FileManager.default.removeItem(at: folder) } }
        try? FileManager.default.removeItem(at: folder)
        let report = try ThreeOmegaStandardFigureRun.run(
            selection: .init(sampleUIDs: [e.s.uidA, e.s.uidB]), request: S.Request(offsetGapFraction: 0.15),
            rootURL: e.root, service: e.service, outputFolder: folder
        )
        let own = report.coverage.filter { $0.sampleUID == e.s.uidA }, alone = report.coverage.filter { $0.sampleUID == e.s.uidB }
        #expect(own.count == 6 && own.allSatisfy { $0.state == "drawn" && $0.devices == ["30deg", "60deg", "90deg"] })
        #expect(alone.count == 3 && alone.allSatisfy { $0.state == "notComparable" && $0.reason.contains("only one device") })
        #expect(report.state == "done" && report.figures.count == 6)
        let summary = ThreeOmegaStandardFigureRun.summary(report, folder: folder)
        #expect(summary.notDrawn.count == 1 && summary.notDrawn[0].state == "notComparable" && summary.notDrawn[0].count == 3)
    }

    @Test("A Sample measured at one angle only is not dropped: every row says why nothing is compared")
    func onlyOneDeviceIsAccountedFor() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "0deg", csv: T.csv(salt: 1, temperature: "60"), temperature: "60")
        let (_, out) = try figures(e)
        expectReconciled(out, temperatures: [30, 60], sample: e.s.uidA)
        for row in out.coverage {
            #expect(row.state == "notComparable" && row.devices == ["0deg"] && row.figures.isEmpty, "\(row)")
            #expect(row.reason.contains("only one device (0deg)") && row.reason.contains("nothing to compare it with"), "\(row.reason)")
        }
        #expect(out.figures.isEmpty)
    }

    @Test("The offset option moves loops apart through the shared planner; the stored curve values stay as recorded")
    func offsetOption() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "30deg", csv: T.csv(scale: 0.8))
        let (_, overlaid) = try figures(e)
        let (_, offset) = try figures(e, request: S.Request(offsetGapFraction: 0.15))
        let plain = try #require(overlaid.figures.first { $0.figure.harmonic == 3 }), moved = try #require(offset.figures.first { $0.figure.harmonic == 3 })
        let low = { (s: WorkbenchPlotSeries) in s.y.filter(\.isFinite).min() ?? 0 }
        let high = { (s: WorkbenchPlotSeries) in s.y.filter(\.isFinite).max() ?? 0 }
        // Overlaid, the two loops share their range; offset, one sits above the other.
        #expect(plain.payload.series.map(low).max()! < plain.payload.series.map(high).min()!)
        let ordered = moved.payload.series.sorted { low($0) < low($1) }
        #expect(high(ordered[0]) <= low(ordered[1]) + 1e-12, "the offset loops do not overlap")
        #expect(moved.data.curves == plain.data.curves && moved.data.notes.contains { $0.contains("shifted vertically") })
        // The axis still shows numbers, so the caption says the loops are shifted; the overlaid figure says nothing of the kind.
        #expect(moved.figure.caption.contains("shifted vertically") && !plain.figure.caption.contains("shifted vertically"))
    }

    @Test("Drawing, layout and grouping code uses no extraction; loops are drawn without one")
    func drawingIsIndependentOfExtractions() throws {
        let logic = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic")
        let forbidden = ["hfeLines", "HighFieldLines", "highFieldLines", "raheHFE", "raheWAOhm", "hcT", ".extraction", "ThreeOmegaFitUseCase", "v3omegaFit", "rahe1omega", "hc1omega", "hc3omega", "fitHc"]
        for name in ["ThreeOmegaLoopDrawing.swift", "ThreeOmegaStandardFigureSet+Layout.swift", "ThreeOmegaStandardFigureSet+Coverage.swift", "ThreeOmegaContactSheet.swift"] {
            let text = try String(contentsOf: logic.appending(path: name), encoding: .utf8)
            // Comments may name them; code may not.
            let code = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            for word in forbidden {
                #expect(!code.contains(word), "\(name) uses \(word)")
            }
        }
    }

    @Test("A raw overlay whose devices have different offsets is shifted per device and says so; the curve values stay as recorded")
    func rawOverlayWithOffsetsIsShiftedAndLabelled() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv(offset: 40))
        _ = try base.add(e, device: "30deg", csv: T.csv(scale: 0.7, offset: -40))
        let (loaded, out) = try figures(e, request: S.Request(views: S.View.allCases))
        func figure(_ view: String, harmonic: Int = 3) throws -> S.Spec {
            try #require(out.figures.first { $0.figure.kind == "loopOverlay" && $0.figure.view == view && $0.figure.harmonic == harmonic })
        }
        let raw = try figure("raw")
        let recorded: [(String, [Double])] = loaded.reads.compactMap { read in read.outcomes[3]?.sweep.map { (read.device ?? "", $0.raw) } }
        let shifts = S.rawShifts(loaded.reads.compactMap { $0.outcomes[3]?.sweep })
        #expect(Set(shifts.keys) == ["0deg", "30deg"], "\(shifts)")
        let zeroShift = try #require(shifts["0deg"])
        // The shift is said in the unit of the vertical axis, in the caption; the legend holds the device name only.
        let axisUnit = raw.figure.unit
        let said = S.shiftText(zeroShift, unit: axisUnit, quantity: .resistance3omega)
        #expect(raw.figure.caption.contains("shifted by") && raw.figure.caption.contains(said) && said.hasSuffix(axisUnit))
        #expect(!raw.figure.caption.contains(" Ω") || axisUnit == "Ω", "the caption names a shift in Ω while the axis is in \(axisUnit)")
        #expect(raw.payload.series.map(\.label).sorted() == ["0°", "30°"], "\(raw.payload.series.map(\.label))")
        #expect(raw.data.notes.contains { $0.contains("shifted by") && $0.contains("as recorded") })
        // The drawn loops of each device are centred on zero; the stored curves are exactly what was recorded.
        for (device, values) in recorded {
            let drawn = raw.payload.series.filter { $0.label.hasPrefix(S.deviceLabel(device)) }.flatMap(\.y).filter(\.isFinite)
            #expect(abs((drawn.min() ?? 1) + (drawn.max() ?? -1)) < 1e-9 * max(1, abs(values.max() ?? 1)) * 1e3, "\(device) is not centred")
            let stored = raw.data.curves.filter { $0.device == device && $0.role == "sweep" }.flatMap(\.y)
            #expect(stored.min() == values.min() && stored.max() == values.max(), "\(device): stored values differ from the recorded ones")
        }
        // Processed and fit views are never shifted.
        let processed = try figure("processed")
        #expect(!processed.figure.caption.contains("shifted") && !processed.data.notes.contains { $0.contains("shifted") })
    }

    @Test("A raw overlay without the problem is unchanged: no shift in the picture, the caption or the notes")
    func rawOverlayWithoutOffsetsIsUnchanged() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv(offset: 0.3))
        _ = try base.add(e, device: "30deg", csv: T.csv(scale: 0.6, offset: -0.2))
        let (loaded, out) = try figures(e, request: S.Request(views: S.View.allCases))
        let plain = S.rawShifts(loaded.reads.compactMap { $0.outcomes[3]?.sweep })
        #expect(plain.isEmpty)
        for spec in out.figures.filter({ $0.figure.kind == "loopOverlay" }) {
            #expect(!spec.figure.caption.contains("shifted") && !spec.data.notes.contains { $0.contains("shifted") })
        }
        // A device much smaller than the other is not an offset problem either.
        var sweeps = loaded.reads.compactMap { $0.outcomes[3]?.sweep }
        sweeps[0].raw = [0, 10]
        sweeps[1].raw = [4, 5]
        #expect(S.rawShifts(sweeps).isEmpty, "the smaller loop sits inside the larger one: nothing to shift")
        sweeps[1].raw = [400, 401]
        #expect(S.rawShifts(sweeps).count == 2, "far apart and both small against the plot: shifted")
    }
}
