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
