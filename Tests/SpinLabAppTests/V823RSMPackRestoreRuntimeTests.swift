import Foundation
import Testing
@testable import SpinLabApp

// MARK: - Fixtures

private let rsmRuntimeHL3x3 = """
# RSM scan — HL plane, K=0 fixed
H        K        L        Detector
-1.0     0.0      1.0      100.0
 0.0     0.0      1.0      200.0
 1.0     0.0      1.0      150.0
-1.0     0.0      1.5      110.0
 0.0     0.0      1.5      250.0
 1.0     0.0      1.5      180.0
-1.0     0.0      2.0       90.0
 0.0     0.0      2.0      300.0
 1.0     0.0      2.0      120.0
"""

private let rsmRuntimeKL2x2 = """
H     K     L     Detector
0.0   0.0   1.0   10.0
0.0   0.5   1.0   20.0
0.0   0.0   2.0   30.0
0.0   0.5   2.0   40.0
"""

private let rsmRuntimeHK2x2 = """
H     K     L     Intensity
-1.0  0.0   1.0   11.0
 1.0  0.0   1.0   22.0
-1.0  1.0   1.0   33.0
 1.0  1.0   1.0   44.0
"""

private let rsmRuntimeIrregularGrid = """
H     K     L     Detector
0.0   0.0   1.0   10.0
1.0   0.0   1.0   20.0
0.0   0.0   2.0   30.0
"""

// MARK: - Pack config construction helper

/// Directly constructs the pack config that the runtime store would produce.
private func makePackConfig(
    sourceIdentity: String,
    detectorColumnName: String,
    activeView: RSMView,
    displayState: HeatmapTabRenderState = .init(),
    searchResults: [WorkflowMeasurementSearchHit] = []
) -> RSMPackConfig {
    RSMPackConfig(
        packState: RSMPackState(
            sourceFileIdentity: sourceIdentity,
            detectorColumnName: detectorColumnName,
            activeView: activeView
        ),
        displayState: displayState,
        cachedSearchResults: searchResults
    )
}

// MARK: - Real RSMWorkspaceStore restore helper

@MainActor
private func runRealRestore(
    sourceText: String,
    detectorColumnName: String = "Detector",
    activeView: RSMView = .hl,
    displayState: HeatmapTabRenderState = .init(),
    packLabel: String = "Test Pack"
) async throws -> RSMWorkspaceStore {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("v823-rsm-restore-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let fileURL = dir.appendingPathComponent("scan.dat")
    try sourceText.write(to: fileURL, atomically: true, encoding: .utf8)

    let rawConfig = makePackConfig(
        sourceIdentity: fileURL.path,
        detectorColumnName: detectorColumnName,
        activeView: activeView,
        displayState: displayState
    )
    let config = try JSONDecoder().decode(RSMPackConfig.self, from: JSONEncoder().encode(rawConfig))
    let pack = try AnalysisPack(
        label: packLabel,
        workflowID: "rsm",
        filePaths: [fileURL.path],
        sampleKeys: [],
        config: config,
        result: RSMPackResult()
    )

    let store = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
    store.restoreFromPack(
        config: config,
        result: RSMPackResult(),
        pack: pack,
        restoreSearchState: { _, _ in },
        seedSelection: { _, _ in }
    )
    for _ in 0..<300 where store.isAnalyzing {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(!store.isAnalyzing, "restoreFromPack async task did not finish within timeout")
    return store
}

private func pngHeaderMatches(_ data: Data) -> Bool {
    let pngHeader: [UInt8] = [0x89, 0x50, 0x4E, 0x47]
    return [UInt8](data.prefix(4)) == pngHeader
}

private func collectAllKeys(_ object: Any) -> Set<String> {
    var keys = Set<String>()
    if let dict = object as? [String: Any] {
        for (k, v) in dict {
            keys.insert(k)
            keys.formUnion(collectAllKeys(v))
        }
    } else if let array = object as? [Any] {
        for item in array { keys.formUnion(collectAllKeys(item)) }
    }
    return keys
}

// MARK: - H4 runtime pack/restore tests

@Suite("RSM pack/restore runtime (H4)")
struct V823RSMPackRestoreRuntimeTests {

    // MARK: Store captures activeView and displayState into pack config

    @Test("Store buildPackConfig captures activeView and heatmapDisplayState")
    @MainActor
    func storeCapturesActiveViewAndDisplayState() {
        let store = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
        store.activeView = .kl
        store.heatmapDisplayState = HeatmapTabRenderState(
            showColorbar: false,
            colorScaleMode: .log10,
            colormapKey: "plasma"
        )

        let config = store.buildPackConfig()

        #expect(config.packState.activeView == .kl)
        #expect(config.displayState.colorScaleMode == .log10)
        #expect(config.displayState.colormapKey == "plasma")
        #expect(!config.displayState.showColorbar)
    }

    // MARK: Pack then restore: HL heatmap

    @Test("Pack then restore RSM HL heatmap")
    @MainActor
    func packThenRestoreHLHeatmap() async throws {
        let store = try await runRealRestore(sourceText: rsmRuntimeHL3x3, activeView: .hl)
        let imageData = try #require(store.renderedImageData)
        #expect(!imageData.isEmpty)
        #expect(pngHeaderMatches(imageData))
        #expect(store.parsedDataset != nil)
        #expect(store.activeLayout == nil)
        #expect(store.packRestoreErrorMessage == nil)
    }

    // MARK: Pack then restore: KL / HK active views

    @Test("Pack then restore KL and HK active views")
    @MainActor
    func packThenRestoreKLHKViews() async throws {
        let klStore = try await runRealRestore(sourceText: rsmRuntimeKL2x2, detectorColumnName: "Detector", activeView: .kl)
        let hkStore = try await runRealRestore(sourceText: rsmRuntimeHK2x2, detectorColumnName: "Intensity", activeView: .hk)

        let klImage = try #require(klStore.renderedImageData)
        let hkImage = try #require(hkStore.renderedImageData)
        #expect(klStore.activeView == .kl)
        #expect(hkStore.activeView == .hk)
        #expect(pngHeaderMatches(klImage))
        #expect(pngHeaderMatches(hkImage))
        #expect(klImage != hkImage)
    }

    // MARK: Pack then restore: label overrides

    @Test("Pack then restore title/x/y/z label overrides")
    @MainActor
    func packThenRestoreLabelOverrides() async throws {
        let baseStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3, activeView: .hl)
        let displayState = HeatmapTabRenderState(
            titleOverride: "Runtime Restored Title",
            xLabelOverride: "H Axis",
            yLabelOverride: "L Axis",
            zLabelOverride: "Counts",
            colorScaleMode: .linear
        )
        let overrideStore = try await runRealRestore(
            sourceText: rsmRuntimeHL3x3,
            activeView: .hl,
            displayState: displayState
        )

        #expect(overrideStore.heatmapDisplayState.titleOverride == "Runtime Restored Title")
        #expect(overrideStore.heatmapDisplayState.xLabelOverride == "H Axis")
        #expect(overrideStore.heatmapDisplayState.yLabelOverride == "L Axis")
        #expect(overrideStore.heatmapDisplayState.zLabelOverride == "Counts")
        let baseImage = try #require(baseStore.renderedImageData)
        let overrideImage = try #require(overrideStore.renderedImageData)
        #expect(pngHeaderMatches(overrideImage))
        #expect(overrideImage != baseImage)
    }

    @Test("Pack then restore showColorbar false")
    @MainActor
    func packThenRestoreShowColorbarFalse() async throws {
        let withBar = try await runRealRestore(sourceText: rsmRuntimeHL3x3, displayState: HeatmapTabRenderState(showColorbar: true))
        let withoutBar = try await runRealRestore(sourceText: rsmRuntimeHL3x3, displayState: HeatmapTabRenderState(showColorbar: false))

        #expect(!withoutBar.heatmapDisplayState.showColorbar)
        let withImage = try #require(withBar.renderedImageData)
        let withoutImage = try #require(withoutBar.renderedImageData)
        #expect(pngHeaderMatches(withoutImage))
        #expect(withoutImage != withImage)
    }

    // MARK: Pack then restore: log10 color scale mode

    @Test("Pack then restore log10 colorScaleMode")
    @MainActor
    func packThenRestoreLog10ColorScaleMode() async throws {
        let linearStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3, displayState: HeatmapTabRenderState(colorScaleMode: .linear))
        let logStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3, displayState: HeatmapTabRenderState(colorScaleMode: .log10))

        #expect(logStore.heatmapDisplayState.colorScaleMode == .log10)
        let linearImage = try #require(linearStore.renderedImageData)
        let logImage = try #require(logStore.renderedImageData)
        #expect(pngHeaderMatches(logImage))
        #expect(logImage != linearImage)
    }

    // MARK: Pack then restore: colormapKey

    @Test("Pack then restore colormapKey")
    @MainActor
    func packThenRestoreColormapKey() async throws {
        let defaultStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3, displayState: HeatmapTabRenderState(colormapKey: nil))
        let magmaStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3, displayState: HeatmapTabRenderState(colormapKey: "magma"))

        #expect(magmaStore.heatmapDisplayState.colormapKey == "magma")
        let defaultImage = try #require(defaultStore.renderedImageData)
        let magmaImage = try #require(magmaStore.renderedImageData)
        #expect(pngHeaderMatches(magmaImage))
        #expect(magmaImage != defaultImage)
    }

    @Test("Pack then restore with no colormap override preserves RSM's rsmTurbo default")
    @MainActor
    func packThenRestoreWithNoColormapOverridePreservesRSMDefault() async throws {
        // Default HeatmapTabRenderState() has colormapKey == nil ("no override"). Restoring
        // it through RSMWorkspaceStore must preserve rsmTurbo rather than clobbering with viridis.
        let nilStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3, displayState: HeatmapTabRenderState())
        let turboStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3, displayState: HeatmapTabRenderState(colormapKey: "rsmTurbo"))
        let viridisStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3, displayState: HeatmapTabRenderState(colormapKey: "viridis"))

        #expect(nilStore.heatmapDisplayState.colormapKey == nil)
        let nilImage = try #require(nilStore.renderedImageData)
        let turboImage = try #require(turboStore.renderedImageData)
        let viridisImage = try #require(viridisStore.renderedImageData)
        #expect(nilImage == turboImage)
        #expect(nilImage != viridisImage)
    }

    // MARK: Pack then restore: manual Z domain

    @Test("Pack then restore manual z domain")
    @MainActor
    func packThenRestoreManualZDomain() async throws {
        let autoStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3)
        let manualStore = try await runRealRestore(
            sourceText: rsmRuntimeHL3x3,
            displayState: HeatmapTabRenderState(
                zDomainState: HeatmapZDomainState(
                    mode: .manual,
                    manualRange: HeatmapZRangeDraft(minText: "110.0", maxText: "250.0")
                )
            )
        )

        let autoImage = try #require(autoStore.renderedImageData)
        let manualImage = try #require(manualStore.renderedImageData)
        #expect(pngHeaderMatches(manualImage))
        #expect(manualImage != autoImage)
    }

    @Test("Pack then restore percentile z domain")
    @MainActor
    func packThenRestorePercentileZDomain() async throws {
        let autoStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3)
        let percentileStore = try await runRealRestore(
            sourceText: rsmRuntimeHL3x3,
            displayState: HeatmapTabRenderState(
                zDomainState: HeatmapZDomainState(
                    mode: .percentile,
                    percentilePreset: .p5_95
                )
            )
        )

        #expect(percentileStore.heatmapDisplayState.zDomainState.mode == .percentile)
        #expect(percentileStore.heatmapDisplayState.zDomainState.percentilePreset == .p5_95)
        let autoImage = try #require(autoStore.renderedImageData)
        let percentileImage = try #require(percentileStore.renderedImageData)
        #expect(pngHeaderMatches(percentileImage))
        #expect(percentileImage != autoImage)
    }

    // MARK: Restore failure: irregular grid

    @Test("Restore failure: irregular grid")
    @MainActor
    func restoreFailureIrregularGrid() async throws {
        let store = try await runRealRestore(sourceText: rsmRuntimeIrregularGrid)

        #expect(store.packRestoreErrorMessage != nil)
        #expect(store.parsedDataset == nil)
        #expect(store.renderedImageData == nil)
        #expect(store.activePackID == nil)
    }

    // MARK: Restore fallback: invalid manual z-range

    @Test("Restore fallback invalid manual z range")
    @MainActor
    func restoreFallbackInvalidManualZRange() async throws {
        let autoStore = try await runRealRestore(sourceText: rsmRuntimeHL3x3)
        let invalidManualStore = try await runRealRestore(
            sourceText: rsmRuntimeHL3x3,
            displayState: HeatmapTabRenderState(
                zDomainState: HeatmapZDomainState(
                    mode: .manual,
                    manualRange: HeatmapZRangeDraft(minText: "5.0", maxText: "3.0")
                )
            )
        )

        let autoImage = try #require(autoStore.renderedImageData)
        let invalidImage = try #require(invalidManualStore.renderedImageData)
        #expect(invalidImage == autoImage)
    }

    // MARK: Assert pack JSON does not contain PNG

    @Test("Pack JSON does not contain PNG")
    func packJSONDoesNotContainPNG() throws {
        let config = makePackConfig(
            sourceIdentity: "/tmp/rsm-runtime-no-png.dat",
            detectorColumnName: "Detector",
            activeView: .hl
        )
        let data = try JSONEncoder().encode(config)
        let json = String(decoding: data, as: UTF8.self)

        #expect(!json.contains("imageData"))
        #expect(!json.contains("renderedPNG"))
        #expect(!json.lowercased().contains("\"png\""))
    }

    // MARK: Assert pack JSON does not contain HeatmapPlotLayout

    @Test("Pack JSON does not contain HeatmapPlotLayout")
    func packJSONDoesNotContainHeatmapPlotLayout() throws {
        let config = makePackConfig(
            sourceIdentity: "/tmp/rsm-runtime-no-layout.dat",
            detectorColumnName: "Detector",
            activeView: .hl,
            displayState: HeatmapTabRenderState(titleOverride: "Layout-free pack")
        )
        let data = try JSONEncoder().encode(config)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Issue.record("Pack config should encode as a JSON object.")
            return
        }
        let allKeys = collectAllKeys(object)

        #expect(!allKeys.contains("layout"))
        #expect(!allKeys.contains("HeatmapPlotLayout"))
        #expect(!allKeys.contains("activeLayout"))
        #expect(!allKeys.contains("gridRect"))
        #expect(!allKeys.contains("colorbarRect"))
    }

    // MARK: Library root restored from vault during pack restore

    @Test("restoreFromPack sets lastLibraryRootPath from vault when previously empty")
    @MainActor
    func restoreFromPackSetsLibraryRootFromVault() async {
        let libPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("v823-vault-\(UUID().uuidString)").path

        let vault = AnalysisVault()
        vault.configurePersistence(libraryRootPath: libPath)

        let store = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
        store.vault = vault
        // lastLibraryRootPath starts empty
        #expect(store.lastLibraryRootPath.isEmpty)

        let config = makePackConfig(
            sourceIdentity: "/tmp/rsm-vault-restore.dat",
            detectorColumnName: "Detector",
            activeView: .hl
        )
        let fakePack = AnalysisPack(
            label: "Vault Pack",
            workflowID: "rsm",
            createdAt: .distantPast,
            filePaths: ["/tmp/rsm-vault-restore.dat"],
            sampleKeys: ["test-key"],
            config: (try? JSONEncoder().encode(config)) ?? Data(),
            result: Data()
        )

        store.restoreFromPack(
            config: config,
            result: RSMPackResult(),
            pack: fakePack,
            restoreSearchState: { _, _ in },
            seedSelection: { _, _ in }
        )

        #expect(store.lastLibraryRootPath == libPath)
    }

    @Test("restoreFromPack does not overwrite non-empty lastLibraryRootPath")
    @MainActor
    func restoreFromPackPreservesExistingLibraryRoot() async {
        let vaultPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("v823-vault-a-\(UUID().uuidString)").path
        let existingPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("v823-vault-b-\(UUID().uuidString)").path

        let vault = AnalysisVault()
        vault.configurePersistence(libraryRootPath: vaultPath)

        let store = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
        store.vault = vault
        store.lastLibraryRootPath = existingPath  // already set

        let config = makePackConfig(
            sourceIdentity: "/tmp/rsm-vault-preserve.dat",
            detectorColumnName: "Detector",
            activeView: .hl
        )
        let fakePack = AnalysisPack(
            label: "Vault Pack",
            workflowID: "rsm",
            createdAt: .distantPast,
            filePaths: [],
            sampleKeys: [],
            config: Data(),
            result: Data()
        )

        store.restoreFromPack(
            config: config,
            result: RSMPackResult(),
            pack: fakePack,
            restoreSearchState: { _, _ in },
            seedSelection: { _, _ in }
        )

        // Must not overwrite the existing non-empty value with vault path
        #expect(store.lastLibraryRootPath == existingPath)
    }

    // MARK: Assert activeLayout remains nil after restore

    @Test("activeLayout remains nil after restore")
    @MainActor
    func activeLayoutRemainsNilAfterRestore() {
        let store = RSMWorkspaceStore(workflowID: WorkflowKey.rsm.rawValue)
        store.activeView = .hl
        store.heatmapDisplayState = .init()

        #expect(store.activeLayout == nil)
    }

    // MARK: Assert Cartesian XY render path still passes

    @Test("Cartesian XY render path remains untouched")
    func cartesianXYRenderPathRemainsUntouched() throws {
        let payload = WorkbenchPlotPayload(
            workflowID: "xy",
            workflowDisplayName: "XY Rotation",
            title: "H4 Cartesian Smoke",
            axisMapping: WorkbenchAxisMapping(xField: "X", yField: "Y"),
            series: [
                WorkbenchPlotSeries(
                    label: "Series 1",
                    x: [0.0, 1.0, 2.0],
                    y: [1.0, 2.0, 3.0]
                )
            ]
        )

        let output = try WorkbenchRenderPipeline.render(.init(payload: payload))

        #expect(!output.imageData.isEmpty)
        #expect(output.layout.chartTitle == "H4 Cartesian Smoke")
        #expect(output.layout.xAxisLabel == "X")
        #expect(output.layout.yAxisLabel == "Y")
    }

    // MARK: RSM and Heatmap display state remain separate in JSON

    @Test("RSM pack state does not contain display fields; display state does not contain RSM fields")
    func rsmAndDisplayStateRemainSeparate() throws {
        let config = makePackConfig(
            sourceIdentity: "/tmp/rsm-runtime-separation.dat",
            detectorColumnName: "Detector",
            activeView: .hl,
            displayState: HeatmapTabRenderState(
                titleOverride: "Separation Test",
                colorScaleMode: .log10,
                colormapKey: "inferno"
            )
        )

        let packStateData = try JSONEncoder().encode(config.packState)
        let packStateJSON = String(decoding: packStateData, as: UTF8.self)

        #expect(!packStateJSON.contains("titleOverride"))
        #expect(!packStateJSON.contains("colorScaleMode"))
        #expect(!packStateJSON.contains("colormapKey"))
        #expect(!packStateJSON.contains("zRangeOverride"))
        #expect(!packStateJSON.contains("xLabelOverride"))

        let displayData = try JSONEncoder().encode(config.displayState)
        let displayJSON = String(decoding: displayData, as: UTF8.self)

        #expect(!displayJSON.contains("sourceFileIdentity"))
        #expect(!displayJSON.contains("detectorColumnName"))
        #expect(!displayJSON.contains("activeView"))
    }
}
