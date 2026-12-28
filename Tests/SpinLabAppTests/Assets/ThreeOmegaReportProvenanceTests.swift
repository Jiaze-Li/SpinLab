import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Synthetic checks of temperature provenance, paired controls and phase coverage in the public report.
@Suite("3ω report provenance", .rulesGlobalState)
struct ThreeOmegaReportProvenanceTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias T = ThreeOmegaReadOnlyAnalysisTests
    typealias Facts = ThreeOmegaAnalysisFactsTests
    let t = T()

    private func json<Value: Encodable>(_ value: Value) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("Two devices with one setpoint retain their separate thermometer readings")
    func temperatures() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        for (device, kelvin) in [("0deg", 69.8), ("30deg", 70.6)] {
            let csv = Facts.edit(T.csv(temperature: "70"), set: ["temperature_k": { _ in kelvin }])
            _ = try t.add(e, device: device, csv: csv, temperature: "70")
        }
        let report = try t.analyze(e, samples: [e.s.uidA])
        let group = try #require(report.comparisons.first { $0.harmonic == 3 && $0.extraction == "WA" }?.comparableGroups.first)
        #expect(group.points.count == 2)
        for point in group.points {
            #expect(t.close(point.temperatureK, 70))
            let facts = try #require(try json(point)["temperatureEvidence"] as? [String: Any])
            #expect(facts["source"] as? String == "setpoint")
            let measured = try #require(facts["measured"] as? [String: Any])
            let expected = point.deviceAngleDeg == 0 ? 69.8 : 70.6
            for field in ["meanK", "minK", "maxK"] {
                #expect(t.close(measured[field] as? Double, expected))
            }
            #expect(measured["points"] as? Int == T.fields.count)
        }
    }

    @Test("Only an actual thermometer column supplies measured temperature")
    func singleTemperatureColumn() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let input = try R.dataset(e, csv: T.csv(), conditions: R.conditions(temperature: nil, current: nil))
        guard case let .standardized(table) = input.table else {
            Issue.record("Expected a mapped measurement table")
            return
        }
        for origin in [SignalValueOrigin.measured, .setpoint] {
            let selected = table.columns.filter {
                $0.semantics?.quantity != .temperature || $0.semantics?.valueOrigin == origin
            }
            let filtered = StandardizedTableDataset(
                loaderFormat: table.loaderFormat, rowCount: table.rowCount, columns: selected,
                diagnostics: table.diagnostics, rawMetadata: table.rawMetadata,
                mappingProvenance: table.mappingProvenance, effectiveContext: table.effectiveContext
            )
            let resolved = ResolvedMeasurement(
                table: .standardized(filtered), identity: input.identity, workflowID: input.workflowID,
                conditions: input.conditions, effectiveChannels: input.effectiveChannels,
                isSampleTrashed: input.isSampleTrashed, sourceAvailability: input.sourceAvailability
            )
            let reading = try ThreeOmegaStandardReader().read(resolved, harmonic: 3)
            let expected = origin == .measured ? 30.01 : 30
            let temperature = try ThreeOmegaStandardReader.temperature(resolved)
            #expect(t.close(temperature, expected))
            #expect(t.close(reading.signals.temperatureK, expected))
            let evidence = reading.temperatureEvidence
            #expect(evidence.source.rawValue == origin.rawValue)
            #expect((evidence.measured != nil) == (origin == .measured))
            #expect((evidence.measuredUnavailable != nil) == (origin == .setpoint))
        }
    }

    @Test("Identical omissions count a shared control exactly once")
    func sharedRows() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let csv = Facts.edit(T.csv(), set: [
            "sr830_9_y_v": { $0 == 5 ? .nan : T.loop($0, 3e-6, -1e-6) },
            "sr830_10_x_v": { $0 == 5 ? .nan : T.loop($0, 6e-6, -2e-6) },
        ])
        let a = try t.add(e, device: "0deg", csv: csv)
        _ = try t.add(e, device: "30deg", csv: T.csv(salt: 1))
        let report = try t.analyze(e, samples: [e.s.uidA])
        let controls = report.comparisons.filter { $0.harmonic == 1 }
        #expect(controls.count == 2)
        for control in controls {
            #expect(control.complete)
            let group = try #require(control.comparableGroups.first)
            #expect(group.points.filter { $0.datasetID == a.dataset }.count == 1)
            #expect(group.repeats.isEmpty)
        }
    }

    @Test("A registered condition is never turned into thermometer data")
    func conditionOnly() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let lvm = try R.dataset(e, lvm: R.lvm(R.fieldsOe()), conditions: R.conditions())
        let report = try t.analyze(e, datasets: [lvm.identity.datasetID])
        let sweep = try #require(report.sweeps.first)
        let facts = try #require(try json(sweep)["temperatureEvidence"] as? [String: Any])
        #expect(t.close(sweep.temperatureK, 10))
        #expect(facts["source"] as? String == "condition")
        #expect(facts["measured"] == nil)
    }

    @Test("A partial orthogonal channel states its coverage and measured temperatures count finite values only")
    func partialCoverage() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let csv = Facts.edit(T.csv(), set: [
            "sr830_10_y_v": { $0 < 2 ? Double($0) * 1e-6 : .nan },
            "temperature_k": { $0 == 5 ? .nan : ($0 == 6 ? 30.2 : 30) },
        ])
        _ = try t.add(e, device: "0deg", csv: csv)
        let report = try t.analyze(e, samples: [e.s.uidA])
        let sweep = try #require(report.sweeps.first { $0.harmonic == 3 })
        let phase = try json(sweep.phase)
        #expect(phase["points"] as? Int == 2 && phase["totalPoints"] as? Int == T.fields.count)
        let facts = try #require(try json(sweep)["temperatureEvidence"] as? [String: Any])
        let measured = try #require(facts["measured"] as? [String: Any])
        #expect(measured["points"] as? Int == T.fields.count - 1)
        #expect(t.close(measured["minK"] as? Double, 30) && t.close(measured["maxK"] as? Double, 30.2))
    }

    @Test("Different missing rows cannot share one pooled control even at equal counts")
    func differentRows() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let csv = Facts.edit(T.csv(), set: [
            "sr830_9_y_v": { $0 == 5 ? .nan : T.loop($0, 3e-6, -1e-6) },
            "sr830_10_x_v": { $0 == 6 ? .nan : T.loop($0, 6e-6, -2e-6) },
        ])
        let a = try t.add(e, device: "0deg", csv: csv)
        _ = try t.add(e, device: "30deg", csv: T.csv(salt: 1))
        let report = try t.analyze(e, samples: [e.s.uidA])
        let paired = report.sweeps.filter { $0.datasetID == a.dataset }
        #expect(paired.count == 2)
        for sweep in paired {
            #expect(sweep.points == T.fields.count - 1 && sweep.rahe1omegaWAOhm != nil)
            let omitted = try json(sweep)["omittedRows"] as? [Int]
            #expect(omitted == [sweep.harmonic == 2 ? 5 : 6])
        }
        for comparison in report.comparisons {
            if comparison.harmonic == 1 {
                #expect(!comparison.complete && comparison.comparableGroups.isEmpty)
                #expect(comparison.notes.contains { $0.contains(a.dataset) && $0.contains("rows") })
                #expect(comparison.notComparableGroups.flatMap(\.points).count == 1)
            } else {
                #expect(comparison.complete && comparison.comparableGroups.count == 1)
            }
        }
    }

    @Test("A single orthogonal point cannot establish a small swing")
    func onePoint() throws {
        let e = try R.env(); defer { R.P.cleanup(e) }
        let csv = Facts.edit(T.csv(), set: ["sr830_10_y_v": { $0 == 2 ? 1e-6 : .nan }])
        _ = try t.add(e, device: "0deg", csv: csv)
        let report = try t.analyze(e, samples: [e.s.uidA])
        let phase = try #require(report.sweeps.first { $0.harmonic == 3 }?.phase)
        #expect(phase.state == .notChecked && phase.ratio == nil)
        #expect(phase.points == 1 && phase.reason != nil)
        let total = try json(phase)["totalPoints"] as? Int
        #expect(total == T.fields.count)
    }
}
