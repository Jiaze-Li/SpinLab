import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// A 3ω CSV that recorded only the analysed harmonic, on one lock-in, still becomes a standard Dataset: its
/// nω curve is read as from a full file, and every 1ω result (R(1ω), R_AHE(1ω), Hc(1ω), so α/β) is missing,
/// never estimated. All numbers are invented.
@Suite("3ω Dataset without 1ω")
struct ThreeOmegaOnlyDatasetTests {
    typealias R = P5bThreeOmegaStandardReadTests

    @Test("One lock-in on 3ω gives a Dataset; the 3ω results equal the full file's and the 1ω results are missing")
    func threeOmegaOnly() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let fields = R.fieldsOe()
        let conditions = R.conditions(temperature: nil, current: nil)
        let only = try R.dataset(e, csv: R.csv(fields, instruments: ["10"]), conditions: conditions)
        #expect(try ThreeOmegaStandardReader.availableHarmonics(only) == [3])
        let (sweep, reading) = try R.v2Result(only, harmonic: 3)
        #expect(reading.warnings.contains(ThreeOmegaStandardReader.noFirstHarmonicNote))

        #expect(sweep.rahe1omega == nil && sweep.rahe1omegaWA == nil && sweep.hc1omega == nil)
        #expect(sweep.r1omega.count == sweep.hField.count && sweep.r1omega.allSatisfy(\.isNaN))
        #expect(sweep.rahe(harmonic: 1, method: .highField) == nil)
        #expect(sweep.rahe(harmonic: 1, method: .window) == nil)
        #expect(sweep.raheAbsenceReason(harmonic: 1, method: .highField) == "the Dataset records no 1ω Hall resistance")

        let other = try R.env(); defer { P2a.cleanup(other) }
        let (full, _) = try R.v2Result(try R.dataset(other, csv: R.csv(fields), conditions: conditions), harmonic: 3)
        #expect(sweep.hField == full.hField)
        #expect(zip(sweep.r3omega, full.r3omega).allSatisfy { R.close($0, $1) })
        #expect(R.close(sweep.hc3omega, full.hc3omega) && sweep.hc3omega != nil)
        #expect(R.close(sweep.v3omegaFit, full.v3omegaFit) && sweep.v3omegaFit != nil)
        #expect(R.close(sweep.v3omegaWindow, full.v3omegaWindow) && R.close(sweep.iRms, full.iRms))
    }

    @Test("A full file still reads 1ω; asking a 3ω-only Dataset for another harmonic names what it has")
    func fullFileAndOtherHarmonic() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let conditions = R.conditions(temperature: nil, current: nil)
        let (full, fullReading) = try R.v2Result(try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: conditions), harmonic: 3)
        #expect(full.rahe1omega != nil && full.hc1omega != nil && full.r1omega.allSatisfy(\.isFinite))
        #expect(!fullReading.warnings.contains(ThreeOmegaStandardReader.noFirstHarmonicNote))

        let other = try R.env(); defer { P2a.cleanup(other) }
        let only = try R.dataset(other, csv: R.csv(R.fieldsOe(), instruments: ["10"]), conditions: conditions)
        #expect(throws: ThreeOmegaStandardReadError.harmonicNotAvailable(requested: 2, available: [3])) {
            try ThreeOmegaStandardReader().read(only, harmonic: 2)
        }
    }
}
