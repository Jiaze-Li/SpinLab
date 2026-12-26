import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// #604 / #936 / #950: which quantity a table sweeps, where it is cut, and objective raw-value plotting (no review marks). All numbers are invented.
@Suite("Raw plot rules")
struct RawPlotRulesTests {
    typealias Split = RawPlotSplitter

    static func table(_ held: [RawPlotTable.Quantity: [Double]], sweepable: [RawPlotTable.Quantity] = [.field, .temperature]) -> RawPlotTable {
        let rows = held.values.first?.count ?? 0
        var table = try! RawPlotTable(.legacyUnmapped(lvm(rows: max(rows, 1))), channels: nil)
        table.rowCount = rows
        table.held = held
        table.sweepable = sweepable
        table.signals = [.init(name: "1st X", kind: .voltage, values: (0..<rows).map { Double($0) * 1e-3 }, harmonic: 1, component: .x, instrument: "1st")]
        return table
    }

    /// A parsed `.lvm` table: field in Oe, both lock-ins, a constant 1 mA.
    static func lvm(rows: Int, width: Int = 11, first: Double = 1e-3, second: Double = 1e-6) -> LoadedMeasurement {
        func column(_ index: Int, _ value: (Int) -> Double) -> MeasurementColumn {
            MeasurementColumn(stableSourceKey: "col\(index)", rawLabel: nil, sourceColumnIndex: index, values: (0..<rows).map(value), sourceUnit: .undeclared)
        }
        // Out and back: 1 T → -1 T → 1 T.
        func field(_ row: Int) -> Double { 10_000 * (abs(Double(row) / Double(max(rows - 1, 1)) * 4 - 2) - 1) }
        let columns = (0..<width).map { index in
            column(index) { row in
                switch index % 11 {
                case 0: return field(row)
                case 1, 3: return first * (1 + Double(row) * 1e-3)
                case 5, 7: return second * (1 + Double(row) * 1e-2)
                case 9: return first * (1 + Double(row) * 1e-3) / 1e-3
                case 10: return 317.3
                default: return Double(row) * 1e-8
                }
            }
        }
        return LoadedMeasurement(
            sourceFilePath: "a.lvm", format: .zurichLVM, signals: columns, rowCount: rows,
            rawMetadata: MeasurementRawMetadata(declaredColumnNames: ["Field", "1st X"])
        )
    }

    @Test("A sweep out and back is one piece; a changed condition starts a new one")
    func splitting() {
        let field: [Double] = (0..<20).map { Double($0 < 10 ? $0 : 19 - $0) * 0.1 }
        let temperature = [Double](repeating: 10, count: 20) + [Double](repeating: 50, count: 20)
        let split = Split.split(Self.table([.field: field + field, .temperature: temperature]))
        #expect(split.segments == [.init(x: .field, rows: 0..<20), .init(x: .field, rows: 20..<40)])
        let cooling = Split.split(Self.table([.field: [Double](repeating: 0, count: 30), .temperature: (0..<30).map { 300 - Double($0) * 10 }]))
        #expect(cooling.segments == [.init(x: .temperature, rows: 0..<30)])
    }

    @Test("Two excitation currents are never one curve, in a file as in an unmapped table")
    func currentsNeverMix() {
        let field = (0..<20).map { Double($0 < 10 ? $0 : 19 - $0) * 0.1 }
        let current = [Double](repeating: 1, count: 20) + [Double](repeating: 1.5, count: 20)
        let split = Split.split(Self.table([.field: field + field, .current: current], sweepable: [.field, .current]))
        #expect(split.segments == [.init(x: .field, rows: 0..<20), .init(x: .field, rows: 20..<40)])
    }

    @Test("A frequency that jumps for a moment does not cut the sweep")
    func momentaryJump() {
        var frequency = [Double](repeating: 317.3, count: 40)
        frequency[12] = 900
        let split = Split.split(Self.table([.field: (0..<40).map { Double($0) * 0.05 }, .frequency: frequency], sweepable: [.field]))
        #expect(split.segments.count == 1)
        let changed = [Double](repeating: 317.3, count: 20) + [Double](repeating: 900, count: 20)
        #expect(Split.split(Self.table([.field: (0..<40).map { Double($0) * 0.05 }, .frequency: changed], sweepable: [.field])).segments.count == 2)
    }

    @Test("A measurement stopped after three rows is drawn cleanly without 待核对")
    func shortTable() {
        let built = RawPlotFigures.build(Self.table([.field: [0, 0.1, 0.2], .temperature: [10, 10, 10]]), context: .init(sampleName: "S"))
        #expect(built.figures.map(\.points) == [3])
        #expect(!built.figures[0].payload.title.contains("待核对"))
    }

    @Test("Each lock-in component gets its own figure over the same field; units keep the numbers readable")
    func lockInFigures() throws {
        let built = RawPlotFigures.build(
            try RawPlotTable(.legacyUnmapped(Self.lvm(rows: 41)), channels: nil),
            context: .init(sampleName: "S", workflowID: "IV", device: "30deg", temperatureK: 10)
        )
        #expect(built.figures.map(\.signal) == ["1st X", "1st Y", "2nd X", "2nd Y"])
        #expect(built.figures.allSatisfy { $0.x == .field && $0.points == 41 && !$0.payload.title.contains("待核对") })
        #expect(abs((built.figures[0].held[.current] ?? 0) - 1) < 1e-9)
        let first = built.figures[0].payload
        #expect(first.axisMapping.yField == "math:V_{X} (mV)" && first.axisMapping.xField == "μ₀H (T)")
        #expect(first.title == "S  30°  10 K  1st X")
        let highest = first.series[0].x.max() ?? 0
        #expect(abs(first.series[0].y[0] - 1) < 1e-9)
        #expect(abs(highest - 1) < 1e-9)
    }

    @Test("Weak first lock-ins, equal lock-ins, and unmapped 21-column LVMs emit no 待核对 and never draw set 2 (#936/#950)")
    func noJudgementsAndNoSet2() throws {
        let context = RawPlotFigures.Context(sampleName: "S", workflowID: "3w", temperatureK: 10)
        let weak = RawPlotFigures.build(try RawPlotTable(.legacyUnmapped(Self.lvm(rows: 41, first: 2e-6)), channels: nil), context: context).figures
        #expect(weak.count == 4)
        #expect(weak.allSatisfy { $0.harmonic == nil && !$0.payload.title.contains("待核对") })
        let wide = RawPlotFigures.build(try RawPlotTable(.legacyUnmapped(Self.lvm(rows: 41, width: 21)), channels: nil), context: context).figures
        #expect(wide.map(\.signal) == ["1st X", "1st Y", "2nd X", "2nd Y"])
        #expect(wide.allSatisfy { !$0.signal.contains("set 2") && !$0.payload.title.contains("待核对") })
    }

    @Test("Mapped #950 LVM profiles draw only their mapped lock-in harmonic and compute Ω from confirmed current")
    func mapped950Profiles() throws {
        let e = try Layer1ObjectiveConversionTests.env(); defer { P2a.cleanup(e) }
        let fields = Layer1ObjectiveConversionTests.completeFieldOe(21)

        // 1. threeomega_zurich_lvm_3omega_only (11-col twin 3ω) -> only 1st X/Y as 3ω
        let twinBytes = Layer1ObjectiveConversionTests.lvmField(fields: fields)
        let sTwin = try Layer1ObjectiveConversionTests.ingest(
            e, name: "twin.lvm", bytes: twinBytes, workflow: "3w",
            interpretation: [StandardizationDisposition.interpretationKey: "profile:threeomega_zurich_lvm_3omega_only"]
        )
        let twinID = try #require(try P2a.standardize(e, sTwin, name: "twin.lvm").datasetIDs.first)
        let twinBuilt = RawPlotFigures.build(
            try RawPlotTable(try P2a.resolve(e, twinID).table, channels: nil),
            context: .init(sampleName: "S", workflowID: "3w", temperatureK: 70)
        )
        #expect(twinBuilt.figures.map(\.signal) == ["1st X", "1st Y"])
        #expect(twinBuilt.figures.allSatisfy { $0.harmonic == 3 && !$0.payload.title.contains("待核对") })

        // 2. threeomega_zurich_lvm_2nd_only_3omega -> only 2nd X/Y as 3ω, loop unit Ω using peak/√2 current
        let zero1st = Layer1ObjectiveConversionTests.lvmField(fields: fields, firstX: { _ in 0 }, firstRH: { _ in 0 }, secondX: { _ in 0.0004 })
        let sZero = try Layer1ObjectiveConversionTests.ingest(
            e, name: "zero1st.lvm", bytes: zero1st, workflow: "3w",
            conditions: ["current": ContextConditionValue(value: "1mA", origin: .manual)],
            interpretation: [StandardizationDisposition.interpretationKey: "profile:threeomega_zurich_lvm_2nd_only_3omega"]
        )
        let zeroID = try #require(try P2a.standardize(e, sZero, name: "zero1st.lvm").datasetIDs.first)
        let zeroBuilt = RawPlotFigures.build(
            try RawPlotTable(try P2a.resolve(e, zeroID).table, channels: nil),
            context: .init(sampleName: "S", workflowID: "3w", temperatureK: 70)
        )
        #expect(zeroBuilt.figures.map(\.signal) == ["2nd X", "2nd Y"])
        #expect(zeroBuilt.figures.allSatisfy { $0.harmonic == 3 && $0.loop?.unit == "Ω" })
        #expect(abs((zeroBuilt.figures[0].held[.current] ?? 0) - (1.0 / 2.0.squareRoot())) < 1e-9)

        // 3. 21-column 3ω-only and 1ω-only -> never draw Zurich columns 11..20
        let wideBytes = Layer1ObjectiveConversionTests.lvmField(fields: fields, width: 21)
        for (name, profile, expectedH) in [
            ("w3.lvm", "threeomega_zurich_lvm_21col_3omega_only", 3),
            ("w1.lvm", "threeomega_zurich_lvm_21col_1omega_only", 1),
        ] {
            let src = try Layer1ObjectiveConversionTests.ingest(
                e, name: name, bytes: wideBytes, workflow: "3w",
                interpretation: [StandardizationDisposition.interpretationKey: "profile:\(profile)"]
            )
            let id = try #require(try P2a.standardize(e, src, name: name).datasetIDs.first)
            let built = RawPlotFigures.build(
                try RawPlotTable(try P2a.resolve(e, id).table, channels: nil),
                context: .init(sampleName: "S", workflowID: "3w", temperatureK: 70)
            )
            #expect(built.figures.map(\.signal) == ["1st X", "1st Y"])
            #expect(built.figures.allSatisfy { $0.harmonic == expectedH && !$0.signal.contains("set 2") })
        }
    }

    @Test("A file is filed under 2w only when its highest recorded harmonic is the second")
    func method() {
        #expect(RawPlotFigures.method(workflowID: "3w", harmonics: [1, 2]) == "2w")
        #expect(RawPlotFigures.method(workflowID: "3w", harmonics: [1, 2, 3]) == "3w")
        #expect(RawPlotFigures.method(workflowID: "3w", harmonics: [nil]) == "3w")
        #expect(RawPlotFigures.method(workflowID: "RT", harmonics: [1]) == "RT")
    }

    @Test("A small picture keeps its size in pixels, black and white, and stays readable")
    func picture() throws {
        let image = try WorkbenchRenderPipeline.render(.init(payload: Self.table([.field: [0, 0.1, 0.2], .temperature: [1, 1, 1]]).firstPayload)).imageData
        let small = try RawPlotPicture.compact(image)
        #expect(small.count * 2 < image.count)
        func read(_ data: Data) throws -> CGImage { try #require(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }) }
        #expect(try read(small).width == read(image).width && read(small).height == read(image).height)
        #expect(try read(small).colorSpace?.model == .indexed)
        #expect(try read(RawPlotPicture.compact(image, maximumSide: 200)).width == 200)
    }
}

private extension RawPlotTable {
    var firstPayload: WorkbenchPlotPayload { RawPlotFigures.build(self, context: .init(sampleName: "S")).figures[0].payload }
}
