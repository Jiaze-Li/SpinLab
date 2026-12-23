import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Holds the 3ω numbers of fixed synthetic data to `ThreeOmegaAlgorithm.version`, and what a saved value says about it.
/// All numbers are invented.
@Suite("3ω algorithm version")
struct ThreeOmegaAlgorithmVersionTests {

    /// The numbers each version gives, in the order of `computed()`; nil where there is no value. A change that moves them needs
    /// a new version and a new row here; a released row is never edited. Version 1: HFE from the separate NumPy implementation
    /// of the saturated-branch fit (#804), WA and Hc from `ThreeOmegaLoopExtractionTests`, α and β from a separate Python
    /// implementation of THREE_OMEGA_PHYSICS.md §4.
    private static let numbers: [Int: [Double?]] = [
        1: [
            3.4882654373127364, 2.8383449070435671, 0.52110030317269929,
            2.004926784992434e-05, 1.3972938153247776e-05, 0.40022803566334947,
            nil, 3.3198102437144761, 0.51127713069906044, nil, 1.6036092038488559e-05, 0.41994466583832418,
            4.526571800143543e-31, -2.5765791537478846e-20,
        ],
    ]

    private static let fits: [(temperatureK: Double, volts: Double, rxx: Double)] = [
        (50, 2.1e-6, 410), (100, 1.7e-6, 530), (150, 1.15e-6, 655), (200, 0.8e-6, 790),
    ]

    private static func sweeps() -> [ThreeOmegaFieldSweepResult] {
        fits.map { fit in
            var sweep = ThreeOmegaFitUseCase().process(signals: ThreeOmegaLoopExtractionTests.signals(points: 60))
            sweep.temperatureK = fit.temperatureK
            sweep.iRms = 1e-3
            sweep.v3omegaFit = fit.volts
            return sweep
        }
    }

    private static func scaling(_ sweeps: [ThreeOmegaFieldSweepResult]) -> ThreeOmegaScalingResult {
        ThreeOmegaPlotComputation.scaling(
            sweeps: sweeps,
            rt: ThreeOmegaRTResult(device: "0deg", temperatureK: fits.map(\.temperatureK), rxx: fits.map(\.rxx)),
            geometry: ThreeOmegaGeometry(lxx: 26, lxy: 10, dNm: 12)
        )
    }

    private static func computed() throws -> [Double?] {
        let loops = [ThreeOmegaLoopExtractionTests.signals(points: 60), ThreeOmegaLoopExtractionTests.signals(points: 6, hMax: 1)]
            .map { ThreeOmegaFitUseCase().process(signals: $0) }
        let segment = try #require(scaling(sweeps()).segments.first)
        return loops.flatMap { [$0.rahe1omega, $0.rahe1omegaWA, $0.hc1omega, $0.v3omegaFit, $0.v3omegaWindow, $0.hc3omega] }
            + [segment.alpha, segment.beta]
    }

    @Test("The numbers are the ones recorded for the current version")
    func numbersBelongToTheVersion() throws {
        let expected = try #require(
            Self.numbers[ThreeOmegaAlgorithm.version], "Version \(ThreeOmegaAlgorithm.version) has no recorded numbers: add its row."
        )
        let found = try Self.computed()
        #expect(ThreeOmegaAlgorithm.version == Self.numbers.keys.max() && found.count == expected.count)
        for (index, pair) in zip(found, expected).enumerated() {
            #expect(
                ThreeOmegaLoopExtractionTests.agrees(pair.0, pair.1),
                "Number \(index) changed without a new version. If that is intended, raise ThreeOmegaAlgorithm.version and add a row."
            )
        }
    }

    @Test("α/β carry the version only when it computed every sweep; one older sweep makes it unknown")
    func mixedVersionsAreUnknown() {
        var sweeps = Self.sweeps()
        #expect(Self.scaling(sweeps).method == .init(extraction: "HFE", signal: "3ω X", algorithm: ThreeOmegaAlgorithm.version))
        sweeps[2].algorithmVersion = nil
        #expect(Self.scaling(sweeps).method == .init(extraction: "HFE") && !Self.scaling(sweeps).segments.isEmpty)
    }

    @Test("Each origin of a saved value reads differently; nothing recorded is unknown, not guessed")
    func savedValueText() {
        #expect(SampleResultMethod.text(nil) == "Method unknown (not recorded)")
        #expect(SampleResultMethod.text(.typedByHand) == "Entered by hand")
        #expect(SampleResultMethod.text(.init(extraction: "HFE", signal: "3ω X", algorithm: 1)) == "HFE, 3ω X, algorithm 1")
        #expect(SampleResultMethod.text(.init(extraction: "WA")) == "WA, signal unknown, algorithm unknown")
    }

    @Test("α/β saved with a chart show their version and signal in the Library; an older record shows an unknown version")
    func savedChartValues() {
        func card(_ conditions: [String: String]) -> String? {
            var data = WorkbenchMeasurementDataStore()
            data.append(WorkbenchMetricRecord(
                recordID: "r", sampleKey: "S", displayKey: "S", workflowID: WorkflowKey.threeOmega.rawValue, metric: "alpha",
                value: 1, canonicalUnit: "u", conditions: conditions, generatedAt: Date(timeIntervalSince1970: 0), runID: "run"
            ))
            return LibraryMeasurementDataPresenter.buildDeviceGroups(from: data).first?.cards.first?.method
        }
        #expect(card(["v3method": "HFE", "algorithm": "1", "signal": "2ω Y"]) == "HFE, 2ω Y, algorithm 1 (alpha: u)")
        #expect(card(["v3method": "HFE"]) == "HFE, algorithm unknown (alpha: u)")
    }
}
