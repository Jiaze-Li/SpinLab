import Foundation
import Testing
@testable import SpinLabApp

@Suite("ZurichLVMParserSupport shared helpers (#714)")
struct ZurichLVMParserSupportTests {

    private func writeLVM(stem: String = "sample_80K", rows: [String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lvm_support_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(stem).lvm")
        let content = "double header\n\nTableau:\n" + rows.joined(separator: "\n") + "\n"
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - deriveIRms

    @Test("deriveIRms averages col1/col9 over the first N valid rows and skips invalid ones")
    func deriveIRmsSkipsInvalidAndRespectsWindow() {
        let col1: [Double] = [.nan, 1.0, .infinity, 2.0, 3.0, 999.0]
        let col9: [Double] = [100.0, 0.0, 100.0, 100.0, 150.0, 100.0]

        let result = ZurichLVMParserSupport.deriveIRms(col1: col1, col9: col9, averagingRows: 2)
        // Valid pairs: (2.0 / 100.0) and (3.0 / 150.0) -> both 0.02; row 5 (999/100) is beyond window.
        #expect(result == 0.02)
    }

    @Test("deriveIRms returns nil when no valid ratios exist or averagingRows <= 0")
    func deriveIRmsCounterexamples() {
        #expect(ZurichLVMParserSupport.deriveIRms(col1: [], col9: [], averagingRows: 20) == nil)
        #expect(ZurichLVMParserSupport.deriveIRms(col1: [1.0, 2.0], col9: [0.0, .nan], averagingRows: 20) == nil)
        #expect(ZurichLVMParserSupport.deriveIRms(col1: [.infinity, -.infinity], col9: [10.0, 10.0], averagingRows: 20) == nil)
        #expect(ZurichLVMParserSupport.deriveIRms(col1: [1.0], col9: [10.0], averagingRows: 0) == nil)
        #expect(ZurichLVMParserSupport.deriveIRms(col1: [1.0], col9: [10.0], averagingRows: -5) == nil)
    }

    @Test("deriveIRms handles mismatched column lengths without out-of-bounds access")
    func deriveIRmsMismatchedLengths() {
        let result = ZurichLVMParserSupport.deriveIRms(col1: [2.0, 4.0, 8.0], col9: [100.0], averagingRows: 20)
        #expect(result == 0.02)
    }

    // MARK: - mapLoadError

    @Test("mapLoadError preserves markerNotFound path and noDataRows URL")
    func mapLoadErrorPreservesPayload() {
        enum DummyError: Error, Equatable {
            case marker(String)
            case empty(URL)
        }
        let url = URL(fileURLWithPath: "/tmp/test.lvm")

        let mappedMarker = ZurichLVMParserSupport.mapLoadError(
            .markerNotFound(url.path),
            markerNotFound: DummyError.marker,
            noDataRows: DummyError.empty
        )
        let mappedEmpty = ZurichLVMParserSupport.mapLoadError(
            .noDataRows(url),
            markerNotFound: DummyError.marker,
            noDataRows: DummyError.empty
        )

        #expect(mappedMarker == .marker(url.path))
        #expect(mappedEmpty == .empty(url))
    }

    // MARK: - parseTemperatureToken

    @Test("parseTemperatureToken matches bare Kelvin tokens and enforces its word boundaries")
    func parseTemperatureTokenCases() {
        #expect(ZurichLVMParserSupport.parseTemperatureToken(stem: "80K") == 80.0)
        #expect(ZurichLVMParserSupport.parseTemperatureToken(stem: "sample_170K_xy") == 170.0)
        #expect(ZurichLVMParserSupport.parseTemperatureToken(stem: "sweep 4.999 k") == 4.999)
        #expect(ZurichLVMParserSupport.parseTemperatureToken(stem: "no_temp_here") == nil)
        #expect(ZurichLVMParserSupport.parseTemperatureToken(stem: "sample_100mK") == nil)
        // Requires a start/end or `_`/whitespace boundary after `K`, unlike ThreeOmega's `T_` pattern.
        #expect(ZurichLVMParserSupport.parseTemperatureToken(stem: "sample_T_5Krun") == nil)
    }

    // MARK: - Cross-parser parity & temperature separation

    @Test("ThreeOmega and XY Rotation derive identical I_rms on the same LVM file")
    func threeOmegaAndXYRotationIRmsParity() throws {
        let rows = (0..<25).map { i -> String in
            let col1 = 0.001 + Double(i) * 1e-6
            let col5 = 0.02
            let col9 = 100.0
            return "\(Double(i))\t\(col1)\t0.001\t0.01\t5.7\t\(col5)\t0.002\t0.02\t5.7\t\(col9)"
        }
        let url = try writeLVM(stem: "parity_80K", rows: rows)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let threeOmega = try ThreeOmegaLVMParser().parse(fileURL: url, temperatureOverride: 80.0, kindOverride: .fieldSweep)
        let xy = try XYRotationLVMParser().parse(fileURL: url, temperatureOverride: 80.0)
        let rxy = try #require(xy.resistanceXY?.first)
        let xyDerivedIRms = 0.02 / rxy

        #expect(abs(threeOmega.iRms - xyDerivedIRms) < 1e-12)
    }

    @Test("ThreeOmega keeps T_ prefix temperature parsing separate from IV and XY Rotation")
    func temperaturePrefixStaysSeparate() throws {
        let rows10 = ["0\t0.001\t0.001\t0.01\t5.7\t0.02\t0.002\t0.02\t5.7\t100"]
        let rows11 = ["0\t0.001\t0.001\t0.01\t5.7\t0.02\t0.002\t0.02\t5.7\t100\t317"]

        let tPrefixed10 = try writeLVM(stem: "sample_T_5Krun", rows: rows10)
        let tPrefixed11 = try writeLVM(stem: "sample_T_5Krun", rows: rows11)
        let bare10 = try writeLVM(stem: "sample_80K", rows: rows10)
        let bare11 = try writeLVM(stem: "sample_80K", rows: rows11)
        defer {
            for url in [tPrefixed10, tPrefixed11, bare10, bare11] {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            }
        }

        // ThreeOmega accepts T_5Krun (no trailing boundary needed) and rejects bare 80K.
        let threeOmegaFile = try ThreeOmegaLVMParser().parse(fileURL: tPrefixed10, kindOverride: .fieldSweep)
        #expect(threeOmegaFile.temperatureK == 5.0)
        #expect(throws: ThreeOmegaLVMParser.ParseError.self) {
            try ThreeOmegaLVMParser().parse(fileURL: bare10, kindOverride: .fieldSweep)
        }

        // XY Rotation and IV accept bare 80K and reject T_5Krun.
        let xySweep = try XYRotationLVMParser().parse(fileURL: bare10)
        #expect(xySweep.temperatureK == 80.0)
        #expect(throws: XYRotationLVMParser.ParseError.self) {
            try XYRotationLVMParser().parse(fileURL: tPrefixed10)
        }

        let ivSweep = try IVLVMParser().parse(fileURL: bare11)
        #expect(ivSweep.temperatureK == 80.0)
        #expect(throws: IVLVMParser.ParseError.self) {
            try IVLVMParser().parse(fileURL: tPrefixed11)
        }
    }
}
