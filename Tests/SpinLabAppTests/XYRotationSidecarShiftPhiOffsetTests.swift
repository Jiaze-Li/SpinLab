import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("XY Rotation Sidecar Shift → φ Offset", .serialized)
struct XYRotationSidecarShiftPhiOffsetTests {

    private func makeLVMFixture(at url: URL, rows: [(angle: Double, rxx: Double, rxy: Double)]) throws {
        var lines = [
            "Position\t1st X\t1st Y\t1st R\t1st Theta\t2nd X\t2nd Y\t2nd R\t2nd Theta\t1st R_H\tFrequency_after is zurich",
            "",
            "Tableau:"
        ]
        for row in rows {
            // col0=Position, col1=1st X (V1w_X), col5=2nd X (V2w_X -> Rxy), col9=1st R_H (Rxx).
            // Setting col1 == col9 yields iRms == 1.0, so Rxx == row.rxx and Rxy == row.rxy.
            lines.append(
                "\(row.angle)\t\(row.rxx)\t0.0\t\(row.rxx)\t0.0\t\(row.rxy)\t0.0\t0.0\t0.0\t\(row.rxx)\t317.0"
            )
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func makeDATFixture(at url: URL, rows: [(angle: Double, rxx: Double, rxy: Double)]) throws {
        var lines = [
            "[Header]",
            "FILEOPENTIME,01/01/2026",
            "",
            "[Data]",
            "Comment,Sample Position (deg),Bridge 2 Resistance (Ohms),Bridge 3 Resistance (Ohms)"
        ]
        for row in rows {
            lines.append(",\(row.angle),\(row.rxx),\(row.rxy)")
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func makeHit(fileURL: URL, shift: String?) -> WorkflowMeasurementSearchHit {
        var conditions: [String: String] = [
            "device": "0deg",
            "temperature": "80 K"
        ]
        if let shift {
            conditions["shift"] = shift
        }
        return WorkflowMeasurementSearchHit(
            sidecarPath: fileURL.appendingPathExtension("spinlab.json").path,
            measurementFilePath: fileURL.path,
            sourceFilePath: fileURL.path,
            workflowID: "xy",
            workflowDisplayName: "XY Rotation",
            workflowCanonicalID: "xyRotation",
            batchID: "B1",
            sampleKey: "SK-XY-1",
            sampleSubstrate: "S1",
            conditions: conditions,
            channels: ["1st"],
            appliedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    private func waitUntil(
        timeoutMS: UInt64 = 30_000,
        condition: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(timeoutMS)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return await condition()
    }

    private func matchesExpectedXY(
        series: WorkbenchPlotSeries,
        expected: [(x: Double, y: Double)]
    ) -> Bool {
        guard series.x.count == expected.count, series.y.count == expected.count else { return false }
        for (i, exp) in expected.enumerated() {
            if abs(series.x[i] - exp.x) > 1e-9 || abs(series.y[i] - exp.y) > 1e-9 {
                return false
            }
        }
        return true
    }

    @MainActor
    @Test("Sidecar shift initializes defaultPhiOffset, rebases (ang - shift) mod 360, and yields to manual override")
    func sidecarShiftAndManualOverrideThroughWorkspaceStore() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "SpinLab_XYShift_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Known angles spanning <= 270° so periodic ghost points (>300° span) do not alter point count.
        let rows: [(angle: Double, rxx: Double, rxy: Double)] = [
            (0,   10.0, 1.0),
            (90,  20.0, 2.0),
            (180, 30.0, 3.0),
            (270, 40.0, 4.0)
        ]
        let lvmURL = tempRoot.appending(path: "xy_80K_shift90.lvm")
        try makeLVMFixture(at: lvmURL, rows: rows)

        let hit = makeHit(fileURL: lvmURL, shift: "90shift")
        let snapshot = WorkbenchSelectedHitsSnapshot(
            workflowID: .xyRotation,
            queryText: "",
            selectedIDs: [hit.id],
            selectedHits: [hit],
            sourceHitCount: 1,
            selectionSource: .canonicalSnapshot
        )

        let store = XYRotationWorkspaceStore(workflowID: WorkflowKey.xyRotation.rawValue)
        store.runAnalysis(selectedHitsSnapshot: snapshot)

        let analyzed = await waitUntil {
            await MainActor.run { !store.isAnalyzing && store.ingestionResult != nil && store.activeChartPNG != nil }
        }
        #expect(analyzed, "XY analysis and initial render should complete")

        let sweep = try #require(store.ingestionResult?.sweeps.first)
        #expect(sweep.defaultPhiOffset == 90.0)

        // With shift = 90: newAngle = (ang - 90) mod 360:
        // (0, 10) -> (270, 10), (90, 20) -> (0, 20), (180, 30) -> (90, 30), (270, 40) -> (180, 40)
        let expectedShift90Rxx: [(x: Double, y: Double)] = [
            (0, 20.0), (90, 30.0), (180, 40.0), (270, 10.0)
        ]
        let rxxSeries = try #require(store.tabs.output(for: .rxxVsPhi).manifestPayload?.series.first)
        #expect(matchesExpectedXY(series: rxxSeries, expected: expectedShift90Rxx))

        // Negative checks: lost shift (0), inverted sign (-90 -> +90), or doubled shift (180) must all fail.
        let lostShift: [(x: Double, y: Double)] = [(0, 10.0), (90, 20.0), (180, 30.0), (270, 40.0)]
        let invertedShift: [(x: Double, y: Double)] = [(0, 40.0), (90, 10.0), (180, 20.0), (270, 30.0)]
        let doubledShift: [(x: Double, y: Double)] = [(0, 30.0), (90, 40.0), (180, 10.0), (270, 20.0)]
        #expect(!matchesExpectedXY(series: rxxSeries, expected: lostShift))
        #expect(!matchesExpectedXY(series: rxxSeries, expected: invertedShift))
        #expect(!matchesExpectedXY(series: rxxSeries, expected: doubledShift))

        // Check Rxy tab as well.
        let expectedShift90Rxy: [(x: Double, y: Double)] = [
            (0, 2.0), (90, 3.0), (180, 4.0), (270, 1.0)
        ]
        let rxySeries = try #require(store.tabs.output(for: .rxyVsPhi).manifestPayload?.series.first)
        #expect(matchesExpectedXY(series: rxySeries, expected: expectedShift90Rxy))

        // Manual override to 180 must replace defaultPhiOffset (not add 90 + 180).
        store.updatePhiOffset(sweepID: sweep.id, offset: 180.0)
        let rerendered = await waitUntil {
            await MainActor.run {
                guard let s = store.tabs.output(for: .rxxVsPhi).manifestPayload?.series.first else { return false }
                return self.matchesExpectedXY(series: s, expected: doubledShift)
            }
        }
        #expect(rerendered, "Manual phiOffsetOverride=180 should replace defaultPhiOffset=90 without double-applying")
        #expect(store.ingestionResult?.sweeps.first?.defaultPhiOffset == 90.0)
    }

    @Test("Missing sidecar shift defaults defaultPhiOffset to 0 and DAT ingestion applies nonzero shift")
    func missingShiftAndDATNonzeroShift() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "SpinLab_XYDATShift_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let rows: [(angle: Double, rxx: Double, rxy: Double)] = [
            (0,   100.0, 1.0),
            (30,  200.0, 2.0),
            (120, 300.0, 3.0),
            (210, 400.0, 4.0)
        ]
        let lvmNoShift = tempRoot.appending(path: "xy_noshift.lvm")
        let datShift30 = tempRoot.appending(path: "xy_shift30.dat")
        try makeLVMFixture(at: lvmNoShift, rows: rows)
        try makeDATFixture(at: datShift30, rows: rows)

        let lvmResult = IngestXYRotationSelectionsUseCase().execute(
            hits: [makeHit(fileURL: lvmNoShift, shift: nil)]
        )
        let lvmSweep = try #require(lvmResult.sweeps.first)
        #expect(lvmSweep.defaultPhiOffset == 0.0)

        let datResult = IngestXYRotationSelectionsUseCase().execute(
            hits: [makeHit(fileURL: datShift30, shift: "30shift")]
        )
        let datSweep = try #require(datResult.sweeps.first)
        #expect(datSweep.defaultPhiOffset == 30.0)

        let renderer = XYRotationPlotRenderer()
        let datPayload = try #require(renderer.makeRxxVsPhiPayload(sweeps: [datSweep], device: "0deg"))
        let datSeries = try #require(datPayload.series.first)
        // (0,100)->(330,100), (30,200)->(0,200), (120,300)->(90,300), (210,400)->(180,400)
        // Span = 330 > 300 triggers periodic extension (k = 2): head [-180, -30], tail [360, 450].
        let expected: [(x: Double, y: Double)] = [
            (-180, 400.0), (-30, 100.0), (0, 200.0), (90, 300.0), (180, 400.0), (330, 100.0), (360, 200.0), (450, 300.0)
        ]
        #expect(matchesExpectedXY(series: datSeries, expected: expected))
        let unshifted: [(x: Double, y: Double)] = [
            (0, 100.0), (30, 200.0), (120, 300.0), (210, 400.0)
        ]
        #expect(!matchesExpectedXY(series: datSeries, expected: unshifted))
    }
}
