import Foundation
import Testing
@testable import SpinLabApp

@Suite("Harmonic report data")
struct ThreeOmegaHarmonicReportTests {
    typealias Report = ThreeOmegaHarmonicReport

    private func sweep(_ id: String, _ n: Int, _ amplitude: Double, slope: Double = 0) -> Report.Sweep {
        let fields: [Double] = [1, 0.5, 0, -0.5, -1, -0.5, 0, 0.5, 1]
        let signal: [Double] = [1, 1, 1, 1, -1, -1, -1, -1, 1]
        let volts = zip(fields, signal).map { $0 * slope + $1 * amplitude + 3 }
        return Report.Sweep(datasetID: id, revision: 1, device: id, harmonic: n, temperatureK: 90,
                            currentRmsA: 0.001, frequencyHz: 317, field: fields, raw: volts.map { $0 / 0.001 }, processed: signal.map { $0 * amplitude / 0.001 },
                            warnings: [], extraction: nil, reportVolts: volts)
    }

    @Test func allPairsAndSignedDifference() {
        let devices = ["0deg", "30deg", "60deg"]
        let controls = devices.map { sweep($0, 1, 1) }
        let check = Report.make(harmonic: 1, devices: devices, sweeps: controls)
        #expect(check.pairs.count == 3)
        #expect(check.pairs.allSatisfy { $0.passes == true })
        let second = Report.make(harmonic: 2, devices: devices, sweeps: [sweep(devices[0], 2, 1), sweep(devices[2], 2, -2)])
        #expect(second.component == "Y")
        #expect(second.pairs.first?.devices == ["0deg", "60deg"])
        #expect((second.pairs.first?.correlation ?? 0) < -0.999)
        let third = Report.make(harmonic: 3, devices: Array(devices.reversed()), sweeps: [sweep(devices[0], 3, 1), sweep(devices[1], 3, 2)])
        #expect((third.pairs.first?.deltaVolts ?? 0) > 0)
    }

    @Test func aLinearBackgroundDoesNotEnterTheThirdHarmonicDifference() throws {
        let devices = ["0deg", "30deg"]
        func difference(_ slope: Double) throws -> Double {
            try #require(Report.make(harmonic: 3, devices: devices, sweeps: [sweep("0deg", 3, 1), sweep("30deg", 3, 2, slope: slope)])
                .pairs.first?.deltaVolts)
        }
        let flat = try difference(0)
        #expect(abs(flat) > 0.1)
        #expect(abs(try difference(5) - flat) < 1e-12)
    }

    @Test func noSubstitutionOrSilentRepeatSelection() {
        let devices = ["0deg", "60deg"]
        let a = sweep(devices[0], 2, 1)
        var b = sweep(devices[1], 2, 1)
        #expect(Report.make(harmonic: 2, devices: devices, sweeps: [a, a, b]).pairs.isEmpty)
        b.reportVolts = nil
        let absent = Report.make(harmonic: 2, devices: devices, sweeps: [a, b])
        #expect(absent.traces.count == 1)
        #expect(absent.pairs.isEmpty)
        let failed = Report.make(harmonic: 1, devices: devices, sweeps: [sweep(devices[0], 1, 1), sweep(devices[1], 1, 2)])
        #expect(failed.pairs.first?.passes == false)
    }
}

/// What makes 1ω, 2ω and 3ω figures one row of a report: the condition each figure records (#795).
@Suite("Condition a 3ω figure records")
struct ThreeOmegaMeasuredConditionTests {
    typealias S = ThreeOmegaStandardFigureSet

    /// One Dataset that records the given harmonics.
    private func read(
        _ sample: String, _ device: String, _ harmonics: [Int], _ temperature: Double, current: Double = 0.002, frequency: Double? = 317.3
    ) -> S.DatasetRead {
        let fields: [Double] = [1, 0.5, 0, -0.5, -1, -0.5, 0, 0.5, 1]
        let loop: [Double] = [1, 1, 1, 1, -1, -1, -1, -1, 1]
        let id = "dst_\(sample)_\(device)_\(harmonics)_\(temperature)_\(current)"
        let sweeps = harmonics.map { h in
            (h, S.Outcome.sweep(S.Sweep(datasetID: id, revision: 1, device: device, harmonic: h, temperatureK: temperature, currentRmsA: current,
                                        frequencyHz: frequency, field: fields, raw: loop, processed: loop, warnings: [], extraction: nil,
                                        reportVolts: loop.map { $0 * current })))
        }
        return S.DatasetRead(datasetID: id, sampleUID: sample, device: device, temperatureK: temperature, outcomes: Dictionary(uniqueKeysWithValues: sweeps))
    }

    private func figures(_ reads: [S.DatasetRead]) -> [S.C.Figure] {
        let samples = Set(reads.map(\.sampleUID)).sorted().map { S.C.SampleInfo(uid: $0, name: $0, batch: $0, substrate: "", webSampleID: nil) }
        return S.build(samples: samples, reads: reads).figures.map(\.figure)
    }

    private func groups(_ figures: [S.C.Figure], _ sample: String) -> Set<ResearchConditionGroup> {
        Set(figures.filter { $0.sampleUID == sample }.compactMap(\.conditions.group))
    }

    private var sampleA: [S.DatasetRead] {
        ["0deg", "30deg"].flatMap { [read("A", $0, [1], 70.02), read("A", $0, [3], 69.98)] }
    }

    @Test("Another Sample at a nearby temperature changes the column only: the harmonics of a Sample stay one condition")
    func otherSamplesDoNotSplitACondition() throws {
        let alone = figures(sampleA)
        let own = try #require(groups(alone, "A").first)
        #expect(alone.count == 2 && groups(alone, "A").count == 1 && abs(own.temperatureK - 70) < 1e-9)
        let together = figures(sampleA + ["0deg", "30deg"].map { read("B", $0, [1, 3], 69.5) })
        let a = try #require(groups(together, "A").first), b = try #require(groups(together, "B").first)
        #expect(together.count == 4 && groups(together, "A").count == 1 && groups(together, "B").count == 1)
        #expect(a.temperatureK == own.temperatureK && a.currentRmsA == own.currentRmsA && a.frequencyHz == own.frequencyHz)
        #expect(a.columnTemperatureK == b.columnTemperatureK && abs(a.columnTemperatureK - 69.75) < 1e-9)
    }

    @Test("Two temperatures of one Sample that are close stay two conditions in two columns")
    func closeTemperaturesStayApart() {
        let reads = ["0deg", "30deg"].flatMap { d in [read("A", d, [1, 3], 70), read("A", d, [2], 70.5), read("A", d, [1, 3], 70.6)] }
        let made = groups(figures(reads), "A")
        #expect(made.count == 2 && Set(made.map(\.columnTemperatureK)).count == 2, "\(made)")
    }

    @Test("Different excitations are different conditions; the same one is the same value at every temperature")
    func excitation() {
        let reads = ["0deg", "30deg"].flatMap { d in
            [read("A", d, [1, 3], 30, current: 0.002), read("A", d, [1, 3], 70, current: 0.00201), read("A", d, [1, 3], 70, current: 0.004),
             read("A", d, [1, 3], 90, current: 0.004, frequency: nil)]
        }
        let made = groups(figures(reads), "A")
        #expect(made.count == 4 && Set(made.map(\.currentRmsA)).count == 2, "\(made)")
        #expect(Set(made.filter { $0.currentRmsA < 0.003 }.map(\.currentRmsA)).count == 1)
        #expect(made.filter { $0.frequencyHz == nil }.count == 1)
    }

    @Test("A 1ω report records the limits of its check; one saved without them still opens")
    func screeningLimits() throws {
        let first = ThreeOmegaHarmonicReport.make(harmonic: 1, devices: ["0deg", "30deg"], sweeps: [])
        #expect(first.screening == .init(minimumCorrelation: 0.99, maximumMismatch: 0.05))
        #expect(ThreeOmegaHarmonicReport.make(harmonic: 3, devices: ["0deg", "30deg"], sweeps: []).screening == nil)
        let old = Data(#"{"schema":"spinlab.harmonic-report/v1","component":"X","traces":[],"pairs":[]}"#.utf8)
        #expect(try JSONDecoder().decode(ThreeOmegaHarmonicReport.self, from: old).screening == nil)
    }
}
