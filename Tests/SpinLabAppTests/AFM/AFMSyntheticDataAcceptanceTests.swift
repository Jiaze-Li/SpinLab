import Foundation
import Testing
@testable import SpinLabApp

/// Deterministic synthetic `.ibw` acceptance tests covering the smoke, plot/export, and leveling checks that previously required local real AFM files.
@Suite("AFM synthetic-data acceptance")
struct AFMSyntheticDataAcceptanceTests {

    private static func writeTempIBW(_ data: Data, name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("afm-synthetic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private static func makeNonSquareScan(nX: Int = 128, nY: Int = 64, widthMicrometers: Double = 10, heightMicrometers: Double = 5) -> Data {
        func surface(low: Double, high: Double) -> [[Float]] {
            let raw: [[Double]] = (0..<nY).map { y in
                (0..<nX).map { x in
                    let tilt = Double(x) / Double(nX) + 0.6 * Double(y) / Double(nY)
                    let waves = 0.35 * sin(Double(x) * 0.5) * cos(Double(y) * 0.6)
                    let grains = 0.04 * Double((x * 7 + y * 13) % 11)
                    return tilt + waves + grains
                }
            }
            let flat = raw.joined()
            let least = flat.min()!
            let span = flat.max()! - least
            return raw.map { row in row.map { Float((low + ($0 - least) / span * (high - low)) * 1e-9) } }
        }
        return IBWFixtureBuilder.build(
            waveName: "NonSquareScan",
            nX: nX,
            nY: nY,
            channels: [
                .init(label: "HeightRetrace", semanticType: "Height", values: surface(low: -1.5, high: 4.5), planefit: "Flatten 1", planefitOrder: -1, flattenOrder: 1),
                .init(label: "DeflectionRetrace", semanticType: "Deflection", values: surface(low: -0.5, high: 0.5)),
                .init(label: "ZSensorRetrace", semanticType: "ZSensor", values: surface(low: -6, high: 10)),
            ],
            xScale: (widthMicrometers * 1e-6) / Double(nX - 1),
            yScale: (heightMicrometers * 1e-6) / Double(nY - 1)
        )
    }

    private static func makeOutlierSpikeScan(pixels n: Int = 64) -> Data {
        func surfaceWithSpikes(low: Double, high: Double) -> [[Float]] {
            var values = (0..<n).map { y in
                (0..<n).map { x -> Float in
                    let tilt = 2.0 * Double(x) / Double(n) - 1.5 * Double(y) / Double(n)
                    let wave = 0.1 * sin(Double(x) * 0.4) * cos(Double(y) * 0.4)
                    return Float((tilt + wave) * 1e-9)
                }
            }
            // Add localized island/spike outliers so robust plane differs meaningfully from ordinary plane leveling.
            for y in 42..<54 {
                for x in 42..<54 {
                    values[y][x] += Float((high - low) * 1e-9)
                }
            }
            values[10][12] += Float((high - low) * 1.5e-9)
            values[20][8] -= Float((high - low) * 1.2e-9)
            return values
        }
        return IBWFixtureBuilder.build(
            waveName: "OutlierScan",
            nX: n,
            nY: n,
            channels: [
                .init(label: "HeightRetrace", semanticType: "Height", values: surfaceWithSpikes(low: -2, high: 6), planefit: "Flatten 1", planefitOrder: -1, flattenOrder: 1),
                .init(label: "DeflectionRetrace", semanticType: "Deflection", values: surfaceWithSpikes(low: -1, high: 1)),
                .init(label: "ZSensorRetrace", semanticType: "ZSensor", values: surfaceWithSpikes(low: -5, high: 10)),
            ],
            xScale: 20e-6 / Double(n - 1),
            yScale: 20e-6 / Double(n - 1)
        )
    }

    @Test("synthetic 256×256×3 Asylum scan parses as ~20µm×20µm, defaulting to Height with provenance")
    func representativeSyntheticScanSmoke() throws {
        let url = try Self.writeTempIBW(IBWFixtureBuilder.asylumScan(pixels: 256, low: -2, high: 6), name: "Smoke.ibw")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let output = try AFMInputAdapter.load(fileURL: url)
        let dataset = output.dataset

        #expect(dataset.xCoordinates.count == 256)
        #expect(dataset.yCoordinates.count == 256)
        #expect(dataset.channels.count == 3)

        let labels = Set(dataset.channels.map(\.sourceLabel))
        #expect(labels == ["HeightRetrace", "DeflectionRetrace", "ZSensorRetrace"])

        let xSpan = dataset.xCoordinates.last! - dataset.xCoordinates.first!
        let ySpan = dataset.yCoordinates.last! - dataset.yCoordinates.first!
        #expect(abs(xSpan - 20.0) < 0.1, "expected ~20 µm fast-scan span, got \(xSpan)")
        #expect(abs(ySpan - 20.0) < 0.1, "expected ~20 µm slow-scan span, got \(ySpan)")

        let resolution = AFMChannelResolver.resolveDefaultChannel(in: dataset.channels)
        #expect(resolution.channel?.sourceLabel == "HeightRetrace")
        #expect(resolution.warning == nil)

        let height = try #require(dataset.channels.first { $0.sourceLabel == "HeightRetrace" })
        #expect(height.canonicalUnit == "nm")
        #expect(height.provenance.planefit != nil, "source Planefit/Flatten provenance should be traceable")
        #expect(dataset.sourceMetadata.sourceWidth == 256)
        #expect(dataset.sourceMetadata.sourceHeight == 256)
    }

    @Test("synthetic square 256×256 IBW loads, plots with defaults, and exports PNG + PDF")
    func loadsAndExportsSquareScan() throws {
        try assertLoadsAndExports(IBWFixtureBuilder.asylumScan(pixels: 256, low: -2, high: 6), name: "Square.ibw")
    }

    @Test("synthetic non-square 128×64 IBW loads, plots with defaults, and exports PNG + PDF")
    func loadsAndExportsNonSquareScan() throws {
        try assertLoadsAndExports(Self.makeNonSquareScan(), name: "NonSquare.ibw")
    }

    private func assertLoadsAndExports(_ data: Data, name: String) throws {
        let url = try Self.writeTempIBW(data, name: name)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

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
    }

    @Test("Robust Plane on tilted wave/grain synthetic scan: finite, warning-free, idempotent, source untouched")
    func robustPlaneOnTiltedWaveScan() throws {
        try assertRobustPlane(IBWFixtureBuilder.asylumScan(pixels: 64, low: -2, high: 6), name: "Tilted.ibw")
    }

    @Test("Robust Plane on outlier-spike synthetic scan: finite, warning-free, idempotent, differs from Plane")
    func robustPlaneOnOutlierSpikeScan() throws {
        let (plain, robust) = try assertRobustPlane(Self.makeOutlierSpikeScan(), name: "Outlier.ibw")
        let maxDiff = zip(plain.values.joined(), robust.values.joined()).map { abs($0 - $1) }.max() ?? 0
        #expect(maxDiff > 1e-3, "robust plane should resist localized outlier islands differently from ordinary plane leveling")
    }

    @discardableResult
    private func assertRobustPlane(_ data: Data, name: String) throws -> (AFMPlaneLevelProcessor.Result, AFMPlaneLevelProcessor.Result) {
        let url = try Self.writeTempIBW(data, name: name)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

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
        return (plain, robust)
    }
}
