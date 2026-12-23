import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Task 11 P5b §2 (4, 5): the Workbench store on standard Datasets — Plot save/reopen with the RT binding,
/// K10 staleness when device dimensions change, and the α/β offered for a Sample Result. Synthetic data only.
@Suite("3ω Workbench on standard Datasets")
@MainActor
struct P5bThreeOmegaStoreFlowTests {
    typealias R = P5bThreeOmegaStandardReadTests

    struct Fixture {
        let e: P2a.Env
        let lease: LibraryWriteLease
        let lockDir: URL
        let hits: [WorkflowMeasurementSearchHit]
        let rtHit: WorkflowMeasurementSearchHit
    }

    /// `v3Step`: how much the 3ω loop grows from one temperature to the next. With 0 every loop has the same height, and then
    /// the scaling law gives β = 0 exactly.
    func makeFixture(temperatures: [String] = ["10", "150", "300"], v3Step: Double = 0) throws -> Fixture {
        let e = try P2a.makeEnv(enabled: ["3w", "RT"])
        try P2a.writeBook(e, RTFixtures.defaultBookText())
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "p5blease_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDir)
        #expect(lease.acquire(rootURL: e.root) == .writable)
        e.service.writeLease = lease
        var ids: [String] = []
        for (index, t) in temperatures.enumerated() {
            let resolved = try R.dataset(e, lvm: R.lvm(R.fieldsOe(steps: 24 + index), v3Scale: 1 + v3Step * Double(index)), conditions: R.conditions(temperature: t))
            ids.append(resolved.identity.datasetID)
        }
        let rtSource = try P2a.ingest(e, name: "smp_RT.lvm", bytes: RTFixtures.lvm(), channels: nil)
        let rtID = try #require(try P2a.standardize(e, rtSource, name: "smp_RT.lvm").datasetIDs.first)
        let all = try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
            rootURL: e.root, libraryAccess: e.s.store, textTokens: [], numericTerms: [], displayNameByID: [:]
        )
        return Fixture(
            e: e, lease: lease, lockDir: lockDir, hits: all.filter { ids.contains($0.id) }, rtHit: try #require(all.first { $0.id == rtID })
        )
    }

    func cleanup(_ f: Fixture) {
        f.lease.release()
        try? FileManager.default.removeItem(at: f.lockDir)
        P2a.cleanup(f.e)
    }

    func run(_ store: ThreeOmegaWorkspaceStore, _ hits: [WorkflowMeasurementSearchHit]) async throws {
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot(
            workflowID: store.workflowID, queryText: "", selectedIDs: Set(hits.map(\.id)), selectedHits: hits,
            sourceHitCount: hits.count, selectionSource: .canonicalSnapshot
        ))
        for _ in 0..<800 where store.isAnalyzing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!store.isAnalyzing)
    }

    func settle(_ store: ThreeOmegaWorkspaceStore) async throws {
        for _ in 0..<800 where store.isAnalyzingRT || store.isRefreshingTransportDerivedPlots {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func setGeometry(_ f: Fixture, lxx: Double) throws {
        let service = LibraryResultService(libraryStore: f.e.s.store)
        let uid = f.e.s.uidA
        let source = SampleResultSource(sampleUID: uid, datasetID: f.hits[0].id, revision: 1)
        let sample = try service.resolveV2AssignmentTarget(sampleUID: uid, sources: [source], rootURL: f.e.root)
        var table = SampleDeviceGeometry()
        var row = SampleDeviceGeometry.Device(angleDeg: 30, number: nil)
        row.lxxUm = lxx; row.lxyUm = 21; row.thicknessNm = 30
        table.devices = [row]
        _ = try service.setDeviceGeometry(table, expected: sample.deviceGeometry, sample: sample, rootURL: f.e.root)
    }

    @Test("A saved 3ω Plot declares harmonic, dimensions and RT; changing the dimensions makes it stale, an equal write does not")
    func geometryMakesPlotStale() async throws {
        let f = try makeFixture(); defer { cleanup(f) }
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        store.tabs.activeTab = .fieldSweep3omega
        try await settle(store)
        store.selectRTHit(f.rtHit)
        try await settle(store)
        store.tabs.activeTab = .fieldSweep3omega
        let capture = try #require(store.analysisCapture, "\(store.analysisMessage ?? "")")
        #expect(capture.auxiliaryInputs.map(\.datasetID) == [f.rtHit.id])
        store.saveFormalPlot(mode: .new, currentRootURL: f.e.root, service: f.e.service)
        for _ in 0..<500 where store.isSavingFormalPlot { try await Task.sleep(for: .milliseconds(10)) }
        let row = try #require(try f.e.service.listPlots(rootURL: f.e.root).first, "\(store.saveMessage ?? "")")
        let stored = try XYCurvesPlotCodec.decode(files: try f.e.service.loadPlot(plotID: row.record.id, rootURL: f.e.root).files)
        let declared = try #require(stored.manifest.science.declaredInputs)
        #expect(declared["harmonic"] == "3" && declared["rt.dataset"] == f.rtHit.id)
        #expect(declared["focusedDevice"] == store.standardPlan?.focusKey)
        let key = SampleDeviceGeometry.declarationKey(sampleUID: f.e.s.uidA, device: "30deg")
        #expect(declared[key] != nil)
        #expect(try XYCurvesPlotCodec.render(stored: stored, styleDefaults: [:]).pdfData.isEmpty == false)

        try setGeometry(f, lxx: 26)   // the same dimensions again
        #expect(try f.e.service.listPlots(rootURL: f.e.root).first?.record.liveState == "current")
        try setGeometry(f, lxx: 27)
        #expect(try f.e.service.listPlots(rootURL: f.e.root).first?.record.liveState == "stale")
        let curves = try XYCurvesPlotCodec.decode(files: try f.e.service.loadPlot(plotID: row.record.id, rootURL: f.e.root).files)
        #expect(curves.series.map(\.y) == stored.series.map(\.y))   // a stored Plot's curves stay as saved
    }

    @Test("A Plot that cannot be read does not stop the others from going stale; the warning names it (#397)")
    func unreadablePlotIsNamed() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        try await settle(store)
        store.selectRTHit(f.rtHit)
        try await settle(store)
        store.tabs.activeTab = .fieldSweep3omega
        for _ in 0..<2 {
            store.saveFormalPlot(mode: .new, currentRootURL: f.e.root, service: f.e.service)
            for _ in 0..<500 where store.isSavingFormalPlot { try await Task.sleep(for: .milliseconds(10)) }
        }
        let rows = try f.e.service.listPlots(rootURL: f.e.root)
        try #require(rows.count == 2, "\(store.saveMessage ?? "")")
        let broken = rows[0].record, readable = rows[1].record
        try Data("not a manifest".utf8).write(to: f.e.root.appending(path: broken.storageRelPath + "/" + XYCurvesPlotCodec.manifestName))

        let service = LibraryResultService(libraryStore: f.e.s.store)
        let source = SampleResultSource(sampleUID: f.e.s.uidA, datasetID: f.hits[0].id, revision: 1)
        let sample = try service.resolveV2AssignmentTarget(sampleUID: f.e.s.uidA, sources: [source], rootURL: f.e.root)
        var table = try #require(sample.deviceGeometry)
        table.devices[0].lxxUm = 27
        let warning = try #require(try service.setDeviceGeometry(table, expected: sample.deviceGeometry, sample: sample, rootURL: f.e.root))
        #expect(warning.contains(broken.originalFilename ?? broken.id) && warning.contains("1 Plot(s)"), "\(warning)")
        let after = Dictionary(uniqueKeysWithValues: try f.e.service.listPlots(rootURL: f.e.root).map { ($0.record.id, $0.record.liveState) })
        #expect(after[readable.id] == "stale")
        #expect(after[broken.id] == "current")
    }

    @Test("Reopening a Plot restores harmonic and the RT it declared, with no new choice")
    func rtBindingPersists() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        try await settle(store)
        store.selectRTHit(f.rtHit)
        try await settle(store)
        store.tabs.activeTab = .fieldSweep3omega
        store.saveFormalPlot(mode: .new, currentRootURL: f.e.root, service: f.e.service)
        for _ in 0..<500 where store.isSavingFormalPlot { try await Task.sleep(for: .milliseconds(10)) }
        let row = try #require(try f.e.service.listPlots(rootURL: f.e.root).first, "\(store.saveMessage ?? "")")
        let stored = try XYCurvesPlotCodec.decode(files: try f.e.service.loadPlot(plotID: row.record.id, rootURL: f.e.root).files)

        let reopened = ThreeOmegaWorkspaceStore(workflowID: "3w")
        reopened.prepareToOpenFormalPlot(manifest: stored.manifest, target: try #require(store.openedFormalPlot), libraryRootPath: f.e.root.path)
        try await run(reopened, f.hits)
        for _ in 0..<800 where reopened.cachedRTResult == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reopened.cachedRTResult?.standardInput?.datasetID == f.rtHit.id)
        #expect(reopened.standardRun.notice == nil)
        #expect(reopened.openedFormalPlot?.plotID == row.record.id)

        // Replacing the opened Plot with the same data and RT succeeds.
        for _ in 0..<500 where reopened.isFigureOutOfDate || reopened.figurePNG == nil { try await Task.sleep(for: .milliseconds(10)) }
        reopened.saveFormalPlot(mode: .replace(try #require(reopened.openedFormalPlot)), currentRootURL: f.e.root, service: f.e.service)
        for _ in 0..<500 where reopened.isSavingFormalPlot { try await Task.sleep(for: .milliseconds(10)) }
        #expect(reopened.saveMessage == "Replaced the plot in the Library.", "\(reopened.saveMessage ?? "")")
    }

    @Test("α/β is offered with device, dimensions and RT in its conditions; a dimension change outdates the offer")
    func resultOffer() async throws {
        let f = try makeFixture(v3Step: 0.5); defer { cleanup(f) }
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        try await settle(store)
        store.selectRTHit(f.rtHit)
        try await settle(store)
        let plan = try #require(store.standardPlan)
        #expect(plan.isReady && plan.device == "30deg", "\(plan.blockers)")
        let segment = try #require(store.scalingResult?.segments.first)
        let alpha = try #require(store.resultCandidate(segment: segment, metric: .alpha))
        #expect(alpha.conditions["device"] == "30deg" && alpha.conditions["harmonic"] == "3ω")
        #expect(alpha.conditions["geometry"]?.contains("26.0") == true && alpha.conditions["rt"]?.contains(f.rtHit.fileName) == true)
        #expect(Set(alpha.sources.map(\.datasetID)) == Set(f.hits.map(\.id) + [f.rtHit.id]) && alpha.sources.count == f.hits.count + 1)
        #expect(alpha.sources.allSatisfy { $0.sampleUID == f.e.s.uidA && $0.revision == 1 })
        #expect(store.isCurrent(alpha))
        // The write panel accepts a Result Definition in the same unit, for α and β.
        let beta = try #require(store.resultCandidate(segment: segment, metric: .beta))
        // Number × unit is the fitted physical quantity: no display multiplier hides in the number.
        let micrometre = 1e-6, centimetre = 1e-2
        #expect(alpha.unit == "Ω·μm³·cm²·V⁻²·S⁻²" && beta.unit == "Ω·μm³·V⁻²")
        #expect(abs(alpha.value * pow(micrometre, 3) * pow(centimetre, 2) / segment.alpha - 1) < 1e-12)
        #expect(abs(beta.value * pow(micrometre, 3) / segment.beta - 1) < 1e-12)
        for offered in [alpha, beta] {
            #expect(ResultUnitConversion.convert(offered.value, from: offered.unit, to: offered.unit) == .identical(value: offered.value))
        }
        #expect(ResultUnitConversion.convert(alpha.value, from: alpha.unit, to: beta.unit).writableValue == nil)

        store.setDeviceDimension(.lxx, to: 30)
        try await settle(store)
        #expect(!store.isCurrent(alpha))
        let moved = try #require(store.scalingResult?.segments.first)
        // The fit's slope does not depend on Lxx; its intercept goes as Lxx².
        let again = try #require(store.resultCandidate(segment: moved, metric: .alpha))
        #expect(abs(again.value / alpha.value - 1) < 1e-9)
        let movedBeta = try #require(store.resultCandidate(segment: moved, metric: .beta))
        #expect(abs(movedBeta.value / beta.value - pow(30.0 / 26.0, 2)) < 1e-9)

        // Clearing the device's own dimension removes that override only.
        store.setDeviceDimension(.lxx, to: nil)
        let table = try #require(try LibraryDeviceGeometryService.read(sampleUID: f.e.s.uidA, rootURL: f.e.root, libraryStore: f.e.s.store))
        #expect(table.devices.count == 1 && table.devices[0].lxxUm == nil && table.devices[0].lxyUm == 21)
    }

    @Test("Clearing a typed dimension keeps the device's row, and the Sample defaults apply again")
    func clearingKeepsDeviceRow() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        // The device is registered without any value of its own.
        let service = LibraryResultService(libraryStore: f.e.s.store)
        let source = SampleResultSource(sampleUID: f.e.s.uidA, datasetID: f.hits[0].id, revision: 1)
        let sample = try service.resolveV2AssignmentTarget(sampleUID: f.e.s.uidA, sources: [source], rootURL: f.e.root)
        var table = SampleDeviceGeometry()
        table.defaults = .init(lxxUm: 26, lxyUm: 21, thicknessNm: 30)
        table.devices = [.init(angleDeg: 30)]
        _ = try service.setDeviceGeometry(table, expected: sample.deviceGeometry, sample: sample, rootURL: f.e.root)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        try await settle(store)
        store.selectRTHit(f.rtHit)
        try await settle(store)

        store.setDeviceDimension(.lxx, to: 40)
        try await settle(store)
        store.setDeviceDimension(.lxx, to: nil)
        try await settle(store)
        let saved = try #require(try LibraryDeviceGeometryService.read(sampleUID: f.e.s.uidA, rootURL: f.e.root, libraryStore: f.e.s.store))
        #expect(saved == table)
        let plan = try #require(store.standardPlan)
        #expect(plan.isReady && plan.dimensions?.lxxUm == .init(value: 26, origin: .sampleDefault), "\(plan.blockers)")
    }

    @Test("Dimensions edited in the Library: the earlier offer is outdated, and a saved Plot declares the new ones")
    func dimensionsChangedInLibrary() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        try await settle(store)
        store.selectRTHit(f.rtHit)
        try await settle(store)
        let segment = try #require(store.scalingResult?.segments.first)
        let alpha = try #require(store.resultCandidate(segment: segment, metric: .alpha))
        #expect(store.isCurrent(alpha))

        try setGeometry(f, lxx: 40)   // as the Library page does; the open Workbench is not told

        // The write panel asks this at the moment of writing; no new value mixes the old fit with the new dimensions.
        #expect(!store.isCurrent(alpha))
        #expect(store.resultCandidate(segment: segment, metric: .alpha) == nil)
        store.tabs.activeTab = .fieldSweep3omega
        store.saveFormalPlot(mode: .new, currentRootURL: f.e.root, service: f.e.service)
        for _ in 0..<500 where store.isSavingFormalPlot { try await Task.sleep(for: .milliseconds(10)) }
        let row = try #require(try f.e.service.listPlots(rootURL: f.e.root).first, "\(store.saveMessage ?? "")")
        let declared = try #require(try XYCurvesPlotCodec.decode(files: try f.e.service.loadPlot(plotID: row.record.id, rootURL: f.e.root).files)
            .manifest.science.declaredInputs)
        #expect(declared[SampleDeviceGeometry.declarationKey(sampleUID: f.e.s.uidA, device: "30deg")]?.contains("lxx=40.0") == true, "\(declared)")

        try await run(store, f.hits)
        try await settle(store)
        store.selectRTHit(f.rtHit)
        try await settle(store)
        let fresh = try #require(store.scalingResult?.segments.first.flatMap { store.resultCandidate(segment: $0, metric: .alpha) })
        #expect(fresh.conditions["geometry"]?.contains("40.0") == true && fresh.value != alpha.value)
    }

    @Test("Reopening a legacy formal Plot without focusedDevice decodes safely and clears stale focus")
    func legacyFormalPlotWithoutFocusedDeviceDecodesSafely() throws {
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.standardRun.focusedDevice = "previous-device"
        let manifest = XYCurvesPlotCodec.Manifest(
            schemaVersion: XYCurvesPlotCodec.schemaVersion,
            format: XYCurvesPlotCodec.format,
            title: "Saved 3ω",
            resolvedTitle: "Saved 3ω",
            savedAt: Date(timeIntervalSince1970: 1_700_000_000),
            appVersion: "7.0.0",
            workflowID: ThreeOmegaWorkspaceStore.formalWorkflowID,
            workflowLabel: "3ω",
            xAxisLabel: "B (T)",
            yAxisLabel: "R (Ω)",
            channelSummary: "ch1",
            inputs: [],
            sampleUIDs: [],
            curves: [],
            science: XYCurvesPlotCodec.ScienceParameters(
                methodID: "3w_field_sweep_nomega_v1",
                fieldUnit: nil,
                minGapFraction: 0.15,
                declaredInputs: ["harmonic": "3"]
            ),
            display: TabRenderState(),
            showPlotGrid: true,
            legendAnchor: "top-right",
            chartStyleOverrides: [:],
            globalPlotDefaults: [:],
            curvesSHA256: "",
            curvesByteLength: 0
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(manifest)
        let decoded = try XYCurvesPlotCodec.decodeManifest(encoded)
        #expect(decoded.science.declaredInputs?["focusedDevice"] == nil)

        store.prepareToOpenFormalPlot(
            manifest: decoded,
            target: FormalPlotReplaceTarget(plotID: "p1", expectedRevision: 1, expectedInputs: []),
            libraryRootPath: "/tmp/unused"
        )
        #expect(store.standardRun.focusedDevice == nil)
    }

    @Test("The RT search box offers standard RT files under their names, and no field sweeps")
    func rtSearchOffersStandardRT() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        let workbench = WorkbenchFeatureStore(libraryRepository: LibraryRepository(persistence: LocalPersistenceStub(archivedRecords: [], projects: [])))
        let runtime = workbench.secondaryInputRuntime
        let slot = WorkbenchSecondaryInputSearchRuntime.rtSlotID
        // The Sample's name matches its field sweeps too.
        runtime.setQuery(f.e.s.sampleA.batchId, forSlot: slot)
        runtime.runSearch(forSlot: slot, libraryRootPath: f.e.root.path)
        for _ in 0..<500 where runtime.isSearching(forSlot: slot) { try await Task.sleep(for: .milliseconds(10)) }
        let found = runtime.results(forSlot: slot)
        #expect(found.map(\.id) == [f.rtHit.id], "\(runtime.message(forSlot: slot) ?? "")")
        #expect(found.first?.fileName == "smp_RT.lvm")
    }

    @Test("A reopened Plot's missing RT is not replaced by another one")
    func missingRTIsNotSubstituted() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        try setGeometry(f, lxx: 26)
        // The one RT of the sweeps' device: a run with nothing else to go on would take it.
        let source = try P2a.ingest(f.e, name: "dev_RT.lvm", bytes: RTFixtures.lvm(temperature: ["300", "5", "150"]), channels: nil)
        _ = try f.e.service.amendSourceContext(
            sourceID: source, operationID: "dev", changes: SourceContextAmendment(conditions: ["device": "30deg"]), rootURL: f.e.root)
        let only = try #require(try P2a.standardize(f.e, source, name: "dev_RT.lvm").datasetIDs.first)
        let control = ThreeOmegaWorkspaceStore(workflowID: "3w")
        control.lastLibraryRootPath = f.e.root.path
        try await run(control, f.hits)
        try await settle(control)
        #expect(control.selectedRTHit?.id == only, "\(control.standardRun.notice ?? "")")   // the unique one is taken by itself

        let reopened = ThreeOmegaWorkspaceStore(workflowID: "3w")
        reopened.lastLibraryRootPath = f.e.root.path
        reopened.standardRun.restoredRTDatasetID = "ds_gone"
        try await run(reopened, f.hits)
        try await settle(reopened)
        #expect(reopened.selectedRTHit == nil && reopened.cachedRTResult == nil && reopened.scalingResult == nil)
        #expect(reopened.standardRun.notice?.contains("no longer available") == true, "\(reopened.standardRun.notice ?? "")")
    }

    @Test("A selection with two devices is analysed; α/β is for one device at a time and Next Device moves it")
    func severalDevicesAnalysed() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        let other = try R.dataset(f.e, lvm: R.lvm(R.fieldsOe(steps: 30)), conditions: R.conditions(device: "60deg", temperature: "10"))
        let mixed = f.hits + (try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
            rootURL: f.e.root, libraryAccess: f.e.s.store, textTokens: [], numericTerms: [], displayNameByID: [:]
        ).filter { $0.id == other.identity.datasetID })
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        try await settle(store)
        store.selectRTHit(f.rtHit)
        try await settle(store)
        #expect(store.standardPlan?.isReady == true)

        // Both devices are read and plotted; α/β stays on the first (30deg), so its RT is kept.
        try await run(store, mixed)
        try await settle(store)
        #expect(store.ingestionResult?.fieldSweeps.count == 3, "\(store.analysisMessage ?? "")")
        let plan = try #require(store.standardPlan)
        #expect(plan.devices.count == 2 && plan.device == "30deg" && plan.sweeps.count == 2 && plan.isReady)
        #expect(store.selectedRTHit?.id == f.rtHit.id && store.scalingResult != nil)

        // Next Device: α/β for 60deg, which has no row in the device table and no RT of its own.
        let next = try #require(store.nextStandardDevice)
        store.focusStandardDevice(next.key)
        try await settle(store)
        #expect(store.standardPlan?.device == "60deg" && store.ingestionResult?.fieldSweeps.count == 3)
        #expect(store.selectedRTHit == nil && store.scalingResult == nil, "the RT was chosen for device 30deg only")
        #expect(store.standardPlan?.blockers.contains { $0.contains("no row") } == true)
        #expect(store.nextStandardDevice?.key == plan.focusKey, "it wraps round to the first device")

        // The 30deg dimensions are offered for 60deg; pressing it types them into 60deg's row of the Sample.
        let reuse = try #require(store.reusableDimensions)
        #expect(reuse.deviceName == "30deg" && reuse.geometry == ThreeOmegaGeometry(lxx: 26, lxy: 21, dNm: 30))
        store.useLastDimensions()
        try await settle(store)
        #expect(store.standardPlan?.blockers.contains { $0.contains("no row") } == false, "\(store.standardPlan?.blockers ?? [])")
        #expect(store.standardPlan?.geometry == ThreeOmegaGeometry(lxx: 26, lxy: 21, dNm: 30) && store.reusableDimensions == nil)
    }

    @Test("The RT the user chose stays when the same device is analysed again")
    func rtKeptForSameDevice() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        // Chosen before the first run: used by that run.
        store.selectRTHit(f.rtHit)
        for _ in 0..<500 where store.isAnalyzingRT { try await Task.sleep(for: .milliseconds(10)) }
        try await run(store, f.hits)
        try await settle(store)
        #expect(store.cachedRTResult?.standardInput?.datasetID == f.rtHit.id)

        // Analyse again (fewer temperatures): same device of the same Sample, so the choice is kept and α/β follows.
        try await run(store, [f.hits[0], f.hits[1]])
        try await settle(store)
        #expect(store.cachedRTResult?.standardInput?.datasetID == f.rtHit.id)
        #expect(store.scalingResult != nil && store.standardPlan?.isReady == true)
    }

    @Test("An RT chosen after a run, or read while the next run is read, gives α/β for that run and the next")
    func rtChosenAfterRunGivesAlphaBeta() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        try await settle(store)
        store.selectRTHit(f.rtHit)
        try await settle(store)
        #expect(store.ingestionResult?.rtResult != nil)
        #expect(store.scalingResult != nil && store.standardPlan?.isReady == true)

        // Analyse again before the RT is read again: whichever finishes first, the new run gets the RT.
        store.selectRTHit(f.rtHit)
        try await run(store, [f.hits[0], f.hits[1]])
        try await settle(store)
        #expect(store.cachedRTResult?.standardInput?.datasetID == f.rtHit.id)
        #expect(store.ingestionResult?.rtResult != nil)
        #expect(store.scalingResult != nil && store.standardPlan?.isReady == true)
    }

    @Test("An RT chosen while several devices are shown goes when one other device is analysed")
    func rtChosenForSeveralDevicesGoesForAnother() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        let other = try R.dataset(f.e, lvm: R.lvm(R.fieldsOe(steps: 30)), conditions: R.conditions(device: "60deg", temperature: "10"))
        let otherHit = try #require(try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
            rootURL: f.e.root, libraryAccess: f.e.s.store, textTokens: [], numericTerms: [], displayNameByID: [:]
        ).first { $0.id == other.identity.datasetID })
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits + [otherHit])
        try await settle(store)
        store.selectRTHit(f.rtHit)
        try await settle(store)
        #expect(store.cachedRTResult?.standardInput?.datasetID == f.rtHit.id)

        try await run(store, [otherHit])
        try await settle(store)
        #expect(store.standardPlan?.devices.count == 1)
        #expect(store.cachedRTResult?.standardInput?.datasetID != f.rtHit.id, "the RT was not chosen for device 60deg")
        #expect(store.selectedRTHit?.id != f.rtHit.id)
    }

    @Test("Changing the harmonic analyses the last selection again, also after one that gave no sweep; the typed geometry is never overwritten (#403)")
    func harmonicReanalysesAndGeometryStaysTyped() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        let typed = ThreeOmegaGeometry(lxx: 7, lxy: 8, dNm: 9)
        store.geometry = typed
        try await run(store, f.hits)
        store.selectRTHit(f.rtHit)
        try await settle(store)
        #expect(store.shownGeometry.lxx == 26 && store.geometry == typed)

        store.setStandardHarmonic(5)
        for _ in 0..<800 where store.isAnalyzing || store.ingestionResult?.fieldSweeps.isEmpty == false {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.standardRun.harmonic == 5 && store.ingestionResult?.fieldSweeps.isEmpty == true)
        #expect(store.ingestionResult?.warnings.joined().contains("no 5ω signal") == true)

        // A harmonic that gave no sweep does not keep the next choice from running.
        store.setStandardHarmonic(3)
        for _ in 0..<800 where store.isAnalyzing || store.ingestionResult?.fieldSweeps.isEmpty != false {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.standardRun.harmonic == 3 && store.shownHarmonic == 3)
        #expect(store.ingestionResult?.fieldSweeps.count == 2, "\(store.analysisMessage ?? "")")
        for tab in [ThreeOmegaWorkbenchTab.fieldSweep1omega, .fieldSweep3omega] {
            #expect(store.tabs.output(for: tab).imageData != nil, "the field sweeps are drawn again for \(tab)")
        }
        store.clearPlot()
        #expect(store.geometry == typed)
    }

    @Test("A two-channel RT file gives one Dataset per device; the sweeps' device is taken by itself")
    func perChannelRTBindsByDevice() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        let rt = RTPerChannelTests()
        let source = try rt.ingest(f.e, [rt.channel("ch1", "60deg"), rt.channel("ch2", "30deg")], name: "two_RT.dat")
        let made = try rt.datasets(f.e, try P2a.standardize(f.e, source, name: "two_RT.dat"))
        try setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        try await settle(store)
        #expect(store.pendingSaveQuestion == nil)
        #expect(store.cachedRTResult?.standardInput?.datasetID == made["ch2"]?.identity.datasetID, "\(store.standardRun.notice ?? "")")
        #expect(store.cachedRTResult?.standardInput?.channelID == "ch2")
        #expect(store.standardPlan?.isReady == true, "\(store.standardPlan?.blockers ?? [])")
        #expect(store.scalingResult?.segments.isEmpty == false)
    }

    @Test("An RT Dataset still holding several channels is not bound, and no channel is picked")
    func severalChannelRTRefused() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        var old = f.rtHit
        old.channels = ["ch1", "ch2"]
        store.selectRTHit(old)
        #expect(store.selectedRTHit == nil && store.cachedRTResult == nil && store.pendingSaveQuestion == nil)
        #expect(store.rtAnalysisMessage?.contains("holds 2 channels") == true, "\(store.rtAnalysisMessage ?? "")")
    }

    @Test("A Dataset that is not an RT cannot be bound as the RT; the reason is shown")
    func nonRTRefused() async throws {
        let f = try makeFixture(temperatures: ["10", "150"]); defer { cleanup(f) }
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await run(store, f.hits)
        store.selectRTHit(f.hits[0])
        for _ in 0..<500 where store.isAnalyzingRT { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.cachedRTResult == nil && store.selectedRTHit == nil)
        #expect(store.rtAnalysisMessage?.contains("no RT curve") == true)
    }
}
