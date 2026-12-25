import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// #604: which quantity a table sweeps, where it is cut, and which figures are marked 待核对. All numbers are invented.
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
        #expect(split.leftover == 0)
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

    @Test("A frequency that jumps for a moment does not cut the sweep and is reported")
    func momentaryJump() {
        var frequency = [Double](repeating: 317.3, count: 40)
        frequency[12] = 900
        let split = Split.split(Self.table([.field: (0..<40).map { Double($0) * 0.05 }, .frequency: frequency], sweepable: [.field]))
        #expect(split.segments.count == 1 && split.glitches[.frequency] == 1)
        let changed = [Double](repeating: 317.3, count: 20) + [Double](repeating: 900, count: 20)
        #expect(Split.split(Self.table([.field: (0..<40).map { Double($0) * 0.05 }, .frequency: changed], sweepable: [.field])).segments.count == 2)
    }

    @Test("A measurement stopped after three rows is drawn and marked")
    func shortTable() {
        let built = RawPlotFigures.build(Self.table([.field: [0, 0.1, 0.2], .temperature: [10, 10, 10]]), context: .init(sampleName: "S"))
        #expect(built.figures.map(\.points) == [3])
        #expect(built.figures[0].review.contains("只有 3 个点"))
        #expect(built.figures[0].payload.title.hasSuffix(RawPlotFigures.reviewMark))
    }

    @Test("Each lock-in component gets its own figure over the same field; units keep the numbers readable")
    func lockInFigures() throws {
        let built = RawPlotFigures.build(
            try RawPlotTable(.legacyUnmapped(Self.lvm(rows: 41)), channels: nil),
            context: .init(sampleName: "S", workflowID: "IV", device: "30deg", temperatureK: 10)
        )
        #expect(built.figures.map(\.signal) == ["1st X", "1st Y", "2nd X", "2nd Y"])
        #expect(built.figures.allSatisfy { $0.x == .field && $0.review.isEmpty && $0.points == 41 })
        #expect(abs((built.figures[0].held[.current] ?? 0) - 1) < 1e-9)
        let first = built.figures[0].payload
        #expect(first.axisMapping.yField == "math:V_{X} (mV)" && first.axisMapping.xField == "μ₀H (T)")
        #expect(first.title == "S  30°  10 K  1st X")
        let highest = first.series[0].x.max() ?? 0
        #expect(abs(first.series[0].y[0] - 1) < 1e-9)
        #expect(abs(highest - 1) < 1e-9)
    }

    @Test("A weak first lock-in, equal lock-ins and an undeclared second set are marked, not left out")
    func doubts() throws {
        let context = RawPlotFigures.Context(sampleName: "S", workflowID: "3w", temperatureK: 10)
        let weak = RawPlotFigures.build(try RawPlotTable(.legacyUnmapped(Self.lvm(rows: 41, first: 2e-6)), channels: nil), context: context).figures
        #expect(weak.count == 4)
        #expect(weak[0].review.contains { $0.hasPrefix("第 1 台锁相平均不到") } && weak.allSatisfy { $0.review.contains("谐波没有确认") })
        #expect(!weak[2].review.contains { $0.hasPrefix("第 1 台锁相平均不到") })
        let wide = RawPlotFigures.build(try RawPlotTable(.legacyUnmapped(Self.lvm(rows: 41, width: 21)), channels: nil), context: context).figures
        #expect(wide.count == 8 && wide[4].signal == "1st X (set 2)")
        #expect(wide[4].review.contains("第二组列的含义文件里没有说明") && wide[4].review.contains("两台锁相读数相同"))
    }

    @Test("Unknown harmonics take the 2w or 3w of the file name and stay marked; any other name leaves them unknown")
    func harmonicFromFileName() throws {
        let context = RawPlotFigures.Context(sampleName: "S", workflowID: "3w", temperatureK: 10)
        func figures(_ name: String) throws -> [RawPlotFigures.Figure] {
            var table = try RawPlotTable(.legacyUnmapped(Self.lvm(rows: 41)), channels: nil)
            table.nameHarmonic(fromFileName: name)
            return RawPlotFigures.build(table, context: context).figures
        }
        let named = try figures("S_90deg_10K_2w_1mA.lvm")
        #expect(named.count == 4 && named.allSatisfy { $0.harmonic == 2 && $0.review.contains("谐波是按文件名里的 2w 标的，还没确认") })
        let third = try figures("S_90deg_10K_3w_1mA.lvm")
        #expect(third.map(\.harmonic) == [1, 1, 3, 3] && third.allSatisfy { $0.review.contains("谐波是按文件名里的 3w 标的，还没确认") })
        #expect(try figures("S_90deg_10K_1mA.lvm").allSatisfy { $0.harmonic == nil })
        #expect(try figures("S_90deg_10K_12w.lvm").allSatisfy { $0.harmonic == nil })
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
