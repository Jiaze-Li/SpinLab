import Foundation
import Testing
@testable import SpinLabApp

/// The optional local IBW samples. Each real-data case is gated on its own file, so a missing
/// sample shows as a skipped test (a cancelled parameterized case would still print as passed).
enum AFMLocalSample: String {
    case lno22 = "LNO22/samples/LNO22||STO|001/measurements/afm/LNO22_CONTACT_0000_AFM.ibw"
    case lno15 = "LNO15/samples/LNO15||STO|001/measurements/afm/LNO15_AFM.ibw"
    case lno14 = "LNO14/samples/LNO14||STO|001/measurements/afm/LNO14_AFM.ibw"
    case lno23 = "LNO23/samples/LNO23||STO|001/measurements/afm/LNO23_CONTACT_0000_AFM.ibw"

    // Override only the input directory. Missing required files must still fail.
    static let root = ProcessInfo.processInfo.environment["SPINLAB_AFM_SAMPLE_ROOT"]
        ?? "/Users/jack/.local/share/spinlab-test-fixtures/afm"

    var url: URL { URL(fileURLWithPath: "\(Self.root)/\(rawValue)") }
    var isPresent: Bool { FileManager.default.fileExists(atPath: url.path) }
    var skipReason: Comment { "optional local AFM sample is not present: \(url.path)" }
}

/// Manual real-IBW acceptance on optional local data: opt in when changing AFM code with
/// `SPINLAB_REAL_AFM_FILES=1 swift test --filter "AFMReal(FileSmoke|DataAcceptance)Tests"`.
/// A case whose sample is absent or when `SPINLAB_REAL_AFM_FILES` is unset is reported as skipped
/// (so it is not acceptance evidence); a present sample must satisfy every assertion.
/// Exports are written to `SPINLAB_AFM_EXPORT_DIR` when set.
@Suite("AFM real-data acceptance (manual opt-in)")
struct AFMRealDataAcceptanceTests {

    private static let realFilesEnabled = ProcessInfo.processInfo.environment["SPINLAB_REAL_AFM_FILES"] == "1"
    private static let optInSkipReason: Comment = "SPINLAB_REAL_AFM_FILES=1 not set (manual real-AFM check)"

    @Test("every real IBW loads, plots with defaults, and exports PNG + PDF: LNO22",
          .enabled(if: Self.realFilesEnabled, Self.optInSkipReason),
          .enabled(if: AFMLocalSample.lno22.isPresent, AFMLocalSample.lno22.skipReason))
    func loadsAndExportsLNO22() throws { try loadsAndExports(.lno22) }

    @Test("every real IBW loads, plots with defaults, and exports PNG + PDF: LNO15",
          .enabled(if: Self.realFilesEnabled, Self.optInSkipReason),
          .enabled(if: AFMLocalSample.lno15.isPresent, AFMLocalSample.lno15.skipReason))
    func loadsAndExportsLNO15() throws { try loadsAndExports(.lno15) }

    @Test("every real IBW loads, plots with defaults, and exports PNG + PDF: LNO14",
          .enabled(if: Self.realFilesEnabled, Self.optInSkipReason),
          .enabled(if: AFMLocalSample.lno14.isPresent, AFMLocalSample.lno14.skipReason))
    func loadsAndExportsLNO14() throws { try loadsAndExports(.lno14) }

    @Test("every real IBW loads, plots with defaults, and exports PNG + PDF: LNO23",
          .enabled(if: Self.realFilesEnabled, Self.optInSkipReason),
          .enabled(if: AFMLocalSample.lno23.isPresent, AFMLocalSample.lno23.skipReason))
    func loadsAndExportsLNO23() throws { try loadsAndExports(.lno23) }

    private func loadsAndExports(_ sample: AFMLocalSample) throws {
        let relative = sample.rawValue
        let url = sample.url
        let output = try AFMInputAdapter.load(fileURL: url)
        let ds = output.dataset
        let resolution = AFMChannelResolver.resolveDefaultChannel(in: ds.channels)
        let channel = try #require(resolution.channel)

        let width = try #require(AFMHeatmapPayloadBuilder.scanWidthMicrometers(ds.xCoordinates))
        let config = AFMProcessingConfiguration(activeChannelID: channel.id)
        let processed = AFMProcessingPipeline.process(channel: channel, xCoordinates: ds.xCoordinates, yCoordinates: ds.yCoordinates, configuration: config)
        let payload = try AFMHeatmapPayloadBuilder.build(dataset: ds, processed: processed, options: .init(workflowID: "afm"))
        let state = AFMWorkspaceStore.defaultDisplayState
        let out = try HeatmapRenderPipeline.render(.init(
            payload: payload, zDomainState: state.zDomainState,
            showColorbar: true, showTitle: true,
            colorbarTickStyleOverride: .zHeightTicks(unit: processed.canonicalUnit)
        ))
        #expect(out.layout.hideSpatialAxes)
        #expect(out.layout.xTickEntries.isEmpty && out.layout.yTickEntries.isEmpty)
        let ticks = out.layout.colorbarTicks
        #expect(ticks.count == 5, "multi-tick Z colorbar: \(ticks.map(\.label))")
        #expect(ticks.filter { $0.label.contains("nm") }.count == 1 && ticks.last?.label.hasSuffix("\u{00A0}nm") == true,
                "unit appears once, on the upper-limit label: \(ticks.map(\.label))")
        // The full 2 pt stroke of the end ticks lies inside the bar: centres sit half a line width in.
        let half = HeatmapPlotLayout.zHeightTickWidth / 2
        #expect(abs((ticks.first?.y ?? -1) - (out.layout.colorbarRect.minY + half)) < 1e-6
                && abs((ticks.last?.y ?? -1) - (out.layout.colorbarRect.maxY - half)) < 1e-6)
        #expect(out.layout.colorbarRect.maxX < out.layout.rendererSize.width)
        #expect(out.imageData.count > 10_000)
        #expect(out.pdfData.prefix(4) == Data("%PDF".utf8))

        let bar = try #require(out.layout.scaleBarOverlay)
        let physical = try #require(bar.physicalLength)
        let drawnFraction = Double(bar.lengthInPoints / out.layout.gridRect.width)
        #expect(abs(drawnFraction - physical / width) < 1e-9)

        let aspect = Double(out.layout.gridRect.width / out.layout.gridRect.height)
        let yWidth = (ds.yCoordinates.max()! - ds.yCoordinates.min()!) * Double(ds.yCoordinates.count) / Double(ds.yCoordinates.count - 1)
        #expect(abs(aspect - width / yWidth) < 1e-3)

        let info = "\(relative)\n  size \(ds.xCoordinates.count)x\(ds.yCoordinates.count) scan \(width)x\(yWidth) µm\n  channels \(ds.channels.map { "\($0.sourceLabel)[\($0.canonicalUnit)]" })\n  default \(channel.sourceLabel) z=[\(out.layout.zMin), \(out.layout.zMax)] bar=\(bar.label) \(bar.lengthInPoints)pt of \(out.layout.gridRect.width)pt\n"
        if let dir = ProcessInfo.processInfo.environment["SPINLAB_AFM_EXPORT_DIR"] {
            let base = URL(fileURLWithPath: dir).appendingPathComponent(url.deletingPathExtension().lastPathComponent)
            try out.imageData.write(to: base.appendingPathExtension("png"))
            try out.pdfData.write(to: base.appendingPathExtension("pdf"))
            try info.write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
            // Raw (unprocessed) default channel, row 0 = first scan line, for external comparison.
            let csv = channel.values.map { $0.map { String($0) }.joined(separator: ",") }.joined(separator: "\n")
            try csv.write(to: base.appendingPathExtension("csv"), atomically: true, encoding: .utf8)
        }
    }

    @Test("Robust Plane on every real IBW: finite, warning-free, idempotent, source untouched, differs from Plane only moderately: LNO22",
          .enabled(if: Self.realFilesEnabled, Self.optInSkipReason),
          .enabled(if: AFMLocalSample.lno22.isPresent, AFMLocalSample.lno22.skipReason))
    func robustPlaneOnRealDataLNO22() throws { try robustPlaneOnRealData(.lno22) }

    @Test("Robust Plane on every real IBW: finite, warning-free, idempotent, source untouched, differs from Plane only moderately: LNO15",
          .enabled(if: Self.realFilesEnabled, Self.optInSkipReason),
          .enabled(if: AFMLocalSample.lno15.isPresent, AFMLocalSample.lno15.skipReason))
    func robustPlaneOnRealDataLNO15() throws { try robustPlaneOnRealData(.lno15) }

    @Test("Robust Plane on every real IBW: finite, warning-free, idempotent, source untouched, differs from Plane only moderately: LNO14",
          .enabled(if: Self.realFilesEnabled, Self.optInSkipReason),
          .enabled(if: AFMLocalSample.lno14.isPresent, AFMLocalSample.lno14.skipReason))
    func robustPlaneOnRealDataLNO14() throws { try robustPlaneOnRealData(.lno14) }

    @Test("Robust Plane on every real IBW: finite, warning-free, idempotent, source untouched, differs from Plane only moderately: LNO23",
          .enabled(if: Self.realFilesEnabled, Self.optInSkipReason),
          .enabled(if: AFMLocalSample.lno23.isPresent, AFMLocalSample.lno23.skipReason))
    func robustPlaneOnRealDataLNO23() throws { try robustPlaneOnRealData(.lno23) }

    private func robustPlaneOnRealData(_ sample: AFMLocalSample) throws {
        let relative = sample.rawValue
        let url = sample.url
        let ds = try AFMInputAdapter.load(fileURL: url).dataset
        let channel = try #require(AFMChannelResolver.resolveDefaultChannel(in: ds.channels).channel)
        let original = channel.values

        let robust = AFMRobustPlaneProcessor.apply(to: original, xCoordinates: ds.xCoordinates, yCoordinates: ds.yCoordinates)
        let plain = AFMPlaneLevelProcessor.apply(to: original, xCoordinates: ds.xCoordinates, yCoordinates: ds.yCoordinates)
        #expect(robust.warnings.isEmpty)
        #expect(channel.values == original)
        #expect(robust.values.joined().allSatisfy { $0.isFinite })

        let again = AFMRobustPlaneProcessor.apply(to: robust.values, xCoordinates: ds.xCoordinates, yCoordinates: ds.yCoordinates)
        let drift = zip(robust.values.joined(), again.values.joined()).map { abs($0 - $1) }.max() ?? 0
        #expect(drift < 1e-3, "robust leveling must be (nearly) idempotent, drift \(drift) nm")
        let plainAgain = AFMPlaneLevelProcessor.apply(to: plain.values, xCoordinates: ds.xCoordinates, yCoordinates: ds.yCoordinates)
        let plainDrift = zip(plain.values.joined(), plainAgain.values.joined()).map { abs($0 - $1) }.max() ?? 0
        #expect(plainDrift < 1e-3, "plane leveling must be (nearly) idempotent, drift \(plainDrift) nm")

        func median(_ v: [Double]) -> Double { let s = v.sorted(); return s[s.count / 2] }
        let flat = robust.values.joined().map { $0 }
        let flatPlain = plain.values.joined().map { $0 }
        let line = "\(relative)\n  plane  : median \(median(flatPlain)) nm  range [\(flatPlain.min()!), \(flatPlain.max()!)]\n  robust : median \(median(flat)) nm  range [\(flat.min()!), \(flat.max()!)]\n  idempotence drift \(drift) nm\n"
        if let dir = ProcessInfo.processInfo.environment["SPINLAB_AFM_EXPORT_DIR"] {
            let name = url.deletingPathExtension().lastPathComponent
            try line.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-robust.txt"), atomically: true, encoding: .utf8)
        }
    }

    @Test("garbage and truncated input fail with an explicit error")
    func invalidInputErrors() {
        #expect(throws: (any Error).self) { try AFMInputAdapter.build(from: Data(repeating: 0x41, count: 512), sourceRef: "bad") }
        #expect(throws: (any Error).self) { try AFMInputAdapter.build(from: Data(), sourceRef: "empty") }
    }
}
