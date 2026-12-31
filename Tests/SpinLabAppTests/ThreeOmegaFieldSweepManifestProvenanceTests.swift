import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

@Suite("3ω Field-Sweep Manifest Provenance", .serialized)
struct ThreeOmegaFieldSweepManifestProvenanceTests {

    private static let fixtureURL: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "TestData/ThreeOmega/3w_0deg_T_4.999 K_Iac_0.001000 A.lvm")
    }()

    private func makeScaledLVMContent(scale: Double) throws -> String {
        let raw = try String(contentsOf: Self.fixtureURL, encoding: .utf8)
        let lines = raw.components(separatedBy: .newlines)
        var inTableau = false
        var out: [String] = []
        out.reserveCapacity(lines.count)
        for line in lines {
            if line.trimmingCharacters(in: .whitespacesAndNewlines) == "Tableau:" {
                inTableau = true
                out.append(line)
                continue
            }
            if inTableau {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    out.append(line)
                    continue
                }
                let cols = line.components(separatedBy: "\t")
                if cols.count >= 10,
                   let v1x = Double(cols[1].trimmingCharacters(in: .whitespaces)),
                   let v3x = Double(cols[5].trimmingCharacters(in: .whitespaces)) {
                    var mutable = cols
                    mutable[1] = String(format: "%.10f", v1x * scale)
                    mutable[5] = String(format: "%.10f", v3x * scale)
                    out.append(mutable.joined(separator: "\t"))
                    continue
                }
            }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    private func makeHit(
        sampleKey: String,
        device: String = "0deg",
        temperature: String,
        fileURL: URL
    ) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: fileURL.appendingPathExtension("spinlab.json").path,
            measurementFilePath: fileURL.path,
            sourceFilePath: fileURL.path,
            workflowID: "3w",
            workflowDisplayName: "3w",
            workflowCanonicalID: "threeOmega",
            batchID: "B1",
            sampleKey: sampleKey,
            sampleSubstrate: "S1",
            conditions: [
                "device": device,
                "temperature": temperature,
                "current": "0.001 A"
            ],
            channels: ["1st", "2nd"],
            appliedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    /// At least 30 s on an idle main actor; see `MainActorPolling` for why it is not a deadline.
    @MainActor
    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        await MainActorPolling.wait(polls: 1_200, interval: .milliseconds(25), until: condition)
    }

    private func verifyManifestPayloadMatchesSweeps(
        _ payload: WorkbenchPlotPayload,
        sweeps: [ThreeOmegaFieldSweepResult],
        yValues: KeyPath<ThreeOmegaFieldSweepResult, [Double]>
    ) -> Bool {
        guard payload.series.count == sweeps.count else { return false }

        let bySource = Dictionary(uniqueKeysWithValues: sweeps.compactMap { sweep -> (String, ThreeOmegaFieldSweepResult)? in
            guard let path = sweep.sourceFilePath else { return nil }
            return (path, sweep)
        })

        for series in payload.series {
            guard let sourceRef = series.sourceRef,
                  let matched = bySource[sourceRef],
                  series.sampleID == matched.sampleID,
                  let identityKey = series.metadata["seriesIdentityKey"],
                  !identityKey.isEmpty else {
                return false
            }
            let expectedY = matched[keyPath: yValues]
            guard series.y.count == expectedY.count else { return false }
            for (actual, expected) in zip(series.y, expectedY) {
                if abs(actual - expected) > 1e-12 {
                    return false
                }
            }
        }
        return true
    }


    @MainActor
    @Test("3ω field-sweep 1ω and 3ω preserve selected unstacked/unhidden manifest provenance after rerender")
    func manifestPreservesSelectedProvenanceAcrossRerender() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "SpinLab_3wManifestProv_\(UUID().uuidString)")
        let inputDir = tempRoot.appending(path: "inputs")
        let libraryDir = tempRoot.appending(path: "library")
        try FileManager.default.createDirectory(at: inputDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileA = inputDir.appending(path: "3w_0deg_T_5 K_Iac_0.001 A.lvm")
        let fileB = inputDir.appending(path: "3w_0deg_T_50 K_Iac_0.001 A.lvm")
        let fileUnselected = inputDir.appending(path: "3w_0deg_T_120 K_Iac_0.001 A.lvm")

        try makeScaledLVMContent(scale: 1.0).write(to: fileA, atomically: true, encoding: .utf8)
        try makeScaledLVMContent(scale: 3.0).write(to: fileB, atomically: true, encoding: .utf8)
        try makeScaledLVMContent(scale: 9.0).write(to: fileUnselected, atomically: true, encoding: .utf8)

        let hitA = makeHit(sampleKey: "SK-3W-A", temperature: "5 K", fileURL: fileA)
        let hitB = makeHit(sampleKey: "SK-3W-B", temperature: "50 K", fileURL: fileB)
        let snapshot = WorkbenchSelectedHitsSnapshot(
            selectedHits: [hitA, hitB]
        )

        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.lastLibraryRootPath = libraryDir.path
        store.runAnalysis(selectedHitsSnapshot: snapshot)

        let analyzed = await waitUntil { !store.isAnalyzing && store.ingestionResult != nil }
        #expect(analyzed, "3ω analysis should complete")
        let sweeps = try #require(store.ingestionResult?.fieldSweeps)
        #expect(sweeps.count == 2)



        for (tab, yKeyPath, expectedTabKey) in [
            (ThreeOmegaWorkbenchTab.fieldSweep1omega, \ThreeOmegaFieldSweepResult.r1omega, ThreeOmegaWorkbenchTab.fieldSweep1omega.stableKey),
            (ThreeOmegaWorkbenchTab.fieldSweep3omega, \ThreeOmegaFieldSweepResult.r3omega, ThreeOmegaWorkbenchTab.fieldSweep3omega.stableKey)
        ] {
            store.tabs.activeTab = tab
            store.rerenderForStyleChange()
            let readyBeforeHide = await waitUntil { store.activeImageData != nil && store.activeChartManifestPayload != nil }
            #expect(readyBeforeHide, "Tab \(tab) should render before hide")

            // Hide the first series on display; manifest must still retain both selected sweeps unhidden & unstacked.
            let model = try #require(store.tabs.output(for: tab).seriesControlModel)
            let hiddenKey = try #require(model.items.first?.id)
            store.updateSeriesVisibility(identityKey: hiddenKey, isVisible: false)
            store.rerenderForStyleChange()

            let rerenderedAfterHide = await waitUntil {
                store.tabs.output(for: tab).displayPayload?.series.count == 1
                    && store.activeImageData != nil
            }
            #expect(rerenderedAfterHide, "Tab \(tab) display payload should drop hidden series after rerender")

            let manifestPayload = try #require(store.activeChartManifestPayload)
            #expect(
                verifyManifestPayloadMatchesSweeps(manifestPayload, sweeps: sweeps, yValues: yKeyPath),
                "Manifest payload for \(tab) must retain both selected unstacked/unhidden sweeps"
            )

            // Negative discriminating checks on manifestPayload:
            // 1) Wrong sourceRef (unselected file) must fail.
            var wrongSourcePayload = manifestPayload
            wrongSourcePayload.series[0].sourceRef = fileUnselected.path
            #expect(
                !verifyManifestPayloadMatchesSweeps(wrongSourcePayload, sweeps: sweeps, yValues: yKeyPath),
                "Negative check: wrong sourceRef must fail provenance verification"
            )

            // 2) Display-filtered payload (missing hidden series) must fail.
            let displayFilteredPayload = try #require(store.tabs.output(for: tab).displayPayload)
            #expect(
                !verifyManifestPayloadMatchesSweeps(displayFilteredPayload, sweeps: sweeps, yValues: yKeyPath),
                "Negative check: display-filtered payload must fail provenance verification"
            )

            #expect(manifestPayload.semanticParams["tabKey"] == expectedTabKey)
            #expect(manifestPayload.semanticParams["device"] == "0deg")
        }
    }

    @MainActor
    @Test("3ω field-sweep 1ω and 3ω angleSweep mode preserves deviceMode and devices semanticParams after rerender")
    func manifestPreservesAngleSweepSemanticParamsAcrossRerender() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "SpinLab_3wAngleSweepProv_\(UUID().uuidString)")
        let inputDir = tempRoot.appending(path: "inputs")
        let libraryDir = tempRoot.appending(path: "library")
        try FileManager.default.createDirectory(at: inputDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let file0 = inputDir.appending(path: "3w_0deg_T_5 K_Iac_0.001 A.lvm")
        let file90 = inputDir.appending(path: "3w_90deg_T_50 K_Iac_0.001 A.lvm")
        let fileUnselected = inputDir.appending(path: "3w_45deg_T_120 K_Iac_0.001 A.lvm")

        try makeScaledLVMContent(scale: 1.0).write(to: file0, atomically: true, encoding: .utf8)
        try makeScaledLVMContent(scale: 2.5).write(to: file90, atomically: true, encoding: .utf8)
        try makeScaledLVMContent(scale: 7.0).write(to: fileUnselected, atomically: true, encoding: .utf8)

        let hit0 = makeHit(sampleKey: "SK-3W-0", device: "0deg", temperature: "5 K", fileURL: file0)
        let hit90 = makeHit(sampleKey: "SK-3W-90", device: "90deg", temperature: "50 K", fileURL: file90)
        let snapshot = WorkbenchSelectedHitsSnapshot(
            selectedHits: [hit0, hit90]
        )

        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.lastLibraryRootPath = libraryDir.path
        store.runAnalysis(selectedHitsSnapshot: snapshot)

        let analyzed = await waitUntil { !store.isAnalyzing && store.ingestionResult != nil }
        #expect(analyzed, "3ω angleSweep analysis should complete")
        let ingestion = try #require(store.ingestionResult)
        #expect(ingestion.deviceMode == "angleSweep")
        #expect(ingestion.devices == ["0deg", "90deg"])



        for (tab, yKeyPath, expectedTabKey) in [
            (ThreeOmegaWorkbenchTab.fieldSweep1omega, \ThreeOmegaFieldSweepResult.r1omega, ThreeOmegaWorkbenchTab.fieldSweep1omega.stableKey),
            (ThreeOmegaWorkbenchTab.fieldSweep3omega, \ThreeOmegaFieldSweepResult.r3omega, ThreeOmegaWorkbenchTab.fieldSweep3omega.stableKey)
        ] {
            store.tabs.activeTab = tab
            store.rerenderForStyleChange()
            let rendered = await waitUntil {
                store.activeImageData != nil
                    && store.activeChartManifestPayload?.semanticParams["deviceMode"] == "angleSweep"
            }
            #expect(rendered, "Tab \(tab) should rerender with angleSweep semanticParams")

            let manifestPayload = try #require(store.activeChartManifestPayload)
            #expect(verifyManifestPayloadMatchesSweeps(manifestPayload, sweeps: ingestion.fieldSweeps, yValues: yKeyPath))

            let sources = Set(manifestPayload.series.compactMap(\.sourceRef))
            #expect(sources == [file0.path, file90.path])
            #expect(!sources.contains(fileUnselected.path))
            #expect(manifestPayload.semanticParams["tabKey"] == expectedTabKey)
            #expect(manifestPayload.semanticParams["deviceMode"] == "angleSweep")
            #expect(manifestPayload.semanticParams["devices"] == "0deg,90deg")
            #expect(manifestPayload.semanticParams["device"] == nil)
        }
    }

    // MARK: - Only actual contributors are recorded

    /// A full up/down loop with saturating tails, so every metric (Hc, R_AHE, V3ω) is finite.
    private func writeSweep(_ url: URL, scale: Double) throws {
        let header = try String(contentsOf: Self.fixtureURL, encoding: .utf8)
            .components(separatedBy: "Tableau:")[0]
        let down = Array(stride(from: 50_000.0, through: -50_000.0, by: -500.0))
        let rows = (down.map { ($0, 1_000.0 * scale) } + down.reversed().map { ($0, -1_000.0 * scale) }).map { h, shift in
            let m = tanh((h + shift) / 3_000)
            return "\(h)\t\(1e-4 * scale * m)\t0\t0\t0\t\(2e-5 * scale * m)\t0\t0\t0\t\(0.1 * m)\t317"
        }
        try (header + "Tableau:\n" + rows.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
    }

    private func writeRT(_ url: URL, rxxAt10K: Double) throws -> URL {
        let header = try String(contentsOf: Self.fixtureURL, encoding: .utf8)
            .components(separatedBy: "Tableau:")[0]
        let rows = stride(from: 2.0, through: 120.0, by: 2.0).map { t in
            "\(t)\t0\t0\t0\t0\t0\t0\t0\t0\t\(rxxAt10K + t)\t0"
        }
        try (header + "Tableau:\n" + rows.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @MainActor
    private func activeInputs(_ store: ThreeOmegaWorkspaceStore, tab: ThreeOmegaWorkbenchTab) async throws -> (inputFiles: [String], semanticParams: [String: String]) {
        store.tabs.activeTab = tab
        store.tabs.setOutput(TabRenderOutput(), for: tab)
        store.rerenderForStyleChange()
        let rerendered = await waitUntil { store.activeImageData != nil }
        #expect(rerendered, "\(tab) should rerender")
        let chart = try #require(store.activeChartManifestPayload)
        let grouped = (chart.semanticParams["sourceFiles"] ?? "").split(separator: "\n").map(String.init)
        return (chart.series.compactMap(\.sourceRef) + grouped, chart.semanticParams)
    }

    @MainActor
    private func analyzeForScaling(
        _ store: ThreeOmegaWorkspaceStore, sweeps: [WorkflowMeasurementSearchHit], rt: WorkflowMeasurementSearchHit
    ) async {
        store.geometry = ThreeOmegaGeometry(lxx: 10, lxy: 5, dNm: 20)
        store.selectRTHit(rt)
        let rtReady = await waitUntil { store.cachedRTResult != nil }
        #expect(rtReady)
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
            selectedHits: sweeps))
        let ready = await waitUntil { !store.isAnalyzing && store.transportDerivedStatus == .ready }
        #expect(ready, "scaling should be ready: \(String(describing: store.transportDerivedStatus))")
    }

    @MainActor
    @Test("rejected selections are neither provenance nor owners, and Scaling records the RT it used")
    func derivedPlotsRecordActualContributors() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_3wContrib_\(UUID().uuidString)")
        let library = root.appending(path: "library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let bad = root.appending(path: "a_bad.lvm")
        try "not a measurement".write(to: bad, atomically: true, encoding: .utf8)
        var good: [WorkflowMeasurementSearchHit] = []
        for (t, scale) in [(10, 1.0), (50, 2.0), (100, 3.0)] {
            let url = root.appending(path: "3w_0deg_T_\(t) K_Iac_0.001 A.lvm")
            try writeSweep(url, scale: scale)
            good.append(makeHit(sampleKey: "SK-GOOD", temperature: "\(t) K", fileURL: url))
        }
        let rt1 = try writeRT(root.appending(path: "rt1.lvm"), rxxAt10K: 100)
        let rt2 = try writeRT(root.appending(path: "rt2.lvm"), rxxAt10K: 300)
        let files = good.map(\.measurementFilePath)

        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.lastLibraryRootPath = library.path
        await analyzeForScaling(
            store, sweeps: [makeHit(sampleKey: "SK-BAD", temperature: "5 K", fileURL: bad)] + good,
            rt: makeHit(sampleKey: "SK-GOOD", temperature: "5 K", fileURL: rt1))

        let hc = try await activeInputs(store, tab: .hcVsT)
        #expect(Set(hc.inputFiles) == Set(files))
        let scaling = try await activeInputs(store, tab: .scaling)
        #expect(Set(scaling.inputFiles) == Set(files + [rt1.path]))
        #expect(scaling.semanticParams["rtSourceFile"] == rt1.path)


        let previous = store.scalingResult
        store.selectRTHit(makeHit(sampleKey: "SK-GOOD", temperature: "5 K", fileURL: rt2))
        let recomputed = await waitUntil { store.scalingResult != previous && store.transportDerivedStatus == .ready }
        #expect(recomputed)
        // The sample now has α/β, so Save asks first and writes nothing until confirmed.
        store.tabs.activeTab = .scaling
        let shown = await waitUntil { store.activeImageData != nil }
        #expect(shown)

        let replaced = try await activeInputs(store, tab: .scaling)
        #expect(Set(replaced.inputFiles) == Set(files + [rt2.path]))
        // The RT(T) image follows the replacement without any manual rerender.
        let rtShown = await waitUntil {
            store.tabs.output(for: .rtCurve).displayPayload?.series.first?.y == store.cachedRTResult?.rxx
        }
        #expect(rtShown)
        let curve = try await activeInputs(store, tab: .rtCurve)
        #expect(curve.inputFiles == [rt2.path])
        let hcAfter = try await activeInputs(store, tab: .hcVsT)
        #expect(Set(hcAfter.inputFiles) == Set(files), "RT is not an input of Hc(T)")
    }


    @Test("two sweeps at one temperature are each evaluated with their own current")
    func sameTemperatureUsesOwnCurrent() {
        func sweep(_ iRms: Double) -> ThreeOmegaFieldSweepResult {
            ThreeOmegaFieldSweepResult(
                temperatureK: 10, device: "0deg", hField: [], r1omega: [], r3omega: [], iRms: iRms,
                v3omegaWindow: 1e-6)
        }
        let result = ThreeOmegaScalingUseCase().executeWithIRms(
            fieldSweeps: [sweep(1e-3), sweep(2e-3)],
            rtResult: ThreeOmegaRTResult(device: "0deg", temperatureK: [10, 20], rxx: [100, 110]),
            geometry: ThreeOmegaGeometry(lxx: 10, lxy: 5, dNm: 20), v3Method: .window)
        #expect(result.points.count == 2)
        #expect(abs(result.points[0].scalingY / result.points[1].scalingY - 8) < 1e-9, "Y ∝ 1/I³")
    }

    @MainActor
    @Test("a restored Pack fitted with another sweep's current is recomputed with each sweep's own")
    func restoredPackWithSharedCurrentIsRecomputed() throws {
        func sweep(_ iRms: Double) -> ThreeOmegaFieldSweepResult {
            ThreeOmegaFieldSweepResult(
                temperatureK: 10, device: "0deg", hField: [], r1omega: [], r3omega: [], iRms: iRms,
                v3omegaWindow: 1e-6, v3omegaFit: 1e-6)
        }
        // As saved before: one current per temperature, and a stored fit built from it.
        let ingestion = ThreeOmegaIngestionResult(
            fieldSweeps: [sweep(1e-3), sweep(2e-3)],
            rtResult: ThreeOmegaRTResult(device: "0deg", temperatureK: [10, 20], rxx: [100, 110]),
            device: "0deg", iRmsValues: [10: 2e-3])
        let stale = ThreeOmegaScalingResult(points: [], segments: [])
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.geometry = ThreeOmegaGeometry(lxx: 10, lxy: 5, dNm: 20)
        let config = store.buildPackConfig()
        let result = ThreeOmegaPackResult(ingestionResult: ingestion, scalingResult: stale)
        let pack = try AnalysisPack(
            label: "old", workflowID: "3w", filePaths: [], sampleKeys: [], config: config, result: result)

        store.restoreFromPack(config: config, result: result, pack: pack,
                              restoreSearchState: { _, _ in }, seedSelection: { _, _ in })

        let points = try #require(store.scalingResult?.points)
        #expect(points.count == 2)
        #expect(points.first?.scalingY != points.last?.scalingY)
    }

    @MainActor
    @Test("Scaling provenance lists the files its points came from, not every file at that temperature")
    func scalingSourcesComeFromPoints() throws {
        func sweep(_ path: String, iRms: Double) -> ThreeOmegaFieldSweepResult {
            var sweep = ThreeOmegaFieldSweepResult(
                temperatureK: 10, device: "0deg", hField: [], r1omega: [], r3omega: [], iRms: iRms,
                v3omegaWindow: 1e-6)
            sweep.sourceFilePath = path
            return sweep
        }
        let sweeps = [sweep("/data/used.lvm", iRms: 1e-3), sweep("/data/no_current.lvm", iRms: 0)]
        let rt = ThreeOmegaRTResult(device: "0deg", temperatureK: [10, 20], rxx: [100, 110])
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.ingestionResult = ThreeOmegaIngestionResult(fieldSweeps: sweeps, rtResult: rt, device: "0deg")
        store.cachedInputFiles = sweeps.compactMap(\.sourceFilePath)
        store.scalingResult = ThreeOmegaScalingUseCase().executeWithIRms(
            fieldSweeps: sweeps, rtResult: rt, geometry: ThreeOmegaGeometry(lxx: 10, lxy: 5, dNm: 20), v3Method: .window)
        store._refreshManifestPayloads(only: .scaling)

        let refs = store.tabs.output(for: .scaling).manifestPayload?.series.compactMap(\.sourceRef)
        #expect(refs == ["/data/used.lvm"])
    }

    @MainActor
    @Test("RAHE vs device records only the files that put a point on it")
    func deviceAnglePlotRecordsActualContributors() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SpinLab_3wDevice_\(UUID().uuidString)")
        let library = root.appending(path: "library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let bad = root.appending(path: "a_bad.lvm")
        try "not a measurement".write(to: bad, atomically: true, encoding: .utf8)
        var good: [WorkflowMeasurementSearchHit] = []
        // Same scale, so the same excitation current: sweeps at different currents are never compared.
        for (device, scale) in [("0deg", 1.0), ("90deg", 1.0)] {
            let url = root.appending(path: "3w_\(device)_T_10 K_Iac_0.001 A.lvm")
            try writeSweep(url, scale: scale)
            good.append(makeHit(sampleKey: "SK-GOOD", device: device, temperature: "10 K", fileURL: url))
        }
        let hits = [makeHit(sampleKey: "SK-BAD", device: "45deg", temperature: "10 K", fileURL: bad)] + good

        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.lastLibraryRootPath = library.path
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
            selectedHits: hits))
        let analyzed = await waitUntil { !store.isAnalyzing && store.ingestionResult != nil }
        #expect(analyzed)

        for tab in [ThreeOmegaWorkbenchTab.rahe1omegaVsDevice, .rahe3omegaVsDevice] {
            let manifest = try await activeInputs(store, tab: tab)
            #expect(Set(manifest.inputFiles) == Set(good.map(\.measurementFilePath)))
            // The cached manifest is the drawn payload: same series, labels and identities.
            let plot: ThreeOmegaPlotComputation.Plot = tab == .rahe1omegaVsDevice ? .rahe1omegaVsDevice : .rahe3omegaVsDevice
            let ingestion = try #require(store.ingestionResult)
            let shown = try #require(ThreeOmegaPlotComputation.displayPayload(
                plot, ingestion: ingestion, methods: store.computationMethods))
            let cached = try #require(store.tabs.output(for: tab).manifestPayload)
            #expect(cached.series.map(\.label) == shown.payload.series.map(\.label))
            #expect(cached.series.map(\.metadata) == shown.payload.series.map(\.metadata))
        }
    }
}
