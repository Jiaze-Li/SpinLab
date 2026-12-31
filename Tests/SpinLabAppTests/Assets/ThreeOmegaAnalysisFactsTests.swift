import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// The read-only 3ω report states what was checked, what has no value and why, and under which conditions every compared
/// value was measured (#1013). Synthetic data only.
@Suite("3ω read-only analysis: stated facts", .rulesGlobalState)
struct ThreeOmegaAnalysisFactsTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias T = ThreeOmegaReadOnlyAnalysisTests
    typealias A = ThreeOmegaReadOnlyAnalysis
    typealias Compare = ThreeOmegaSampleComparison
    let t = ThreeOmegaReadOnlyAnalysisTests()

    /// `csv` with the named columns set by row, or left out.
    static func edit(_ csv: Data, set: [String: (Int) -> Double] = [:], without dropped: Set<String> = []) -> Data {
        let rows = String(decoding: csv, as: UTF8.self).components(separatedBy: "\r\n").filter { !$0.isEmpty }.map { $0.components(separatedBy: ",") }
        let out = rows.enumerated().map { index, row in
            zip(rows[0], row).filter { !dropped.contains($0.0) }
                .map { name, cell in index == 0 ? cell : set[name].map { R.g($0(index - 1)) } ?? cell }.joined(separator: ",")
        }
        return Data((out.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// A PPMS table of a type no mapping is enabled for, as IV and rotation files are stored: read faithfully, no meanings.
    private func addUnmapped(_ e: P2a.Env, type: String, salt: Int) throws -> (source: String, dataset: String) {
        let file = try WP1SourceIngestTests.writeFile(P2a.ppms(temperature: ["300", "200", "\(salt)"]), name: "SL1_\(type)_\(salt).dat")
        let source = try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(workflowID: type, workflowOrigin: .manual, conditions: R.conditions()), effectiveChannels: nil
            ), rootURL: e.root
        ).sourceID
        let result = try P2a.standardize(e, source, name: file.lastPathComponent)
        return (source, try #require(result.datasetIDs.first))
    }

    // MARK: Failures and other measurements

    @Test("A failed column lookup says why in words wherever its description is shown")
    func lookupErrorText() {
        let error: Error = SemanticColumnLookupError.unmappedDataset(datasetID: "d")
        #expect(error.localizedDescription == SemanticColumnLookupError.unmappedDataset(datasetID: "d").reason)
    }

    @Test("Another type of measurement is listed with its type and conditions and is no failure; a damaged file still is one")
    func otherMeasurements() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try t.add(e, device: "0deg", csv: T.csv())
        let iv = try addUnmapped(e, type: "IV", salt: 7)
        let report = try t.analyze(e, samples: [e.s.uidA])
        #expect(report.state == "done" && report.counts == .init(selected: 1, analyzed: 1, excluded: 0, failed: 0), "\(report.inputs)")
        #expect(report.comparisons.allSatisfy { $0.complete })
        let other = try #require(report.otherMeasurements.first)
        #expect(report.otherMeasurements.count == 1 && other.datasetID == iv.dataset && other.type == "IV")
        #expect(other.conditions["temperature"] == "10" && !other.reason.isEmpty && !other.reason.contains("error 0"))

        let named = try t.analyze(e, datasets: [iv.dataset])
        #expect(named.counts == .init(selected: 1, analyzed: 0, excluded: 1, failed: 0) && named.inputs[0].reasons.joined().contains("IV"))
        let drawn = try ThreeOmegaStandardFigureRun.load(selection: .init(datasetIDs: [iv.dataset]), rootURL: e.root, service: e.service)
        #expect(drawn.inputs.failed == 0 && drawn.inputs.excluded == 1)
        let options = try DatasetAnalysisOptionsRun.run(datasetIDs: [iv.dataset], sourceIDs: [], sampleUIDs: [], rootURL: e.root, service: e.service)
        // The archive name alone cannot make this temperature table an IV sweep.
        let item = try #require(options.datasets.first)
        #expect(item.workflowName == "IV" && item.problem == nil && options.state == "done")
        let option = try #require(item.analyses.first { $0.analysis == "IV" })
        #expect(option.state == .needsConfirmation && option.signals.isEmpty && !option.toConfirm.isEmpty)
        let listed = try A.list(rootURL: e.root, service: e.service)
        #expect(listed.otherByType == ["IV": .init(datasets: 1, sampleUIDs: [e.s.uidA])])

        let record = try #require(try e.service.listAssets(forSampleUID: e.s.uidA, rootURL: e.root).first { $0.id == iv.dataset })
        for stored in record.files { try Data("damaged".utf8).write(to: e.root.appending(path: record.storageRelPath + "/" + stored.name)) }
        #expect(try t.analyze(e, samples: [e.s.uidA]).counts.failed == 1)
    }

    @Test("A file named 3ω whose columns have no meaning is still a failure, with the reason in words")
    func unmappedThreeOmegaFails() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let unmapped = try addUnmapped(e, type: "IV", salt: 8)
        try DatasetAnalysisOptionsTests().rename(e, source: unmapped.source, to: "3w")
        let report = try t.analyze(e, samples: [e.s.uidA])
        #expect(report.counts.failed == 1 && report.inputs[0].reasons == [SemanticColumnLookupError.unmappedDataset(datasetID: "").reason])
    }

    // MARK: Phase

    @Test("The phase check says not checked, below or above the threshold, with the measured ratio")
    func phaseStates() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        // The 3ω X loop spans 8 μV: a Y swing of 2 μV is a quarter of it, one of 6 μV three quarters.
        func quadrature(_ volts: Double) -> [String: (Int) -> Double] { ["sr830_10_y_v": { $0 % 2 == 0 ? 0 : volts }] }
        let quiet = try t.add(e, device: "0deg", csv: Self.edit(T.csv(), set: quadrature(2e-6)))
        let loud = try t.add(e, device: "30deg", csv: Self.edit(T.csv(salt: 1), set: quadrature(6e-6)))
        let unrecorded = try t.add(e, device: "60deg", csv: Self.edit(T.csv(salt: 2), without: ["sr830_10_y_v"]))
        let report = try t.analyze(e, samples: [e.s.uidA])
        func sweep(_ id: String) throws -> A.Sweep { try #require(report.sweeps.first { $0.datasetID == id && $0.harmonic == 3 }) }

        let below = try sweep(quiet.dataset).phase
        #expect(below.state == .belowThreshold && below.component == "Y" && t.close(below.ratio, 0.25) && below.threshold == 0.5)
        let above = try sweep(loud.dataset)
        #expect(above.phase.state == .aboveThreshold && t.close(above.phase.ratio, 0.75))
        #expect(above.warnings.contains { $0.contains(ThreeOmegaStandardReader.phaseDiagnosticMark) })
        let none = try sweep(unrecorded.dataset)
        #expect(none.phase.state == .notChecked && none.phase.ratio == nil && none.phase.reason?.isEmpty == false)
        #expect(!none.warnings.contains { $0.contains(ThreeOmegaStandardReader.phaseDiagnosticMark) })
        #expect(none.controlPhase?.component == "Y" && none.controlPhase?.state == .belowThreshold)
        let point = try #require(report.comparisons.first { $0.harmonic == 3 && $0.extraction == "WA" }?.comparableGroups[0].points.first { $0.datasetID == loud.dataset })
        #expect(point.phaseState == .aboveThreshold && t.close(point.phaseRatio, 0.75))
    }

    // MARK: Missing values

    @Test("HFE, WA and Hc that do not exist are each named with the reason, in the sweep and in the comparison")
    func absences() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try t.add(e, device: "0deg", csv: T.csv(harmonics: ["3", "3", "3"], instruments: ["10"]))
        _ = try t.add(e, device: "30deg", csv: T.csv())
        let report = try t.analyze(e, samples: [e.s.uidA])
        let sweep = try #require(report.sweeps.first { $0.datasetID == a.dataset })
        #expect(Set(sweep.absences.map(\.quantity)) == ["1ω HFE", "1ω WA", "1ω Hc"] && sweep.absences.allSatisfy { $0.reason.contains("1ω") })
        #expect(sweep.unavailable == sweep.absences.map(\.quantity))
        let control = try #require(report.comparisons.first { $0.harmonic == 1 && $0.extraction == "WA" })
        #expect(control.missingFits.count == 1 && control.missingFits[0].contains(a.dataset))
    }

    private func sweep(
        _ device: String, _ t: Double = 70, value: Double, ref: String, current: Double = 1e-3, frequency: Double? = 317.3, wa: Double? = nil
    ) -> ThreeOmegaFieldSweepResult {
        ThreeOmegaFieldSweepResult(
            temperatureK: t, device: device, sourceFilePath: ref, hField: [-1, 0, 1], r1omega: [0, 0, 0], r3omega: [0, 0, 0],
            iRms: current, frequencyHz: frequency, rahe1omega: value, rahe1omegaWA: wa ?? value, hc1omega: nil, hc3omega: nil,
            v3omegaWindow: (wa ?? value) * current, v3omegaFit: value * current
        )
    }

    @Test("A window average that does not exist is reported like a missing HFE, and HFE does not stand in")
    func missingWindowAverage() {
        var failed = sweep("0deg", value: 1, ref: "a", wa: .nan)
        failed.raheAbsence = .init(wa3omega: "the field crosses zero fewer than twice")
        let result = Compare.compute(sweeps: [failed, sweep("30deg", value: 2, ref: "b")], quantity: .rahe3omega, method: .window)
        #expect(result.comparableGroups.isEmpty && result.missingFitItems.map(\.sourceRef) == ["a"])
        #expect(result.missingFitItems[0].reason.contains("crosses zero fewer than twice"))
        #expect(Compare.notes(result, view: .byTemperature).contains { $0.contains("WA") && $0.contains("0deg") })
    }

    // MARK: Frequency

    @Test("Sweeps without a recorded frequency are drawn together but never reported as confirmed comparable")
    func unknownFrequency() throws {
        let unknown = Compare.compute(
            sweeps: [sweep("0deg", value: 1, ref: "a", frequency: nil), sweep("30deg", value: 2, ref: "b", frequency: nil)], quantity: .rahe3omega, method: .highField
        )
        #expect(unknown.comparableGroups.count == 1 && !unknown.comparableGroups[0].isFrequencyConfirmed)
        #expect(Compare.notes(unknown, view: .byTemperature).contains { $0.contains("frequency is not recorded") })
        let known = Compare.compute(sweeps: [sweep("0deg", value: 1, ref: "a"), sweep("30deg", value: 2, ref: "b")], quantity: .rahe3omega, method: .highField)
        #expect(known.comparableGroups[0].isFrequencyConfirmed)
        #expect(!Compare.notes(known, view: .byTemperature).contains { $0.contains("not recorded") })

        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try t.add(e, device: "0deg", csv: Self.edit(T.csv(), set: ["6221_frequency_hz": { _ in .nan }]))
        _ = try t.add(e, device: "30deg", csv: Self.edit(T.csv(salt: 1), set: ["6221_frequency_hz": { _ in .nan }]))
        let report = try t.analyze(e, samples: [e.s.uidA])
        #expect(report.sweeps.count == 4 && report.sweeps.allSatisfy { $0.frequencyHz == nil })
        for comparison in report.comparisons {
            #expect(comparison.comparableGroups.isEmpty && comparison.frequencyUnconfirmedGroups.count == 1)
            #expect(comparison.noComparisonReason?.contains("frequency") == true)
            #expect(comparison.frequencyUnconfirmedGroups[0].points.count == 2)
        }
    }

    // MARK: Compared values

    @Test("Every compared point carries its Dataset revision, measured conditions, field range and warnings")
    func pointsCarryConditions() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let short = T.fields.map { $0 / 2 }
        let a = try t.add(e, device: "0deg", csv: T.csv())
        let b = try t.add(e, device: "30deg", csv: Self.edit(T.csv(current: 2.02, fields: short, hcOe2: 1000, hcOe: 1000), set: ["sr830_10_y_v": { $0 % 2 == 0 ? 0 : 6e-6 }]))
        let report = try t.analyze(e, samples: [e.s.uidA])
        let third = try #require(report.comparisons.first { $0.harmonic == 3 && $0.extraction == "HFE" })
        let group = try #require(third.comparableGroups.first)
        let pa = try #require(group.points.first { $0.datasetID == a.dataset }), pb = try #require(group.points.first { $0.datasetID == b.dataset })
        #expect(pa.datasetRevision == 1 && t.close(pa.currentRmsA, 2e-3) && t.close(pa.frequencyHz, 317.3))
        #expect(pa.fieldMinT == -1 && pa.fieldMaxT == 1 && pb.fieldMinT == -0.5 && pb.fieldMaxT == 0.5)
        #expect(t.close(pb.currentRmsA, 2.02e-3) && pa.halfLoops == 2)
        #expect(group.largestFieldMinT == 0.5 && group.largestFieldMaxT == 1)
        #expect(pb.warnings.contains { $0.contains("3ω") } && !pa.warnings.contains { $0.contains(ThreeOmegaStandardReader.phaseDiagnosticMark) })
        // A doubt about the 3ω phase says nothing about the 1ω control.
        let control = try #require(report.comparisons.first { $0.harmonic == 1 && $0.extraction == "HFE" })
        #expect(control.comparableGroups[0].points.allSatisfy { $0.phaseState == .belowThreshold && !$0.warnings.contains { $0.contains(ThreeOmegaStandardReader.phaseDiagnosticMark) } })
    }

    @Test("More than one loop in one Dataset is counted on the sweep and on the compared point")
    func severalLoops() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try R.dataset(e, csv: R.csv(R.fieldsOe(legs: 2)), conditions: R.conditions(device: "0deg", temperature: nil, current: nil))
        _ = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions(device: "30deg", temperature: nil, current: nil))
        let report = try t.analyze(e, samples: [e.s.uidA])
        #expect(report.sweeps.filter { $0.datasetID == a.identity.datasetID }.allSatisfy { $0.halfLoops == 4 })
        let points = report.comparisons.flatMap { $0.comparableGroups }.flatMap(\.points).filter { $0.datasetID == a.identity.datasetID }
        #expect(!points.isEmpty && points.allSatisfy { $0.halfLoops == 4 && $0.warnings.contains { $0.contains("half-loops") } })
    }

    @Test("Differences between devices use every repeat, state sign reversals and never average")
    func differences() throws {
        // 0°: 1.0 and 1.2; 30°: −2.0; 60°: 1.0. Relative is the difference over the larger magnitude of the pair.
        let result = Compare.compute(sweeps: [
            sweep("0deg", value: 1.0, ref: "a1"), sweep("0deg", value: 1.2, ref: "a2"),
            sweep("30deg", value: -2.0, ref: "b"), sweep("60deg", value: 1.0, ref: "c"),
        ], quantity: .rahe3omega, method: .highField)
        let found = try #require(result.comparableGroups.first).deviceDifferences
        #expect(found.map { "\($0.from)>\($0.to)" } == ["0deg>30deg", "0deg>60deg", "30deg>60deg"])
        func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-12 } ?? false }
        #expect(found[0].pairs == 2 && found[0].oppositeSignPairs == 2)
        #expect(near(found[0].lowest, -3.2) && near(found[0].highest, -3.0) && near(found[0].relativeLowest, -1.6) && near(found[0].relativeHighest, -1.5))
        #expect(found[1].oppositeSignPairs == 0 && near(found[1].lowest, -0.2) && near(found[1].highest, 0))
        #expect(found[2].pairs == 1 && near(found[2].lowest, 3) && near(found[2].relativeHighest, 1.5))
        let zero = Compare.compute(sweeps: [sweep("0deg", value: 0, ref: "a"), sweep("30deg", value: 0, ref: "b")], quantity: .rahe3omega, method: .highField)
        let none = try #require(zero.comparableGroups.first).deviceDifferences
        #expect(none.count == 1 && none[0].relativeLowest == nil)
    }

    @Test("The report gives differences, the range of repeats and HFE − WA")
    func reportedDifferences() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        _ = try t.add(e, device: "0deg", csv: T.csv())
        _ = try t.add(e, device: "0deg", csv: T.csv(salt: 1, scale: 1.1))
        _ = try t.add(e, device: "30deg", csv: T.csv(salt: 2, scale: -1))
        let report = try t.analyze(e, samples: [e.s.uidA])
        // 3ω HFE: 2 and 2.2 mΩ at 0°, −2 mΩ at 30°.
        let group = try #require(report.comparisons.first { $0.harmonic == 3 && $0.extraction == "HFE" }?.comparableGroups.first)
        let repeated = try #require(group.repeats.first)
        #expect(group.repeats.count == 1 && repeated.device == "0deg" && repeated.count == 2)
        #expect(t.close(repeated.lowestOhm, 2e-3) && t.close(repeated.highestOhm, 2.2e-3) && t.close(repeated.spreadOhm, 0.2e-3))
        let difference = try #require(group.differences.first)
        #expect(group.differences.count == 1 && difference.pairs == 2 && difference.oppositeSignPairs == 2)
        #expect(t.close(difference.lowestOhm, -4.2e-3) && t.close(difference.highestOhm, -4e-3))
        for sweep in report.sweeps {
            let method = try #require(sweep.hfeMinusWA)
            #expect(t.close(method.differenceOhm, (sweep.raheHFEOhm ?? .nan) - (sweep.raheWAOhm ?? .nan)) || abs(method.differenceOhm) < 1e-15)
            #expect(sweep.controlHFEMinusWA != nil && sweep.datasetRevision == 1)
        }
    }
}
