import Foundation
import Testing
@testable import SpinLabApp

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

    private func verifyPersistedRunManifest(
        _ manifest: WorkbenchRunManifest,
        expectedInputFiles: [String],
        forbiddenInputFile: String,
        expectedTabKey: String
    ) -> Bool {
        Set(manifest.inputFiles) == Set(expectedInputFiles)
            && !manifest.inputFiles.contains(forbiddenInputFile)
            && manifest.workflowID == WorkflowKey.threeOmega.rawValue
            && manifest.semanticParams["tabKey"] == expectedTabKey
            && manifest.semanticParams["device"] == "0deg"
    }

    @MainActor
    @Test("3ω field-sweep 1ω and 3ω persist selected unstacked/unhidden manifest provenance after rerender")
    func persistedManifestPreservesSelectedProvenanceAcrossRerender() async throws {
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
            workflowID: .threeOmega,
            queryText: "",
            selectedIDs: [hitA.id, hitB.id],
            selectedHits: [hitA, hitB],
            sourceHitCount: 2,
            selectionSource: .canonicalSnapshot
        )

        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.lastLibraryRootPath = libraryDir.path
        store.runAnalysis(selectedHitsSnapshot: snapshot)

        let analyzed = await waitUntil {
            await MainActor.run { !store.isAnalyzing && store.ingestionResult != nil }
        }
        #expect(analyzed, "3ω analysis should complete")
        let sweeps = try #require(store.ingestionResult?.fieldSweeps)
        #expect(sweeps.count == 2)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        for (tab, yKeyPath, expectedTabKey) in [
            (ThreeOmegaWorkbenchTab.fieldSweep1omega, \ThreeOmegaFieldSweepResult.r1omega, ThreeOmegaWorkbenchTab.fieldSweep1omega.stableKey),
            (ThreeOmegaWorkbenchTab.fieldSweep3omega, \ThreeOmegaFieldSweepResult.r3omega, ThreeOmegaWorkbenchTab.fieldSweep3omega.stableKey)
        ] {
            store.tabs.activeTab = tab
            store.rerenderForStyleChange()
            let readyBeforeHide = await waitUntil {
                await MainActor.run { store.activeChartPNG != nil && store.activeChartManifestPayload != nil }
            }
            #expect(readyBeforeHide, "Tab \(tab) should render before hide")

            // Hide the first series on display; manifest must still retain both selected sweeps unhidden & unstacked.
            let model = try #require(store.tabs.output(for: tab).seriesControlModel)
            let hiddenKey = try #require(model.items.first?.id)
            store.updateSeriesVisibility(identityKey: hiddenKey, isVisible: false)
            store.rerenderForStyleChange()

            let rerenderedAfterHide = await waitUntil {
                await MainActor.run {
                    store.tabs.output(for: tab).displayPayload?.series.count == 1
                        && store.activeChartPNG != nil
                }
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

            var didSave = false
            store.persistToLibrary {
                Task { @MainActor in
                    didSave = true
                }
            }
            let saved = await waitUntil {
                await MainActor.run { didSave }
            }
            #expect(saved, "persistToLibrary should complete for \(tab)")

            guard case .success(let trace) = store.persistenceOutcome else {
                Issue.record("Expected .success persistenceOutcome for \(tab), got \(String(describing: store.persistenceOutcome))")
                continue
            }

            let manifestURL = libraryDir.appending(path: trace.manifestPath)
            let manifestData = try Data(contentsOf: manifestURL)
            let persisted = try decoder.decode(WorkbenchRunManifest.self, from: manifestData)

            #expect(
                verifyPersistedRunManifest(
                    persisted,
                    expectedInputFiles: [fileA.path, fileB.path],
                    forbiddenInputFile: fileUnselected.path,
                    expectedTabKey: expectedTabKey
                ),
                "Persisted WorkbenchRunManifest for \(tab) did not preserve expected inputFiles or semanticParams[tabKey]"
            )

            // Negative check on persisted manifest: substituting unselected file must fail.
            var wrongPersisted = persisted
            wrongPersisted.inputFiles = [fileA.path, fileUnselected.path]
            #expect(
                !verifyPersistedRunManifest(
                    wrongPersisted,
                    expectedInputFiles: [fileA.path, fileB.path],
                    forbiddenInputFile: fileUnselected.path,
                    expectedTabKey: expectedTabKey
                ),
                "Negative check: wrong persisted inputFiles must fail"
            )
        }
    }

    @MainActor
    @Test("3ω field-sweep 1ω and 3ω angleSweep mode preserves deviceMode and devices semanticParams after rerender")
    func persistedManifestPreservesAngleSweepSemanticParamsAcrossRerender() async throws {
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
            workflowID: .threeOmega,
            queryText: "",
            selectedIDs: [hit0.id, hit90.id],
            selectedHits: [hit0, hit90],
            sourceHitCount: 2,
            selectionSource: .canonicalSnapshot
        )

        let store = ThreeOmegaWorkspaceStore(workflowID: WorkflowKey.threeOmega.rawValue)
        store.lastLibraryRootPath = libraryDir.path
        store.runAnalysis(selectedHitsSnapshot: snapshot)

        let analyzed = await waitUntil {
            await MainActor.run { !store.isAnalyzing && store.ingestionResult != nil }
        }
        #expect(analyzed, "3ω angleSweep analysis should complete")
        let ingestion = try #require(store.ingestionResult)
        #expect(ingestion.deviceMode == "angleSweep")
        #expect(ingestion.devices == ["0deg", "90deg"])

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        for (tab, yKeyPath, expectedTabKey) in [
            (ThreeOmegaWorkbenchTab.fieldSweep1omega, \ThreeOmegaFieldSweepResult.r1omega, ThreeOmegaWorkbenchTab.fieldSweep1omega.stableKey),
            (ThreeOmegaWorkbenchTab.fieldSweep3omega, \ThreeOmegaFieldSweepResult.r3omega, ThreeOmegaWorkbenchTab.fieldSweep3omega.stableKey)
        ] {
            store.tabs.activeTab = tab
            store.rerenderForStyleChange()
            let rendered = await waitUntil {
                await MainActor.run {
                    store.activeChartPNG != nil
                        && store.activeChartManifestPayload?.semanticParams["deviceMode"] == "angleSweep"
                }
            }
            #expect(rendered, "Tab \(tab) should rerender with angleSweep semanticParams")

            let manifestPayload = try #require(store.activeChartManifestPayload)
            #expect(verifyManifestPayloadMatchesSweeps(manifestPayload, sweeps: ingestion.fieldSweeps, yValues: yKeyPath))

            var didSave = false
            store.persistToLibrary {
                Task { @MainActor in
                    didSave = true
                }
            }
            let saved = await waitUntil {
                await MainActor.run { didSave }
            }
            #expect(saved, "persistToLibrary should complete for \(tab) in angleSweep mode")

            guard case .success(let trace) = store.persistenceOutcome else {
                Issue.record("Expected .success persistenceOutcome for \(tab), got \(String(describing: store.persistenceOutcome))")
                continue
            }

            let manifestURL = libraryDir.appending(path: trace.manifestPath)
            let persisted = try decoder.decode(WorkbenchRunManifest.self, from: Data(contentsOf: manifestURL))

            #expect(Set(persisted.inputFiles) == Set([file0.path, file90.path]))
            #expect(!persisted.inputFiles.contains(fileUnselected.path))
            #expect(persisted.semanticParams["tabKey"] == expectedTabKey)
            #expect(persisted.semanticParams["deviceMode"] == "angleSweep")
            #expect(persisted.semanticParams["devices"] == "0deg,90deg")
            #expect(persisted.semanticParams["device"] == nil)
        }
    }
}
