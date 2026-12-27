import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("RawPlot condition grouping (single Swift authority)")
struct RawPlotConditionGroupingTests {

    private func makeRecord(
        sourceID: String,
        device: String = "0deg",
        temperatureK: Double = 50.0,
        currentMA: Double = 1.0,
        frequencyHz: Double? = 13.7,
        harmonic: Int = 3,
        deltaR: Double = 0.01,
        unit: String = "Ω",
        measuredAt: String = "2026-12-20T00:00:00Z"
    ) -> RawPlotRecord {
        let comp = SignalComponent.carrying(harmonic: harmonic).rawValue
        let plot = RawPlotRecord.Plot(
            id: "1-1-sig",
            image: "1-1-sig.png",
            datasetID: "ds_\(sourceID)",
            signal: "\(harmonic)w \(comp.uppercased())",
            harmonic: harmonic,
            component: comp,
            xQuantity: "field",
            segment: 1,
            segments: 1,
            temperatureK: temperatureK,
            fieldT: nil,
            angleDeg: nil,
            currentMA: currentMA,
            frequencyHz: frequencyHz,
            points: 10,
            loop: .init(height: deltaR, unit: unit, scatter: 1e-4, ratio: 100, centre: 0, hcT: nil, absent: nil),
            mrR0: nil,
            ivFit: nil,
            origins: nil,
            review: [],
            bytes: 10,
            sha256: "abc"
        )
        return RawPlotRecord(
            sourceID: sourceID,
            sampleUID: "smp_1",
            sampleName: "S1",
            fileName: "\(sourceID).lvm",
            workflowID: "3w",
            method: "3w",
            device: device,
            temperatureK: temperatureK,
            measuredAt: measuredAt,
            measuredAtOrigin: "file",
            inputs: [.init(datasetID: "ds_\(sourceID)", revision: 1)],
            fingerprint: "fp_\(sourceID)",
            plots: [plot],
            notDrawn: []
        )
    }

    @Test("Current tolerance is 2% (matches ThreeOmegaSampleComparison): 2.5% splits, 1.5% merges")
    func currentToleranceMatchesSwiftAuthority() {
        let split = RawPlotConditionGrouping.build(sampleUID: "smp_1", records: [
            makeRecord(sourceID: "a", device: "0deg", currentMA: 1.000),
            makeRecord(sourceID: "b", device: "30deg", currentMA: 1.025),
        ])
        #expect(split.groups.count == 2)

        let merge = RawPlotConditionGrouping.build(sampleUID: "smp_1", records: [
            makeRecord(sourceID: "a", device: "0deg", currentMA: 1.000),
            makeRecord(sourceID: "b", device: "30deg", currentMA: 1.015),
        ])
        #expect(merge.groups.count == 1)
    }

    @Test("Different frequencies and known-vs-missing frequency never merge")
    func frequencySeparation() {
        let diffFreq = RawPlotConditionGrouping.build(sampleUID: "smp_1", records: [
            makeRecord(sourceID: "a", device: "0deg", frequencyHz: 13.7),
            makeRecord(sourceID: "b", device: "30deg", frequencyHz: 137.0),
        ])
        #expect(diffFreq.groups.count == 2)

        let knownVsMissing = RawPlotConditionGrouping.build(sampleUID: "smp_1", records: [
            makeRecord(sourceID: "a", device: "0deg", frequencyHz: 13.7),
            makeRecord(sourceID: "b", device: "30deg", frequencyHz: nil),
        ])
        #expect(knownVsMissing.groups.count == 2)
    }

    @Test("Temperatures 300.4 K and 300.6 K (0.2 K apart) stay in one ±0.5 K group")
    func temperatureClusteringNoRoundingDiscontinuity() {
        let result = RawPlotConditionGrouping.build(sampleUID: "smp_1", records: [
            makeRecord(sourceID: "a", device: "0deg", temperatureK: 300.4),
            makeRecord(sourceID: "b", device: "30deg", temperatureK: 300.6),
        ])
        #expect(result.groups.count == 1)
    }

    @Test("Repeat scans pick newest per angle for spread and unplaced plots record reasons")
    func repeatsAndUnplaced() {
        let result = RawPlotConditionGrouping.build(sampleUID: "smp_1", records: [
            makeRecord(sourceID: "old0", device: "0deg", deltaR: 1.0, measuredAt: "2026-12-01T00:00:00Z"),
            makeRecord(sourceID: "new0", device: "0deg", deltaR: 2.0, measuredAt: "2026-12-20T00:00:00Z"),
            makeRecord(sourceID: "d30", device: "30deg", deltaR: 1.0, measuredAt: "2026-12-20T00:00:00Z"),
            makeRecord(sourceID: "noangle", device: "wafer", deltaR: 1.0),
        ])
        #expect(result.groups.count == 1)
        let spread = result.groups[0].harmonics["3"]?.spread
        // Newest 0° = 2.0, 30° = 1.0 -> (2.0 - 1.0) / 2.0 = 0.5
        #expect(spread.map { abs($0 - 0.5) < 1e-9 } == true)
        #expect(result.unplaced.count == 1)
        #expect(result.unplaced[0].reasons.contains("no device angle"))
    }
}
