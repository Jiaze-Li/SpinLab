import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// V4.0.0 — 3ω AHE workflow unit tests.
///
/// Coverage areas:
///   - ThreeOmegaFitUseCase: centering, RAHE ideal step, Hc ideal loop
///   - ThreeOmegaScalingUseCase: missing RT warning, geometry guard
///   - IngestThreeOmegaSelectionsUseCase: empty input, temperature sort, RT separation
///   - Domain: WorkflowKind/MeasurementType Codable roundtrip, registry bundle presence
///   - ThreeOmegaWorkspaceStore: initial state shape

// MARK: - Helpers

private func makeSyntheticLVMFile(
    temperatureK: Double = 5.0,
    iRms: Double = 0.001 / sqrt(2.0),
    nRows: Int = 40,
    h_values: [Double]? = nil
) -> ThreeOmegaLVMFile {
    // Real measurement sweeps H: +max → −max (descending) then −max → +max (ascending),
    // producing ≥2 zero crossings required by _windowV3w.
    let halfN = nRows / 2
    let step = 40000.0 / Double(halfN)
    let Hdown = (0...halfN).map { 20000.0 - step * Double($0) }        // +20k → −20k
    let Hup   = (1...halfN).map { -20000.0 + step * Double($0) }       // −20k → +20k (skip dup at −20k)
    let H: [Double] = h_values ?? (Hdown + Hup)
    let iAmp = iRms * sqrt(2.0)
    // R¹ω simulates a step: sign of R ~ sign of H, |R| = 1Ω
    let r1 = H.map { $0 >= 0 ? 1.0 : -1.0 }
    // V¹ω_X = R¹ω × I_rms (so Col[1] / Col[9] = I_rms)
    let col1 = r1.map { $0 * iRms }
    // R_H = Col[9] pre-calculated
    let col9 = r1
    // V³ω_X: simulates AHE — flips sign between descending and ascending branches.
    // Descending branch (first half): −1e-5 V; ascending branch (second half): +1e-5 V.
    // _windowV3w returns ascAvg − descAvg = 1e-5 − (−1e-5) = 2e-5 V.
    let col5 = H.enumerated().map { i, _ -> Double in
        i <= halfN ? -1e-5 : 1e-5
    }
    return ThreeOmegaLVMFile(
        iRms: iRms,
        iAmpFromFilename: iAmp,
        temperatureK: temperatureK,
        device: "0deg",
        fileKind: .fieldSweep,
        stem: "3w_0deg_STO111_1mA_Iac_0.001 A_T_\(Int(temperatureK)) K",
        col0: H, col1: col1, col5: col5, col9: col9
    )
}

// MARK: - Fit Use Case Tests

@Suite("V400 ThreeOmegaFitUseCase")
struct V400FitUseCaseTests {
    let fitter = ThreeOmegaFitUseCase()

    @Test("Centering removes DC offset: centered signal has mean ≈ 0")
    func centeringReducesMean() {
        let file = makeSyntheticLVMFile()
        let result = fitter.process(file: file)
        // After centering, (max + min) / 2 ≈ 0
        let midpoint = 0.5 * ((result.r1omega.max() ?? 0) + (result.r1omega.min() ?? 0))
        #expect(abs(midpoint) < 1e-10)
    }

    @Test("RAHE fit on ideal ±1Ω step returns 1.0 Ω")
    func raheIdealStep() {
        // Ideal AHE: R = +1Ω at high positive field, -1Ω at high negative field
        // RAHE = (b⁺ - b⁻) / 2 = (1 - (-1)) / 2 = 1.0
        let n = 161
        // Up and back down: HFE reads the branch that returns from the largest field.
        let up = stride(from: -20000.0, through: 20000.0, by: 40000.0 / Double(n - 1)).map { $0 }
        let H = up + up.dropLast().reversed()
        let R = H.map { $0 >= 0 ? 1.0 : -1.0 }

        let iRms = 0.001 / sqrt(2.0)
        let col1 = R.map { $0 * iRms }
        let col9 = R
        let col5 = Array(repeating: 2e-5, count: H.count)
        let file = ThreeOmegaLVMFile(
            iRms: iRms, iAmpFromFilename: nil,
            temperatureK: 10.0, device: "0deg",
            fileKind: .fieldSweep,
            stem: "test",
            col0: H, col1: col1, col5: col5, col9: col9
        )
        let result = fitter.process(file: file)
        // R1 should be centered around 0; RAHE ≈ 1.0
        #expect(result.rahe1omega != nil)
        if let rahe = result.rahe1omega {
            #expect(abs(rahe - 1.0) < 0.05)
        }
    }

    @Test("v3omegaWindow returns value at H closest to zero")
    func v3AtZeroField() {
        let file = makeSyntheticLVMFile()
        let result = fitter.process(file: file)
        // col5 = −1e-5 (descending) / +1e-5 (ascending)
        // _windowV3w returns (V_desc − V_asc) / 2 = (−1e-5 − 1e-5) / 2 = −1e-5
        #expect(abs(result.v3omegaWindow - (-1e-5)) < 1e-7)
    }

    @Test("R1omega and R3omega arrays have same length as hField")
    func arrayLengthsMatch() {
        let file = makeSyntheticLVMFile(nRows: 30)
        let result = fitter.process(file: file)
        #expect(result.hField.count == result.r1omega.count)
        #expect(result.hField.count == result.r3omega.count)
    }
}

// MARK: - Scaling Use Case Tests

@Suite("V400 ThreeOmegaScalingUseCase")
struct V400ScalingUseCaseTests {
    let uc = ThreeOmegaScalingUseCase()

    @Test("Incomplete geometry returns error warning")
    func incompleteGeometryWarning() {
        let geo = ThreeOmegaGeometry(lxx: 0, lxy: 0, dNm: 0)
        #expect(!geo.isComplete)

        let rt = ThreeOmegaRTResult(device: "0deg", temperatureK: [5, 10], rxx: [100, 90])
        let result = uc.executeWithIRms(
            fieldSweeps: [],
            rtResult: rt,
            geometry: geo
        )
        #expect(!result.warnings.isEmpty)
        #expect(result.points.isEmpty)
    }

    @Test("Missing I_rms for temperature produces warning and skips point")
    func missingIRmsWarning() {
        let sweep = ThreeOmegaFieldSweepResult(
            temperatureK: 5.0, device: "0deg",
            hField: [-100, 0, 100], r1omega: [-1, 0, 1], r3omega: [0, 0, 0],
            iRms: 0,
            rahe1omega: 1.0, rahe1omegaWA: nil, hc1omega: nil, hc3omega: nil,
            v3omegaWindow: 2e-5
        )
        let rt = ThreeOmegaRTResult(device: "0deg", temperatureK: [5.0], rxx: [100.0])
        let geo = ThreeOmegaGeometry(lxx: 26, lxy: 21, dNm: 30)

        // A sweep with no measured current — should warn and skip
        let result = uc.executeWithIRms(
            fieldSweeps: [sweep],
            rtResult: rt,
            geometry: geo
        )
        #expect(!result.warnings.isEmpty)
        #expect(result.points.isEmpty)
    }

    @Test("ThreeOmegaGeometry.isComplete is false when any parameter is zero")
    func geometryIsComplete() {
        #expect(!ThreeOmegaGeometry(lxx: 0, lxy: 21, dNm: 30).isComplete)
        #expect(!ThreeOmegaGeometry(lxx: 26, lxy: 0, dNm: 30).isComplete)
        #expect(!ThreeOmegaGeometry(lxx: 26, lxy: 21, dNm: 0).isComplete)
        #expect(ThreeOmegaGeometry(lxx: 26, lxy: 21, dNm: 30).isComplete)
    }
}

// MARK: - Ingestion Use Case Tests

@Suite("V400 IngestThreeOmegaSelectionsUseCase")
struct V400IngestionUseCaseTests {
    private func makeMixedHit(path: String, device: String) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: path + ".sidecar",
            measurementFilePath: path,
            sourceFilePath: path,
            workflowID: "3w",
            workflowDisplayName: "3w",
            workflowCanonicalID: "3w",
            batchID: "B1",
            sampleKey: "TestSample",
            sampleSubstrate: "",
            conditions: ["device": device],
            channels: [],
            appliedAt: Date()
        )
    }

    @Test("Empty selections returns empty result with warning")
    func emptySelections() {
        let uc = IngestThreeOmegaSelectionsUseCase()
        let result = uc.execute(hits: [])
        #expect(result.fieldSweeps.isEmpty)
        #expect(result.rtResult == nil)
        #expect(!result.warnings.isEmpty)
    }

    @Test("Field sweeps are sorted by temperature ascending")
    func temperatureSortAscending() {
        // Inject a synthetic parser that returns files at known temperatures
        let temps = [160.0, 5.0, 80.0]

        let uc = IngestThreeOmegaSelectionsUseCase()
        // We can't easily inject without restructuring, so verify via contract:
        // Make 3 files and inject them via the parseFile closure
        let files = temps.map { t in makeSyntheticLVMFile(temperatureK: t) }
        var fileMap: [String: ThreeOmegaLVMFile] = [:]
        let fakePaths = temps.enumerated().map { i, _ in "/fake/\(i).lvm" }
        for (i, file) in files.enumerated() {
            fileMap[fakePaths[i]] = file
        }

        let hits = fakePaths.map { p in makeFakeHit(path: p) }
        let result = uc.execute(hits: hits) { url in
            guard let f = fileMap[url.path] else {
                throw NSError(domain: "Test", code: 0)
            }
            return f
        }

        #expect(result.fieldSweeps.count == 3)
        let resultTemps = result.fieldSweeps.map { $0.temperatureK }
        #expect(resultTemps == resultTemps.sorted())
    }

    @Test("iRmsValues are populated for each field sweep")
    func iRmsValuesPopulated() {
        let uc = IngestThreeOmegaSelectionsUseCase()
        let file = makeSyntheticLVMFile(temperatureK: 10.0, iRms: 0.001 / sqrt(2.0))
        let hit = makeFakeHit(path: "/fake/0.lvm")
        let result = uc.execute(hits: [hit]) { _ in file }

        #expect(result.iRmsValues[10.0] != nil)
        if let iRms = result.iRmsValues[10.0] {
            #expect(abs(iRms - 0.001 / sqrt(2.0)) < 1e-10)
        }
    }

    @Test("an RT file in the selection is neither a field sweep nor the RT curve")
    func rtFileSeparated() {
        let uc = IngestThreeOmegaSelectionsUseCase()
        let rtFile = ThreeOmegaLVMFile(
            iRms: 0.001 / sqrt(2.0), iAmpFromFilename: nil,
            temperatureK: .nan, device: "0deg",
            fileKind: .rtSweep, stem: "RT_test",
            col0: [5.0, 10.0, 50.0],
            col1: [0.1, 0.2, 0.5],
            col5: [0.0, 0.0, 0.0],
            col9: [100.0, 200.0, 500.0]
        )
        let hit = makeFakeHit(path: "/fake/rt.lvm")
        let result = uc.execute(hits: [hit]) { _ in rtFile }

        #expect(result.fieldSweeps.isEmpty)
        #expect(result.rtResult == nil, "the RT curve is only the one the user chose")
        #expect(result.warnings.contains { $0.contains("Auxiliary Input") })
    }

    @Test("single device keeps device metadata unchanged")
    func singleDeviceUnchanged() {
        let uc = IngestThreeOmegaSelectionsUseCase()
        var file = makeSyntheticLVMFile()
        file.device = "0deg"
        let hit = makeMixedHit(path: "/fake/0.lvm", device: "0deg")
        let result = uc.execute(hits: [hit]) { _ in file }

        #expect(result.device == "0deg")
        #expect(result.deviceMode == "single")
        #expect(result.devices == ["0deg"])
    }

    @Test("mixed device selection exposes angle-sweep metadata")
    func mixedDeviceMetadata() {
        let uc = IngestThreeOmegaSelectionsUseCase()
        let filesByPath: [String: ThreeOmegaLVMFile] = [
            "/fake/0.lvm": {
                var file = makeSyntheticLVMFile(temperatureK: 5)
                file.device = "0deg"
                return file
            }(),
            "/fake/1.lvm": {
                var file = makeSyntheticLVMFile(temperatureK: 10)
                file.device = "90deg"
                return file
            }()
        ]
        let hits = [
            makeMixedHit(path: "/fake/0.lvm", device: "0deg"),
            makeMixedHit(path: "/fake/1.lvm", device: "90deg")
        ]
        let result = uc.execute(hits: hits) { url in
            guard let file = filesByPath[url.path] else { throw NSError(domain: "Test", code: 0) }
            return file
        }

        #expect(result.device == "angle_sweep")
        #expect(result.deviceMode == "angleSweep")
        #expect(result.devices == ["0deg", "90deg"])
        #expect(result.fieldSweeps.count == 2)
    }
}

// MARK: - Domain Tests

@Suite("V400 Domain Codable")
struct V400DomainTests {

    @Test("WorkflowKind.threeOmegaAHE Codable roundtrip")
    func workflowKindCodable() throws {
        let kind: SpinLabDomain.WorkflowKind = .threeOmegaAHE
        let data = try JSONEncoder().encode(kind)
        let decoded = try JSONDecoder().decode(SpinLabDomain.WorkflowKind.self, from: data)
        #expect(decoded == .threeOmegaAHE)
    }

    @Test("MeasurementType.threeOmegaAHE Codable roundtrip")
    func measurementTypeCodable() throws {
        let type_: SpinLabDomain.MeasurementType = .threeOmegaAHE
        let data = try JSONEncoder().encode(type_)
        let decoded = try JSONDecoder().decode(SpinLabDomain.MeasurementType.self, from: data)
        #expect(decoded == .threeOmegaAHE)
    }

    @Test("WorkflowRegistry contains 3ω AHE bundle")
    func registryContainsBundle() {
        let bundle = WorkflowRegistry.shared.bundle(for: .threeOmega)
        #expect(bundle != nil)
        #expect(bundle?.workflowExtension.workflow == .threeOmega)
        #expect(bundle?.workflowExtension.supportedMeasurementTypes.contains(.threeOmegaAHE) == true)
    }
}

// MARK: - Store Tests

@Suite("V400 ThreeOmegaWorkspaceStore")
struct V400WorkspaceStoreTests {

    @MainActor
    private func makeWFS() -> WorkbenchFeatureStore {
        let persistence = LocalPersistenceStub(archivedRecords: [], projects: [])
        return WorkbenchFeatureStore(libraryRepository: LibraryRepository(persistence: persistence))
    }

    @MainActor
    @Test("clearPlot resets the saved state (#630)")
    func clearPlotResetsPersistenceOutcome() {
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.applyPersistenceOutcome(.failure("earlier save"))
        #expect(store.persistenceOutcome != nil)

        store.clearPlot()

        #expect(store.persistenceOutcome == nil)
    }

    @MainActor
    @Test("ThreeOmegaWorkspaceStore initial state is zeroed")
    func initialState() {
        let wfs = makeWFS()
        let store = wfs.threeOmegaWorkspace
        #expect(wfs.selectedSearchResultIDs(for: .threeOmega).isEmpty)
        #expect(store.cachedSearchResults.isEmpty)
        #expect(store.ingestionResult == nil)
        #expect(store.scalingResult == nil)
        #expect(store.isAnalyzing == false)
        #expect(store.analysisMessage == nil)
        #expect(store.tabs.activeTab == .fieldSweep1omega)
        #expect(store.tabs.output(for: .rahe).imageData == nil)
        #expect(store.tabs.output(for: .fieldSweep1omega).imageData == nil)
        #expect(store.tabs.output(for: .fieldSweep3omega).imageData == nil)
        #expect(store.tabs.output(for: .rahe1omegaVsT).imageData == nil)
        #expect(store.tabs.output(for: .rahe3omegaVsT).imageData == nil)
        #expect(store.tabs.output(for: .hcVsT).imageData == nil)
        #expect(store.tabs.output(for: .rtCurve).imageData == nil)
        #expect(store.tabs.output(for: .scaling).imageData == nil)
        #expect(!store.geometry.isComplete)
    }

    @MainActor
    @Test("toggleSearchHitSelection adds and removes IDs")
    func toggleSelection() {
        let wfs = makeWFS()
        wfs.toggleSearchHitSelection("id-1", for: .threeOmega)
        #expect(wfs.selectedSearchResultIDs(for: .threeOmega).contains("id-1"))
        wfs.toggleSearchHitSelection("id-1", for: .threeOmega)
        #expect(!wfs.selectedSearchResultIDs(for: .threeOmega).contains("id-1"))
    }

    @MainActor
    @Test("clearResults resets analysis but preserves geometry and selection")
    func clearAllResetsState() {
        let wfs = makeWFS()
        let store = wfs.threeOmegaWorkspace
        wfs.toggleSearchHitSelection("id-1", for: .threeOmega)
        store.geometry = ThreeOmegaGeometry(lxx: 26, lxy: 21, dNm: 30)
        store.clearPlot()
        store.clearResults()
        // selection lives in the runtime; clearResults does not clear it
        #expect(wfs.selectedSearchResultIDs(for: .threeOmega).contains("id-1"))
        #expect(store.geometry.isComplete)  // geometry is user input, preserved across clear
        #expect(store.ingestionResult == nil)
    }

    @MainActor
    @Test("runAnalysis without selections sets message and does not analyze")
    func runAnalysisEmptySelection() {
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        let emptySnapshot = WorkbenchSelectedHitsSnapshot(
            workflowID: WorkflowKey.threeOmega.rawValue,
            queryText: "",
            selectedIDs: [],
            selectedHits: [],
            sourceHitCount: 0,
            selectionSource: .canonicalSnapshot
        )
        store.runAnalysis(selectedHitsSnapshot: emptySnapshot)
        #expect(store.analysisMessage != nil)
        #expect(!store.isAnalyzing)
    }

    @MainActor
    @Test("Manual scaling refresh without ingestionResult stays idle")
    func manualScalingRefreshNoIngestion() {
        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.geometry = ThreeOmegaGeometry(lxx: 26, lxy: 21, dNm: 30)
        store.refreshTransportDerivedPlots(reason: "manual")
        #expect(store.analysisMessage == nil)
        #expect(store.transportDerivedStatus == .idle)
    }
}

// MARK: - Plot Renderer Tests

@Suite("V400 ThreeOmegaPlotRenderer")
struct V400PlotRendererTests {

    @MainActor

    @Test("renderScaling with no points returns nil")
    func renderScalingNoPoints() {
        let renderer = ThreeOmegaPlotRenderer()
        let result = ThreeOmegaScalingResult(points: [], segments: [], warnings: [])
        let payload = renderer.makeScalingPayload(result: result)
        #expect(payload == nil)
    }

    @Test("mixed angle device omits single-device token from title")
    func mixedAngleTitleOmitsSingleDevice() {
        var renderer = ThreeOmegaPlotRenderer()
        renderer.titleTemplate = "#tab #device"
        let title = renderer.resolvedTitle(for: "R(1ω)", device: "angle_sweep", deviceMode: "angleSweep")
        #expect(!title.contains("0deg"))
    }

    @Test("single device title still includes device token")
    func singleDeviceTitleIncludesDevice() {
        var renderer = ThreeOmegaPlotRenderer()
        renderer.titleTemplate = "#tab #device"
        let title = renderer.resolvedTitle(for: "R(1ω)", device: "0deg", deviceMode: "single")
        #expect(title.contains("0deg"))
    }

    @MainActor
    @Test("rendering remains numerically unchanged under angle-sweep metadata")
    func mixedAngleRenderPreservesData() {
        let renderer = ThreeOmegaPlotRenderer()
        let sweep = ThreeOmegaFieldSweepResult(
            temperatureK: 5.0, device: "angle_sweep",
            sourceFilePath: "/tmp/test_3w_angle_5K.csv",
            hField: [-100, 0, 100], r1omega: [-1, 0, 1], r3omega: [0, 0, 0],
            iRms: 1e-4,
            rahe1omega: nil, rahe1omegaWA: nil, hc1omega: nil, hc3omega: nil,
            v3omegaWindow: 2e-5
        )
        let (data, _, layout, _, warnings) = ThreeOmegaFieldSweepRenderRoute.renderR1omegaViaSharedRoute(renderer: renderer, sweeps: [sweep], device: "angle_sweep")
        #expect(data != nil)
        #expect(layout != nil)
        #expect(warnings.isEmpty)
    }
}

// MARK: - Real-file fixture tests

@Suite("V400 ThreeOmegaLVMParser Fixture")
struct V400LVMParserFixtureTests {

    // Resolve a fixture file URL from the test bundle.
    private func fixtureURL(_ filename: String) throws -> URL {
        guard let url = Bundle.module.url(
            forResource: "TestData/ThreeOmega/\(filename)",
            withExtension: nil
        ) else {
            // SPM .copy resource preserves directory structure under bundle root
            let bundleURL = Bundle.module.bundleURL
                .appendingPathComponent("TestData")
                .appendingPathComponent("ThreeOmega")
                .appendingPathComponent(filename)
            guard FileManager.default.fileExists(atPath: bundleURL.path) else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: bundleURL.path])
            }
            return bundleURL
        }
        return url
    }

    @Test("Field-sweep fixture: temperatureK ≈ 4.999 K")
    func fieldSweepTemperature() throws {
        let url = try fixtureURL("3w_0deg_T_4.999 K_Iac_0.001000 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url)
        #expect(abs(file.temperatureK - 4.999) < 0.001)
    }

    @Test("Field-sweep fixture: fileKind is fieldSweep")
    func fieldSweepKind() throws {
        let url = try fixtureURL("3w_0deg_T_4.999 K_Iac_0.001000 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url)
        #expect(file.fileKind == .fieldSweep)
    }

    @Test("Field-sweep fixture: I_rms matches Iac_0.001 A / √2 within 1e-6")
    func fieldSweepIRmsPrecision() throws {
        let url = try fixtureURL("3w_0deg_T_4.999 K_Iac_0.001000 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url)
        let expected = 0.001 / sqrt(2.0)
        #expect(abs(file.iRms - expected) < 1e-6)
    }

    @Test("Field-sweep fixture: data rows parsed (≥ 20)")
    func fieldSweepRowCount() throws {
        let url = try fixtureURL("3w_0deg_T_4.999 K_Iac_0.001000 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url)
        #expect(file.col0.count >= 20)
    }

    @Test("Field-sweep fixture: device label falls back to the parent folder name")
    func fieldSweepDeviceLabelFromParentFolder() throws {
        let url = try fixtureURL("3w_0deg_T_4.999 K_Iac_0.001000 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url)
        #expect(file.device == url.deletingLastPathComponent().lastPathComponent)
    }

    @Test("RT fixture: fileKind is rtSweep")
    func rtFileKind() throws {
        let url = try fixtureURL("RT_0deg_H_-0.029814 Oe_Iac_0.000200 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url)
        #expect(file.fileKind == .rtSweep)
    }

    @Test("RT fixture: temperatureK is NaN")
    func rtTemperatureIsNaN() throws {
        let url = try fixtureURL("RT_0deg_H_-0.029814 Oe_Iac_0.000200 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url)
        #expect(file.temperatureK.isNaN)
    }

    @Test("RT fixture: parses without Tableau: marker (30 rows)")
    func rtRowCount() throws {
        let url = try fixtureURL("RT_0deg_H_-0.029814 Oe_Iac_0.000200 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url)
        #expect(file.col0.count == 30)
    }

    @Test("RT fixture: Rxx at 5 K ≈ 677 Ω (col9[0])")
    func rtRxxFirstRow() throws {
        let url = try fixtureURL("RT_0deg_H_-0.029814 Oe_Iac_0.000200 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url)
        // col0 is sorted by temperature in the fixture; lowest T ≈ 5K, Rxx ≈ 677 Ω
        let idx = file.col0.enumerated().min(by: { $0.element < $1.element })!.offset
        #expect(abs(file.col9[idx] - 677.0) < 1.0)
    }

    // MARK: Sidecar kind override (#630)

    private func fixtureHit(url: URL, canonicalID: String, conditions: [String: String] = [:]) -> WorkflowMeasurementSearchHit {
        WorkflowMeasurementSearchHit(
            sidecarPath: url.path + ".spinlab.json",
            measurementFilePath: url.path,
            sourceFilePath: url.path,
            workflowID: canonicalID,
            workflowDisplayName: canonicalID,
            workflowCanonicalID: canonicalID,
            batchID: "B1",
            sampleKey: "S1",
            sampleSubstrate: "",
            conditions: conditions,
            channels: [],
            appliedAt: Date()
        )
    }

    @Test("Parser: kindOverride .fieldSweep beats an RT file name")
    func parserKindOverrideFieldSweepBeatsRTName() throws {
        let url = try fixtureURL("RT_0deg_H_-0.029814 Oe_Iac_0.000200 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url, temperatureOverride: 10, kindOverride: .fieldSweep)
        #expect(file.fileKind == .fieldSweep)
        #expect(file.temperatureK == 10)
    }

    @Test("Parser: kindOverride .rtSweep beats a field-sweep file name")
    func parserKindOverrideRTBeatsSweepName() throws {
        let url = try fixtureURL("3w_0deg_T_4.999 K_Iac_0.001000 A.lvm")
        let file = try ThreeOmegaLVMParser().parse(fileURL: url, kindOverride: .rtSweep)
        #expect(file.fileKind == .rtSweep)
        #expect(file.temperatureK.isNaN)
    }

    @Test("Ingestion: a sweep-named file whose sidecar says RT is not analysed as a sweep")
    func ingestionSidecarRTKindSkipsSweepNamedFile() throws {
        let url = try fixtureURL("3w_0deg_T_4.999 K_Iac_0.001000 A.lvm")
        let result = IngestThreeOmegaSelectionsUseCase().execute(hits: [fixtureHit(url: url, canonicalID: "RT")])
        #expect(result.fieldSweeps.isEmpty)
        #expect(result.warnings.contains { $0.contains("RT file in the selection is not used") })
    }

    @Test("Ingestion: an RT-named file whose sidecar says 3w is analysed as a field sweep")
    func ingestionSidecar3wKindAnalysesRTNamedFile() throws {
        let url = try fixtureURL("RT_0deg_H_-0.029814 Oe_Iac_0.000200 A.lvm")
        let hit = fixtureHit(url: url, canonicalID: "3w", conditions: ["temperature": "10K"])
        let result = IngestThreeOmegaSelectionsUseCase().execute(hits: [hit])
        #expect(result.fieldSweeps.count == 1)
        #expect(result.fieldSweeps.first?.temperatureK == 10)
        #expect(!result.warnings.contains { $0.contains("RT file in the selection is not used") })
    }
}

// MARK: - Private test helpers

private func makeFakeHit(path: String) -> WorkflowMeasurementSearchHit {
    WorkflowMeasurementSearchHit(
        sidecarPath: path + ".sidecar",
        measurementFilePath: path,
        sourceFilePath: path,
        workflowID: "3w",
        workflowDisplayName: "3w",
        workflowCanonicalID: "3w",
        batchID: "batch-1",
        sampleKey: "STO111",
        sampleSubstrate: "STO111",
        conditions: [:],
        channels: [],
        appliedAt: .now
    )
}
