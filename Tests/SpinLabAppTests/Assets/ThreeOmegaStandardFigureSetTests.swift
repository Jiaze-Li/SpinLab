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

    func figures(_ e: P2a.Env, views: [S.View] = S.View.allCases) throws -> (loaded: ThreeOmegaStandardFigureRun.Loaded, out: S.Output) {
        let loaded = try ThreeOmegaStandardFigureRun.load(selection: .init(sampleUIDs: [e.s.uidA]), rootURL: e.root, service: e.service)
        return (loaded, S.build(samples: loaded.samples, reads: loaded.reads, views: views))
    }

    func tempFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "spinlab-figures-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    func row(_ out: S.Output, t: Double? = 30, h: Int, device: String?) throws -> C.CoverageRow {
        try #require(out.coverage.first { r in
            r.harmonic == h && r.device == device && (t == nil ? r.temperatureK == nil : abs((r.temperatureK ?? -999) - (t ?? 0)) < 0.2)
        }, "no row \(h)ω \(device ?? "nil") at \(String(describing: t)): \(out.coverage)")
    }

    /// Every Sample × temperature × harmonic × device other than 0° has exactly one row.
    func expectReconciled(_ out: S.Output, temperatures: [Double], devices: [String], sample: String) {
        var expected = Set<String>()
        for t in temperatures { for h in S.standardHarmonics { for d in devices { expected.insert("\(sample)|\(Int(t))|\(h)|\(d)") } } }
        let rows = out.coverage.filter { $0.temperatureK != nil }.map { "\($0.sampleUID)|\(Int(($0.temperatureK ?? 0).rounded()))|\($0.harmonic)|\($0.device ?? "")" }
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

    @Test("Hand-computed set: 0° against 30° and a 3ω-only 60°, raw, processed and fit, repeats counted, nothing missing from the coverage")
    func handComputedSet() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try base.add(e, device: "0deg", csv: T.csv())
        let repeated = try base.add(e, device: "0deg", csv: T.csv(salt: 1))
        let b = try base.add(e, device: "30deg", csv: T.csv())
        _ = try base.add(e, device: "60deg", csv: T.csv(harmonics: ["3", "3", "3"], instruments: ["10"]))
        let before = try base.snapshot(e.root)
        let (loaded, out) = try figures(e)
        #expect(loaded.inputs.analyzed == 4 && loaded.inputs.failed == 0)
        expectReconciled(out, temperatures: [30], devices: ["30deg", "60deg"], sample: e.s.uidA)

        for h in 1...3 {
            let r = try row(out, h: h, device: "30deg")
            #expect(r.state == "drawn" && r.figures.count == 3 && r.referenceDevice == "0deg", "\(r)")
        }
        #expect(try row(out, h: 3, device: "60deg").state == "drawn")
        #expect(try row(out, h: 1, device: "60deg").state == "missingHarmonic")
        #expect(try row(out, h: 2, device: "60deg").state == "missingHarmonic")

        let loops = out.figures.filter { $0.figure.kind == "loopOverlay" }
        #expect(loops.count == 12 && Set(loops.map(\.figure.view)) == ["raw", "processed", "fit"])
        let third = try #require(loops.first { $0.figure.harmonic == 3 && $0.figure.device == "30deg" && $0.figure.view == "fit" })
        #expect(third.figure.repeats == 2 && Set(third.figure.datasets.map(\.id)) == [a.dataset, repeated.dataset, b.dataset])
        #expect(third.figure.caption.contains("0°: 2 sweeps") && third.figure.caption.contains("30°: 1 sweep"))
        #expect(third.figure.unit == "Ω" && third.figure.conditions.method == "HFE" && third.figure.temperatureK.map { abs($0 - 30) < 0.02 } == true)
        // Both field directions of every sweep, the repeated one included, and its lines.
        let labels = third.payload.series.map(\.label)
        #expect(labels.contains("0° #1 up") && labels.contains("0° #2 down") && labels.contains("30° up") && labels.contains("30° down"))
        #expect(labels.contains("0° #2 HFE") && labels.contains("30° HFE"))
        #expect(third.payload.legendDimension != nil)
        // Repeats keep the device colour and differ in width, in the curve and in the legend; a single sweep keeps the plain width.
        let first = try #require(third.payload.series.first { $0.label == "0° #1 up" })
        let second = try #require(third.payload.series.first { $0.label == "0° #2 up" })
        let single = try #require(third.payload.series.first { $0.label == "30° up" })
        #expect(first.colorSlot == second.colorSlot && first.lineWidth > second.lineWidth && single.lineWidth == 2.0)

        // 0° is always the first colour, in every figure of every view; the field axis is shared by a Sample's figures.
        for spec in out.figures where spec.figure.kind == "loopOverlay" {
            for s in spec.payload.series { #expect(s.label.hasPrefix("0°") ? s.colorSlot == 0 : s.colorSlot != 0 && s.colorSlot != nil, "\(s.label)") }
        }
        #expect(Set(loops.map { "\($0.fieldRange.lowerBound)|\($0.fieldRange.upperBound)" }).count == 1)
        #expect(third.payload.axisMapping.xField.contains("μ₀H") && third.payload.axisMapping.yField.contains("Ω") && third.payload.axisMapping.yField.contains("3ω"))

        // Values: the hand computation, in the figure's own record.
        for spec in loops where spec.figure.view == "fit" {
            let expected = spec.figure.harmonic == 1 ? 3 : spec.figure.harmonic == 2 ? 1e-3 : 2e-3
            #expect(spec.data.sweeps.allSatisfy { close($0.raheHFEOhm, expected) }, "\(spec.figure.harmonic)ω \(spec.data.sweeps)")
            #expect(spec.data.curves.contains { $0.role == "hfe" })
        }
        // R_AHE and Hc against temperature: one figure per Sample and harmonic; all sweeps are points.
        let rahe = out.figures.filter { $0.figure.kind == "raheVsT" }
        #expect(rahe.count == 3 && rahe.allSatisfy { $0.figure.view == "fit" && $0.figure.conditions.method == "HFE" })
        let rahe3 = try #require(rahe.first { $0.figure.harmonic == 3 })
        #expect(rahe3.data.curves.filter { $0.role == "point" }.count == 4 && rahe3.figure.repeats == 2)
        #expect(rahe3.data.curves.filter { $0.role == "point" }.allSatisfy { close($0.y.first, 2e-3) })
        #expect(rahe3.payload.series.first { $0.label == "0deg" || $0.label == "0°" }?.colorSlot == 0)
        // A device with repeats is only points (no line joins two sweeps at one temperature); a device without keeps its trend line.
        #expect(rahe3.payload.series.first { $0.label.hasPrefix("0") }?.renderMode == .scatter)
        #expect(rahe3.payload.series.first { $0.label.hasPrefix("30") }?.renderMode == .lineAndScatter)
        #expect(out.figures.contains { $0.figure.kind == "hcVsT" })
        #expect(try base.snapshot(e.root) == before)
    }

    @Test("The values of a figure are the values analyze run reports for the same Datasets")
    func agreesWithAnalyzeRun() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "30deg", csv: T.csv())
        _ = try base.add(e, device: "60deg", csv: T.csv(harmonics: ["3", "3", "3"], instruments: ["10"]))
        let (_, out) = try figures(e)
        let report = try base.analyze(e, samples: [e.s.uidA])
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
        let sweeps = S.sweeps(reading: reading, result: result, revision: 1)
        let third = try #require(sweeps[3]), first = try #require(sweeps[1])
        let lines = try #require(third.lines)
        let value = 0.5 * (lines.positiveIntercept - lines.negativeIntercept)
        #expect(close(value, try #require(result.v3omegaFit) / reading.signals.iRms))
        #expect(close(third.raheHFEOhm, value))
        for (p, q) in zip(third.processed, result.r3omega) { #expect(abs(p - q) <= 1e-9 * max(abs(q), 1e-9)) }
        let firstLines = try #require(first.lines)
        #expect(close(0.5 * (firstLines.positiveIntercept - firstLines.negativeIntercept), try #require(result.rahe1omega)))
        #expect(third.raw.count == third.field.count && third.raw != third.processed)
    }

    @Test("No 0° device: every other device is missingReference and nothing stands in; two devices at 0° are ambiguous")
    func referenceIsNeverGuessed() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "30deg", csv: T.csv())
        _ = try base.add(e, device: "60deg", csv: T.csv())
        let (_, none) = try figures(e)
        expectReconciled(none, temperatures: [30], devices: ["30deg", "60deg"], sample: e.s.uidA)
        #expect(none.coverage.allSatisfy { $0.state == "missingReference" && $0.referenceDevice == nil && $0.figures.isEmpty })
        #expect(none.figures.allSatisfy { $0.figure.kind != "loopOverlay" })

        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "0deg#2", csv: T.csv(salt: 5))
        let (_, two) = try figures(e)
        expectReconciled(two, temperatures: [30], devices: ["30deg", "60deg"], sample: e.s.uidA)
        #expect(two.coverage.allSatisfy { $0.state == "ambiguous" && $0.reason.contains("none is picked") })
        #expect(two.figures.allSatisfy { $0.figure.kind != "loopOverlay" })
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
        expectReconciled(out, temperatures: [30], devices: ["30deg", "60deg"], sample: e.s.uidA)
        #expect(try row(out, h: 3, device: "30deg").state == "ambiguous")
        #expect(try row(out, h: 3, device: "30deg").reason.contains(ambiguous.dataset))
        #expect(try row(out, h: 3, device: "30deg").reason.contains("two lock-ins record 3ω"))
        #expect(try row(out, h: 1, device: "30deg").state == "ambiguous")
        #expect(try row(out, h: 2, device: "30deg").state == "missingHarmonic")
        for h in 1...3 {
            let r = try row(out, h: h, device: "60deg")
            #expect(r.state == "readFailure" && r.reason.contains(broken.dataset) && r.figures.isEmpty, "\(r)")
        }
        #expect(out.figures.allSatisfy { $0.figure.kind != "loopOverlay" })
    }

    @Test("A sweep with no high-field fit keeps its raw and processed figures and has no fit figure; WA does not stand in")
    func fitFailure() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let coarse = [10000.0, 5000, 0, -5000, -10000, -5000, 0, 5000, 10000]
        _ = try base.add(e, device: "0deg", csv: R.csv(coarse, temperature: "30"))
        _ = try base.add(e, device: "30deg", csv: R.csv(coarse, temperature: "30"))
        let (_, out) = try figures(e)
        let r = try row(out, h: 3, device: "30deg")
        #expect(r.state == "fitFailure" && r.figures.count == 2 && r.reason.contains("window average does not stand in"), "\(r)")
        let views = out.figures.filter { r.figures.contains($0.figure.id) }.map(\.figure.view)
        #expect(Set(views) == ["raw", "processed"])
        #expect(out.figures.filter { $0.figure.kind == "raheVsT" }.allSatisfy { $0.data.sweeps.allSatisfy { $0.raheHFEOhm == nil } || $0.data.curves.isEmpty })
        // Asking for no fit view does not make this a failure.
        let (_, rawOnly) = try figures(e, views: [.raw])
        #expect(try row(rawOnly, h: 3, device: "30deg").state == "drawn")
    }

    @Test("Another current or temperature is notComparable, with its reason; a temperature without a 0° is missingReference")
    func conditions() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "30deg", csv: T.csv(salt: 1, current: 4.0))
        _ = try base.add(e, device: "0deg", csv: T.csv(salt: 2, temperature: "60"), temperature: "60")
        _ = try base.add(e, device: "30deg", csv: T.csv(salt: 3, temperature: "90"), temperature: "90")
        let (_, out) = try figures(e)
        expectReconciled(out, temperatures: [30, 60, 90], devices: ["30deg"], sample: e.s.uidA)
        for h in 1...3 {
            let current = try row(out, t: 30, h: h, device: "30deg")
            #expect(current.state == "notComparable" && current.reason.contains("excitation current"), "\(current)")
            let missing = try row(out, t: 60, h: h, device: "30deg")
            #expect(missing.state == "notComparable" && missing.reason.contains("was not measured at this temperature"), "\(missing)")
            let reference = try row(out, t: 90, h: h, device: "30deg")
            #expect(reference.state == "missingReference" && reference.reason.contains("0° device"), "\(reference)")
        }
        #expect(out.figures.allSatisfy { $0.figure.kind != "loopOverlay" })
    }

    @Test("Hc is compared across devices through the same Sample comparison as R_AHE")
    func coerciveFieldComparison() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try base.add(e, device: "0deg", csv: T.csv())
        let b = try base.add(e, device: "30deg", csv: T.csv())
        let results = try [a, b].map { d -> ThreeOmegaFieldSweepResult in
            let resolved = try e.service.resolveMeasurementInput(datasetID: d.dataset, expectedSampleUID: e.s.uidA, rootURL: e.root)
            return S.sweeps(reading: try ThreeOmegaStandardReader().read(resolved, harmonic: 3), result: try R.v2Result(resolved).0, revision: 1)[3]!.result
        }
        let hc = ThreeOmegaPlotComputation.comparison(.hcNomega, sweeps: results)
        let hc1 = ThreeOmegaPlotComputation.comparison(.hc1omega, sweeps: results)
        #expect(hc.signalHarmonic == 3 && hc1.signalHarmonic == 1)
        #expect(hc.comparableGroups.count == 1 && hc.comparableGroups[0].points.count == 2)
        #expect(hc.comparableGroups[0].points.allSatisfy { $0.value == results[0].hc3omega && $0.actualMethod == nil })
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
        let (loaded, out) = try figures(e)
        var hc: [Int: Double] = [:]
        for read in loaded.reads {
            for h in [2, 3] {
                let sweep = try #require(read.outcome(h).sweep)
                // Independent of the sweep's own number: the fit's Hc routine on this harmonic's processed loop.
                let direct = try #require(ThreeOmegaFitUseCase.fitHc(H: sweep.field, R: sweep.processed))
                #expect(close(sweep.hcT, direct), "\(h)ω \(String(describing: sweep.hcT)) vs \(direct)")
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

    @Test("analyze figures writes only its folder, reports image count and bytes, and refuses a used folder or the Library")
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
        #expect(summary.state == "done" && report.state == "done" && summary.figures == report.figures.count && summary.figures > 0)
        #expect(summary.budget.actual.images == report.figures.count && summary.budget.actual.imageBytes > 0)
        #expect(summary.budget.projected.loopFigures == 360 * 3 && summary.budget.projected.images == 360 * 3 + 120 && summary.budget.projected.bytes > 0)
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
        let parsed = try ThreeOmegaStandardFigureRun.parseViews("fit,raw")
        #expect(parsed == [.raw, .fit])
        #expect(try base.snapshot(e.root) == before)
    }

    /// Devices that differ from each other, with a background and an offset to remove, for looking at the figures.
    /// Set SPINLAB_FIGURES_KEEP to a folder to keep what is drawn.
    @Test("Distinct devices, repeated sweeps and a background are drawn in every view")
    func distinctDevicesAreDrawn() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv(scale: 1, slope: 0.08, offset: 0.3))
        _ = try base.add(e, device: "0deg", csv: T.csv(salt: 1, scale: 1.04, slope: 0.08, offset: 0.3))
        _ = try base.add(e, device: "30deg", csv: T.csv(scale: 0.6, slope: -0.05, offset: -0.2))
        _ = try base.add(e, device: "60deg", csv: T.csv(scale: -0.4, slope: 0.02, offset: 0.1))
        _ = try base.add(e, device: "0deg", csv: T.csv(salt: 2, temperature: "60", scale: 0.8, slope: 0.08, offset: 0.2), temperature: "60")
        _ = try base.add(e, device: "30deg", csv: T.csv(salt: 3, temperature: "60", scale: 0.5, slope: -0.05, offset: -0.1), temperature: "60")
        let folder = ProcessInfo.processInfo.environment["SPINLAB_FIGURES_KEEP"].map { URL(fileURLWithPath: $0, isDirectory: true).appending(path: "distinct-\(UUID().uuidString.prefix(6))") } ?? tempFolder()
        defer { if ProcessInfo.processInfo.environment["SPINLAB_FIGURES_KEEP"] == nil { try? FileManager.default.removeItem(at: folder) } }
        let report = try ThreeOmegaStandardFigureRun.run(selection: .init(sampleUIDs: [e.s.uidA]), views: S.View.allCases, rootURL: e.root, service: e.service, outputFolder: folder)
        #expect(report.state == "done")
        // 2 temperatures x 3 harmonics x 2 devices; 60° exists at 30 K only.
        expectReconciled(S.Output(figures: [], coverage: report.coverage, notes: []), temperatures: [30, 60], devices: ["30deg", "60deg"], sample: e.s.uidA)
        #expect(report.coverage.filter { $0.state == "drawn" }.count == 9 && report.coverage.filter { $0.state == "notComparable" }.count == 3)
        // Every image is a palette (indexed) PNG of the declared size, and small.
        for figure in report.figures {
            let data = try Data(contentsOf: folder.appending(path: figure.image))
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(properties[kCGImagePropertyPixelWidth] as? Int == figure.width && properties[kCGImagePropertyPixelHeight] as? Int == figure.height)
            #expect(properties[kCGImagePropertyColorModel] as? String == (kCGImagePropertyColorModelRGB as String) || properties[kCGImagePropertyDepth] as? Int == 8)
            #expect(data.count < 60_000, "\(figure.image) is \(data.count) bytes")
        }
    }

    @Test("A Sample measured only at 0° is not dropped: its loops are drawn alone and every row says why nothing is compared")
    func onlyTheReferenceDeviceIsAccountedFor() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv())
        _ = try base.add(e, device: "0deg", csv: T.csv(salt: 1, temperature: "60"), temperature: "60")
        let (_, out) = try figures(e)
        expectReconciled(out, temperatures: [30, 60], devices: ["0deg"], sample: e.s.uidA)
        for row in out.coverage {
            #expect(row.state == "notComparable" && row.device == "0deg" && row.referenceDevice == "0deg", "\(row)")
            #expect(row.reason.contains("only the 0° device") && row.reason.contains("nothing to compare it with"), "\(row.reason)")
            #expect(row.figures.count >= 2, "\(row)")
        }
        let loops = out.figures.filter { $0.figure.kind == "loopOverlay" }
        #expect(loops.count >= 2 * 3 * 2, "raw and processed at least, per harmonic and temperature: \(loops.count)")
        #expect(loops.allSatisfy { $0.figure.device == $0.figure.referenceDevice && $0.figure.caption.contains("0° alone") && !$0.figure.caption.contains(": 0 sweeps") })
        #expect(loops.allSatisfy { $0.data.sweeps.count == 1 && $0.data.curves.allSatisfy { $0.device == "0deg" } })
    }

    @Test("A raw overlay whose devices have different offsets is shifted per device and says so; the curve values stay as recorded")
    func rawOverlayWithOffsetsIsShiftedAndLabelled() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try base.add(e, device: "0deg", csv: T.csv(offset: 40))
        _ = try base.add(e, device: "30deg", csv: T.csv(scale: 0.7, offset: -40))
        let (loaded, out) = try figures(e)
        func figure(_ view: String, harmonic: Int = 3) throws -> S.Spec {
            try #require(out.figures.first { $0.figure.kind == "loopOverlay" && $0.figure.view == view && $0.figure.harmonic == harmonic })
        }
        let raw = try figure("raw")
        let recorded: [(String, [Double])] = loaded.reads.compactMap { read in read.outcomes[3]?.sweep.map { (read.device ?? "", $0.raw) } }
        let shifts = S.rawShifts(loaded.reads.compactMap { $0.outcomes[3]?.sweep })
        #expect(Set(shifts.keys) == ["0deg", "30deg"], "\(shifts)")
        let zeroShift = try #require(shifts["0deg"])
        #expect(raw.figure.caption.contains("shifted by") && raw.figure.caption.contains(S.shiftText(zeroShift)) && raw.figure.caption.contains("Ω"))
        #expect(raw.payload.series.contains { $0.label.contains("0°") && $0.label.contains("shifted by") })
        #expect(raw.data.notes.contains { $0.contains("shifted by") && $0.contains("as recorded") })
        // The drawn loops of each device are centred on zero; the stored curves are exactly what was recorded.
        for (device, values) in recorded {
            let drawn = raw.payload.series.filter { $0.label.hasPrefix(S.deviceLabel(device)) }.flatMap(\.y).filter(\.isFinite)
            #expect(abs((drawn.min() ?? 1) + (drawn.max() ?? -1)) < 1e-9 * max(1, abs(values.max() ?? 1)), "\(device) is not centred")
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
        let (loaded, out) = try figures(e)
        let plain = S.rawShifts(loaded.reads.compactMap { $0.outcomes[3]?.sweep })
        #expect(plain.isEmpty)
        for spec in out.figures.filter({ $0.figure.kind == "loopOverlay" }) {
            #expect(!spec.figure.caption.contains("shifted") && !spec.data.notes.contains { $0.contains("shifted") })
            #expect(spec.payload.series.allSatisfy { !$0.label.contains("shifted") })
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
