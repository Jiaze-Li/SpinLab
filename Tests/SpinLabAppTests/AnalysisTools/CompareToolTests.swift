import Foundation
import Testing
@testable import SpinLabApp

@Suite("Standalone compare tool")
struct CompareToolTests {
    @Test("Same canonical input in different order gives identical report and ID")
    func deterministicID() throws {
        let a = CompareInput(
            variable: "frontEnergy",
            variableUnit: "J/cm2",
            quantity: "R_AHE",
            quantityUnit: "Ω",
            harmonic: 3,
            method: "HFE",
            groups: [
                .init(label: "2.0 J/cm2", variableValue: 2.0, entries: [
                    .init(sample: "S2", value: 0.004, source: "ds-2"),
                    .init(sample: "S2", value: 0.0042, source: "ds-3")
                ]),
                .init(label: "1.0 J/cm2", variableValue: 1.0, entries: [
                    .init(sample: "S1", value: 0.002, source: "ds-1")
                ])
            ]
        )
        let b = CompareInput(
            variable: "frontEnergy",
            variableUnit: "J/cm2",
            quantity: "R_AHE",
            quantityUnit: "Ω",
            harmonic: 3,
            method: "HFE",
            groups: [
                .init(label: "1.0 J/cm2", variableValue: 1.0, entries: [
                    .init(sample: "S1", value: 0.002, source: "ds-1")
                ]),
                .init(label: "2.0 J/cm2", variableValue: 2.0, entries: [
                    .init(sample: "S2", value: 0.0042, source: "ds-3"),
                    .init(sample: "S2", value: 0.004, source: "ds-2")
                ])
            ]
        )
        let ra = try CompareTool.run(a)
        let rb = try CompareTool.run(b)
        #expect(ra == rb)
        #expect(ra.id.hasPrefix("cmp-"))
        #expect(ra.id.count == 12)
        #expect(ra.state == .compared)
        #expect(ra.groupSummaries.map(\.label) == ["1.0 J/cm2", "2.0 J/cm2"])
        #expect(ra.warnings.contains { $0.contains("Repeated measurements") })
    }

    @Test("Trend detection covers increasing, decreasing, flat, and non-monotonic")
    func trendDetection() throws {
        func runTrend(_ ys: [Double]) throws -> CompareReport.Trend? {
            let input = CompareInput(
                variable: "oxygenPressure",
                variableUnit: "mTorr",
                quantity: "R_AHE",
                quantityUnit: "Ω",
                groups: ys.enumerated().map { idx, y in
                    .init(label: "\(idx * 10)", variableValue: Double(idx * 10), entries: [.init(sample: "S\(idx)", value: y)])
                }
            )
            return try CompareTool.run(input).trend
        }
        let inc = try #require(try runTrend([1, 2, 3]))
        #expect(inc.direction == "increasing" && abs((inc.spearmanRho ?? 0) - 1.0) < 1e-12 && inc.spanDelta == 2.0)
        #expect(abs((inc.rSquared ?? 0) - 1.0) < 1e-12)

        let dec = try #require(try runTrend([5, 3, 1]))
        #expect(dec.direction == "decreasing" && abs((dec.spearmanRho ?? 0) + 1.0) < 1e-12 && dec.spanDelta == -4.0)

        let flat = try #require(try runTrend([2, 2, 2]))
        #expect(flat.direction == "flat" && flat.spanDelta == 0)

        let nonMono = try #require(try runTrend([1, 4, 2]))
        #expect(nonMono.direction == "nonMonotonic")
    }

    @Test("Pairwise metrics capture delta, ratio, sign change, and overlapping ranges")
    func pairwiseMetrics() throws {
        let input = CompareInput(
            variable: "oxygenPressure",
            variableUnit: "mTorr",
            quantity: "R_AHE",
            quantityUnit: "Ω",
            groups: [
                .init(label: "low", variableValue: 10, entries: [.init(sample: "A", value: -2), .init(sample: "A2", value: 1)]),
                .init(label: "high", variableValue: 50, entries: [.init(sample: "B", value: 0.5), .init(sample: "B2", value: 3.5)])
            ]
        )
        let report = try CompareTool.run(input)
        let pair = try #require(report.pairwise.first)
        #expect(abs(pair.deltaMean - 2.5) < 1e-12)
        #expect(pair.signChange == true)
        #expect(pair.rangesOverlap == true)
        #expect(abs(pair.allPairsMinDelta - (-0.5)) < 1e-12)
        #expect(abs(pair.allPairsMaxDelta - 5.5) < 1e-12)
        #expect(pair.ratio == -4.0)
        #expect(report.warnings.contains { $0.contains("overlap") })
    }

    @Test("Single group is insufficient and invalid inputs are rejected")
    func insufficientAndInvalid() throws {
        let single = try CompareTool.run(CompareInput(
            variable: "frontEnergy",
            quantity: "R_AHE",
            quantityUnit: "Ω",
            groups: [.init(label: "1.0", variableValue: 1.0, entries: [.init(sample: "S1", value: 1.0)])]
        ))
        #expect(single.state == .insufficient)
        #expect(single.pairwise.isEmpty && single.trend == nil)

        #expect(throws: Error.self) {
            try CompareTool.run(CompareInput(variable: "", quantity: "R_AHE", quantityUnit: "Ω", groups: []))
        }
        #expect(throws: Error.self) {
            try CompareTool.run(CompareInput(
                variable: "frontEnergy",
                quantity: "R_AHE",
                quantityUnit: "Ω",
                groups: [.init(label: "g", entries: [.init(sample: "S1", value: .nan)])]
            ))
        }
        #expect(throws: Error.self) {
            try CompareTool.run(CompareInput(
                variable: "frontEnergy",
                quantity: "R_AHE",
                quantityUnit: "Ω",
                groups: [.init(label: "g", entries: [
                    .init(sample: "S1", value: 1.0, source: "dup"),
                    .init(sample: "S2", value: 2.0, source: "dup")
                ])]
            ))
        }
    }
}
