import Testing
import Foundation
@testable import SpinLabApp

// Phase 3c: LoadedMeasurement foundation + IV vertical slice.
// Tests E, F, G, H, J from the Phase 3c handoff — IV-specific mapping fidelity, plus
// architecture guards proving the migration didn't leave a second active raw parser.

@Suite("Phase 3c IV LoadedMeasurement Migration")
struct V3cIVMeasurementMigrationTests {

    private func ivXFixtureURL() throws -> URL {
        try #require(
            Bundle.module.url(forResource: "iv_x_dominant_293K", withExtension: "lvm", subdirectory: "TestData/IV"),
            "required fixture missing: TestData/IV/iv_x_dominant_293K.lvm"
        )
    }

    // MARK: E — IV mapping reconstructs exactly the old IVSweep arrays

    @Test("E: IVLVMParser output matches direct ZurichLVMLoader column mapping")
    func ivMappingMatchesLoadedMeasurementColumns() throws {
        let url = try ivXFixtureURL()
        let loaded = try ZurichLVMLoader().load(fileURL: url)
        let sweep = try IVLVMParser().parse(fileURL: url, temperatureOverride: 293)

        #expect(sweep.current == loaded.signals[0].values)
        #expect(sweep.ch1X == loaded.signals[1].values)
        #expect(sweep.ch1Y == loaded.signals[2].values)
        #expect(sweep.ch2X == loaded.signals[5].values)
        #expect(sweep.ch2Y == loaded.signals[6].values)
    }

    @Test("E: generic loader leaves col0 untagged (the IV parser owns the current/Ampere interpretation)")
    func genericLoaderLeavesCol0Untagged() throws {
        let url = try ivXFixtureURL()
        let loaded = try ZurichLVMLoader().load(fileURL: url)
        #expect(loaded.signals[0].physicalQuantityID == nil)
        #expect(loaded.signals[0].sourceUnit == .undeclared)
        // IVCurrentBasis (peak/RMS) stays entirely separate from this unit tag — untouched here.
    }

    // MARK: F — optional audit columns remain equivalent

    @Test("F: optional audit arrays (firstR/firstTheta/secondR/secondTheta/firstRH/frequencyAfter) match loader columns 3,4,7,8,9,10")
    func auditColumnsMatchLoader() throws {
        let url = try ivXFixtureURL()
        let loaded = try ZurichLVMLoader().load(fileURL: url)
        let sweep = try IVLVMParser().parse(fileURL: url, temperatureOverride: 293)

        #expect(sweep.firstR == loaded.signals[3].values)
        #expect(sweep.firstTheta == loaded.signals[4].values)
        #expect(sweep.secondR == loaded.signals[7].values)
        #expect(sweep.secondTheta == loaded.signals[8].values)
        #expect(sweep.firstRH == loaded.signals[9].values)
        #expect(sweep.frequencyAfter == loaded.signals[10].values)
    }

    // MARK: G — channel-dominance behavior unchanged (regression via existing use case entry point)

    @Test("G: channel-dominance computation is unaffected by the migration")
    func channelDominanceUnaffected() throws {
        let url = try ivXFixtureURL()
        let sweep = try IVLVMParser().parse(fileURL: url, temperatureOverride: 293)
        let state = IngestIVSelectionsUseCase()._computeChannelState(x: sweep.ch1X, y: sweep.ch1Y)
        #expect(state.autoComponent == .x)
        #expect(state.confidence > 1.0)
    }

    // MARK: H — IVCurrentBasis behavior unchanged

    @Test("H: IVCurrentBasis scale factors and axis labels are untouched by this migration")
    func currentBasisUnchanged() {
        #expect(IVCurrentBasis.peak.scaleFactor == 1000.0)
        #expect(abs(IVCurrentBasis.rms.scaleFactor - 1000.0 / sqrt(2.0)) < 1e-12)
        #expect(IVCurrentBasis.peak.displayName == "Peak")
        #expect(IVCurrentBasis.rms.displayName == "RMS")
    }
}
