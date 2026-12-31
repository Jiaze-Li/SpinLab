import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #452: 3ω automatic plots on the shared auto-run setup — one Plot per device, the Sample comparison when
/// it has a comparable group, the same Plot the Workbench saves, and the AFM-era guarantees (inactive until
/// Apply, idempotent, a deleted Plot is not redrawn, only Plots are written). Synthetic data only.
@Suite("3ω automatic plots", .rulesGlobalState)
@MainActor
struct ThreeOmegaAutoPlotTests {
    typealias R = P5bThreeOmegaStandardReadTests

    struct Fixture {
        let e: P2a.Env
        let lease: LibraryWriteLease
        let lockDir: URL
        var root: URL { e.root }
        var service: LibraryAssetService { e.service }
        var uid: String { e.s.uidA }
    }

    private static var steps = 24

    func makeFixture(enabled: Set<String> = ["3w", "RT"]) throws -> Fixture {
        let e = try P2a.makeEnv(enabled: enabled)
        try P2a.writeBook(e, RTFixtures.defaultBookText())
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "t452lease_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDir)
        #expect(lease.acquire(rootURL: e.root) == .writable)
        e.service.writeLease = lease
        return Fixture(e: e, lease: lease, lockDir: lockDir)
    }

    func cleanup(_ f: Fixture) {
        f.lease.release()
        try? FileManager.default.removeItem(at: f.lockDir)
        P2a.cleanup(f.e)
    }

    /// One standardized 3ω Dataset of Sample A; every call gives different bytes.
    @discardableResult
    func addDataset(_ f: Fixture, device: String, temperature: String) throws -> String {
        Self.steps += 1
        return try R.dataset(f.e, lvm: R.lvm(R.fieldsOe(steps: Self.steps)), conditions: R.conditions(device: device, temperature: temperature))
            .identity.datasetID
    }

    func applyPreset(_ f: Fixture, enabled: Bool = true, harmonic: Int? = nil, from store: ThreeOmegaWorkspaceStore? = nil) throws -> ThreeOmegaAutoPlotPreset {
        var preset = (store ?? ThreeOmegaWorkspaceStore(workflowID: "3w")).autoPlotPresetDraft()
        preset.enabled = enabled
        if let harmonic {
            preset.harmonic = harmonic
            preset.devicePlot = .fieldSweepNomega
            preset.comparisonQuantity = .rahe3omega
        }
        return try f.service.applyAutoPlotPreset(preset, rootURL: f.root)
    }

    func runner(_ f: Fixture) -> AutoPlotRunner {
        let runner = AutoPlotRunner(workflows: [ThreeOmegaAutoPlotWorkflow()])
        runner.makeService = { _ in f.service }
        return runner
    }

    func trigger(_ f: Fixture, version: String, op: String? = nil) -> AutoPlotTrigger {
        AutoPlotTrigger(
            datasetIDs: [], datasetRevision: 1, sampleUID: f.uid, intent: AutoPlotIntent(presetVersionID: version, workflowID: "3w"),
            rootURL: f.root, standardizeOperationID: op
        )
    }

    /// Every saved plot, with the picture file next to its decoded curves.
    func plots(_ f: Fixture) throws -> [(row: PlotAssetRow, stored: XYCurvesPlotCodec.StoredPlot, picture: Data?)] {
        try f.service.listPlots(rootURL: f.root).map { row in
            let files = try f.service.loadPlot(plotID: row.record.id, rootURL: f.root).files
            return (row, try XYCurvesPlotCodec.decode(files: files), files[XYCurvesPlotCodec.pngName])
        }
    }

    func sampleJSON(_ f: Fixture) throws -> Data {
        try Data(contentsOf: f.e.s.store.v2SampleDirectoryURL(f.root, sampleUID: f.uid).appending(path: "sample.json"))
    }

    func results(_ runner: AutoPlotRunner) -> [String: AutoPlotRunResult] {
        Dictionary(runner.reports.map { ($0.subjectID, $0.result) }, uniquingKeysWith: { _, last in last })
    }

    // MARK: Per device and per Sample

    @Test("After an import: one Plot per device and one comparison; a re-run adds nothing; Sample Results untouched")
    func perDeviceAndComparison() async throws {
        let f = try makeFixture(); defer { cleanup(f) }
        try addDataset(f, device: "0deg", temperature: "10")
        try addDataset(f, device: "30deg", temperature: "10")
        try addDataset(f, device: "30deg", temperature: "150")
        let before = try sampleJSON(f)
        let preset = try applyPreset(f)

        let runner = runner(f)
        runner.enqueue(triggers: [trigger(f, version: preset.presetVersionID), trigger(f, version: preset.presetVersionID)], libraryStore: f.e.s.store)
        await runner.waitUntilIdle()
        let first = results(runner)
        #expect(first.count == 3, "\(runner.reports.map(\.displayText))")
        #expect(first.values.allSatisfy { if case .published = $0 { return true } else { return false } }, "\(runner.reports.map(\.displayText))")

        let stored = try plots(f)
        let methods = stored.map(\.stored.manifest.science.methodID).sorted()
        // A fresh page shows R(1ω) and compares R_AHE(nω): that is what its draft asks for.
        #expect(preset.devicePlot == .fieldSweep1omega && preset.comparisonQuantity == .rahe3omega)
        #expect(methods == ["3w_field_sweep_1omega_v1", "3w_field_sweep_1omega_v1", "3w_rahe_nomega_vs_device_v1"])
        let comparison = try #require(stored.first { $0.stored.manifest.science.methodID.contains("vs_device") })
        #expect(comparison.row.inputs.count == 2)   // the two 10 K sweeps; the 150 K one has no partner
        #expect(comparison.stored.manifest.science.declaredInputs?["comparison.view"] == "byTemperature")
        let device30 = try #require(stored.first { $0.row.inputs.count == 2 && $0.stored.manifest.science.methodID.contains("field_sweep") })
        #expect(device30.stored.series.count == 2)
        #expect(try XYCurvesPlotCodec.render(stored: comparison.stored, styleDefaults: [:]).pdfData.isEmpty == false)

        runner.enqueue(triggers: [trigger(f, version: preset.presetVersionID)], libraryStore: f.e.s.store)
        await runner.waitUntilIdle()
        #expect(results(runner).values.allSatisfy { $0 == .alreadyPublished })
        #expect(try f.service.listPlots(rootURL: f.root).count == 3)
        #expect(try sampleJSON(f) == before)
    }

    @Test("A Sample without a comparable group gets no comparison Plot; the report says why")
    func noComparableGroup() async throws {
        let f = try makeFixture(); defer { cleanup(f) }
        try addDataset(f, device: "30deg", temperature: "10")
        try addDataset(f, device: "30deg", temperature: "150")
        let preset = try applyPreset(f)
        let runner = runner(f)
        runner.enqueue(triggers: [trigger(f, version: preset.presetVersionID)], libraryStore: f.e.s.store)
        await runner.waitUntilIdle()
        #expect(try f.service.listPlots(rootURL: f.root).count == 1)
        guard case let .skipped(reason) = results(runner)["sample|\(f.uid)"] else {
            Issue.record("expected a skipped comparison: \(runner.reports.map(\.displayText))"); return
        }
        #expect(reason.contains("two or more devices"))
        #expect(reason.contains("comparable"), "An unavailable comparison does not prove measurements are missing")
    }

    @Test("A deleted automatic Plot is not redrawn; new data later gives new Plots and never touches a user-saved one")
    func deletedNotRedrawnNewDataPlotted() async throws {
        let f = try makeFixture(); defer { cleanup(f) }
        try addDataset(f, device: "0deg", temperature: "10")
        try addDataset(f, device: "30deg", temperature: "10")
        let preset = try applyPreset(f)
        let runner = runner(f)
        runner.enqueue(triggers: [trigger(f, version: preset.presetVersionID)], libraryStore: f.e.s.store)
        await runner.waitUntilIdle()
        let comparison = try #require(try plots(f).first { $0.stored.manifest.science.methodID.contains("vs_device") })
        let plan = try f.service.planAssetDeletion(target: .plot(comparison.row.record.id), rootURL: f.root)
        _ = try f.service.commitAssetDeletion(target: .plot(comparison.row.record.id), plan: plan, operationID: "del-452", rootURL: f.root)
        let kept = try f.service.listPlots(rootURL: f.root).map(\.record)

        runner.enqueue(triggers: [trigger(f, version: preset.presetVersionID)], libraryStore: f.e.s.store)
        await runner.waitUntilIdle()
        #expect(results(runner)["sample|\(f.uid)"] == .alreadyPublished)
        #expect(try f.service.listPlots(rootURL: f.root).map(\.record) == kept)

        try addDataset(f, device: "60deg", temperature: "10")
        runner.enqueue(triggers: [trigger(f, version: preset.presetVersionID)], libraryStore: f.e.s.store)
        await runner.waitUntilIdle()
        let after = results(runner)
        if case .published = after["sample|\(f.uid)"] {} else { Issue.record("new comparison expected: \(runner.reports.map(\.displayText))") }
        if case .published = after["device|\(f.uid)|60deg"] {} else { Issue.record("new device plot expected") }
        #expect(after["device|\(f.uid)|0deg"] == .alreadyPublished)
        let now = try f.service.listPlots(rootURL: f.root)
        #expect(now.count == kept.count + 2)
        for record in kept { #expect(now.contains { $0.record == record }) }
    }

    // MARK: Preset and intent

    @Test("Inactive until Apply and switched on; an import records the 3ω intent; recovery plots it and closes the follow-up")
    func presetIntentAndRecovery() async throws {
        let f = try makeFixture(); defer { cleanup(f) }
        let coordinator = V2SourceStandardizationCoordinator(service: f.service, rootURL: f.root)
        #expect(coordinator.currentAutoPlotIntent(workflowID: "3w") == nil)
        let runner = runner(f)
        try addDataset(f, device: "30deg", temperature: "10")
        runner.enqueue(triggers: [trigger(f, version: "never-applied")], libraryStore: f.e.s.store)
        await runner.waitUntilIdle()
        #expect(runner.reports.allSatisfy { if case .cancelled = $0.result { return true } else { return false } })
        #expect(try f.service.listPlots(rootURL: f.root).isEmpty)

        _ = try applyPreset(f, enabled: false)
        #expect(coordinator.currentAutoPlotIntent(workflowID: "3w") == nil)
        let on = try f.service.autoPlotPresets.setAutoPlotEnabled(true, for: ThreeOmegaAutoPlotPreset.self, rootURL: f.root)
        #expect(coordinator.currentAutoPlotIntent(workflowID: "3w") == AutoPlotIntent(presetVersionID: on.presetVersionID, workflowID: "3w"))
        #expect(coordinator.currentAutoPlotIntent(workflowID: "AFM") == nil)   // AFM has no preset of its own here

        let name = "SL1_0deg_3w_10K.lvm"
        Self.steps += 1
        let file = try WP1SourceIngestTests.writeFile(R.lvm(R.fieldsOe(steps: Self.steps)), name: name)
        let source = try f.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: f.uid, operationID: "ing-452",
                context: SourceContextInput(workflowID: "3w", workflowOrigin: .manual, conditions: R.conditions(device: "0deg")),
                effectiveChannels: nil
            ), rootURL: f.root
        ).sourceID
        let outcome = try coordinator.standardize(
            sourceID: source, sampleUID: f.uid, operationID: "ing-452-std", fileName: name, confirmedWorkflowID: "3w",
            autoPlotIntent: coordinator.currentAutoPlotIntent(workflowID: "3w")
        )
        let trigger = try #require(outcome.autoPlotTrigger)
        #expect(trigger.intent.workflowID == "3w" && trigger.standardizeOperationID == "ing-452-std")
        let pending = try f.service.pendingAutoPlotFollowups(workflowID: "3w", presetVersionID: on.presetVersionID, rootURL: f.root)
        #expect(pending == [PendingAutoPlotFollowup(standardizeOperationID: "ing-452-std", sampleUID: f.uid)])
        // The AFM recovery query never sees a 3ω intent.
        #expect(try f.service.pendingAutoPlotIntents(presetVersionID: on.presetVersionID, format: MeasurementTableCodec.format, rootURL: f.root).isEmpty)

        // The app stopped before the trigger ran: opening the Library again plots it.
        let restarted = self.runner(f)
        restarted.recover(rootURL: f.root, libraryStore: f.e.s.store)
        await restarted.waitUntilIdle()
        #expect(try f.service.listPlots(rootURL: f.root).count == 3, "\(restarted.reports.map(\.displayText))")
        #expect(try f.service.pendingAutoPlotFollowups(workflowID: "3w", presetVersionID: on.presetVersionID, rootURL: f.root).isEmpty)
        #expect(try f.service.followupStates(sourceID: source, rootURL: f.root)["ing-452-std"] == "done")
    }

    @Test("A 3ω intent is not recorded for a file confirmed into another workflow")
    func intentOnlyForItsWorkflow() throws {
        let f = try makeFixture(); defer { cleanup(f) }
        let coordinator = V2SourceStandardizationCoordinator(service: f.service, rootURL: f.root)
        _ = try applyPreset(f)
        let intent = try #require(coordinator.currentAutoPlotIntent(workflowID: "3w"))
        Self.steps += 1
        let file = try WP1SourceIngestTests.writeFile(R.lvm(R.fieldsOe(steps: Self.steps)), name: "SL1_0deg_3w_10K.lvm")
        let source = try f.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: f.uid, operationID: "ing-452-other",
                context: SourceContextInput(workflowID: "3w", workflowOrigin: .manual, conditions: R.conditions(device: "0deg")),
                effectiveChannels: nil
            ), rootURL: f.root
        ).sourceID
        let outcome = try coordinator.standardize(
            sourceID: source, sampleUID: f.uid, operationID: "ing-452-other-std", fileName: "SL1_0deg_3w_10K.lvm",
            confirmedWorkflowID: "RT", autoPlotIntent: intent
        )
        #expect(outcome.autoPlotTrigger == nil)
        #expect(try f.service.pendingAutoPlotFollowups(workflowID: "3w", presetVersionID: intent.presetVersionID, rootURL: f.root).isEmpty)
    }

    @Test("An intent written before #452 is AFM's; a 3ω intent keeps its workflow")
    func intentDecoding() throws {
        let old = try JSONDecoder().decode(AutoPlotIntent.self, from: Data(#"{"presetVersionID":"v1"}"#.utf8))
        #expect(old.workflowID == nil && old.effectiveWorkflowID == "afm")
        #expect(String(decoding: try JSONEncoder().encode(old), as: UTF8.self) == #"{"presetVersionID":"v1"}"#)
        let new = AutoPlotIntent(presetVersionID: "v2", workflowID: "3w")
        #expect(try JSONDecoder().decode(AutoPlotIntent.self, from: try JSONEncoder().encode(new)) == new)
    }

    // MARK: Parity with the Workbench

    func analyze(_ store: ThreeOmegaWorkspaceStore, _ hits: [WorkflowMeasurementSearchHit]) async throws {
        store.runAnalysis(selectedHitsSnapshot: WorkbenchSelectedHitsSnapshot( selectedHits: hits
        ))
        for _ in 0..<800 where store.isAnalyzing || store.isRefreshingTransportDerivedPlots { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!store.isAnalyzing)
    }

    func saveFromWorkbench(_ f: Fixture, _ store: ThreeOmegaWorkspaceStore, tab: ThreeOmegaWorkbenchTab) async throws -> (stored: XYCurvesPlotCodec.StoredPlot, picture: Data?) {
        store.tabs.activeTab = tab
        for _ in 0..<400 where store.tabs.activeImageData == nil { try await Task.sleep(for: .milliseconds(10)) }
        let before = Set(try f.service.listPlots(rootURL: f.root).map(\.record.id))
        store.saveFormalPlot(mode: .new, currentRootURL: f.root, service: f.service)
        for _ in 0..<500 where store.isSavingFormalPlot { try await Task.sleep(for: .milliseconds(10)) }
        let saved = try #require(try plots(f).first { !before.contains($0.row.record.id) }, "\(store.saveMessage ?? "")")
        return (saved.stored, saved.picture)
    }

    func expectSamePlot(_ auto: XYCurvesPlotCodec.StoredPlot, _ workbench: XYCurvesPlotCodec.StoredPlot) {
        let a = auto.manifest, w = workbench.manifest
        #expect(auto.series == workbench.series)
        #expect(a.curves == w.curves)
        #expect(a.inputs == w.inputs)
        #expect(a.title == w.title && a.xAxisLabel == w.xAxisLabel && a.yAxisLabel == w.yAxisLabel)
        #expect(a.science.methodID == w.science.methodID && a.science.minGapFraction == w.science.minGapFraction)
        var declared = w.science.declaredInputs ?? [:]
        declared["focusedDevice"] = nil   // the Workbench page's α/β focus; automation computes no α/β
        #expect(a.science.declaredInputs == declared)
        #expect(a.display == w.display)
        #expect(a.showPlotGrid == w.showPlotGrid && a.legendAnchor == w.legendAnchor && a.chartStyleOverrides == w.chartStyleOverrides)
    }

    @Test("A comparison curve over Datasets of several Samples names no Sample; one Sample is kept")
    func comparisonCurveSample() {
        #expect(ThreeOmegaFormalFigure.comparisonCurveSampleUID(["d1": "S-A", "d2": "S-A"]) == "S-A")
        #expect(ThreeOmegaFormalFigure.comparisonCurveSampleUID(["d1": "S-A", "d2": "S-B"]).isEmpty)
        #expect(ThreeOmegaFormalFigure.comparisonCurveSampleUID([:]).isEmpty)
    }

    @Test("Parity: the automatic device and comparison Plots equal what the Workbench saves for the same Datasets and settings")
    func parityWithWorkbench() async throws {
        let f = try makeFixture(); defer { cleanup(f) }
        try addDataset(f, device: "0deg", temperature: "10")
        try addDataset(f, device: "30deg", temperature: "10")
        try addDataset(f, device: "30deg", temperature: "150")
        let all = try ThreeOmegaAutoPlotWorkflow.hits(sampleUID: f.uid, rootURL: f.root, service: f.service)

        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.root.path
        store.rahe3omegaVsDeviceMethod = .window
        try await analyze(store, all.filter { ThreeOmegaAutoPlotWorkflow.deviceKey($0) == "30deg" })
        let deviceFromWorkbench = try await saveFromWorkbench(f, store, tab: .fieldSweep3omega)
        try await analyze(store, all)
        let comparisonFromWorkbench = try await saveFromWorkbench(f, store, tab: .rahe3omegaVsDevice)
        let preset = try applyPreset(f, from: store)
        #expect(preset.comparisonMethod == .window && preset.comparisonQuantity == .rahe3omega)
        // The comparison tab was open, so the draft names the nω field sweep for devices (the page's default).
        #expect(preset.devicePlot == .fieldSweepNomega)

        let workbenchIDs = Set(try f.service.listPlots(rootURL: f.root).map(\.record.id))
        let runner = runner(f)
        runner.enqueue(triggers: [trigger(f, version: preset.presetVersionID)], libraryStore: f.e.s.store)
        await runner.waitUntilIdle()
        let auto = try plots(f).filter { !workbenchIDs.contains($0.row.record.id) }
        #expect(auto.count == 3, "\(runner.reports.map(\.displayText))")
        let autoDevice = try #require(auto.first { $0.stored.manifest.science.methodID.contains("field_sweep") && $0.row.inputs.count == 2 })
        let autoComparison = try #require(auto.first { $0.stored.manifest.science.methodID.contains("vs_device") })
        expectSamePlot(autoDevice.stored, deviceFromWorkbench.stored)
        expectSamePlot(autoComparison.stored, comparisonFromWorkbench.stored)
        #expect(autoDevice.picture != nil && autoDevice.picture == deviceFromWorkbench.picture)
        #expect(autoComparison.picture != nil && autoComparison.picture == comparisonFromWorkbench.picture)
    }

    // MARK: Evidence (opt-in)

    /// Writes the 3ω preset sheet and the automatic Plots of the synthetic fixture as PNGs (#452 acceptance 5).
    @Test(
        "Evidence: render the 3ω preset sheet and the automatic Plots",
        .enabled(if: ProcessInfo.processInfo.environment["SPINLAB_AUTOPLOT_RENDER_DIR"] != nil, "SPINLAB_AUTOPLOT_RENDER_DIR not set")
    )
    func renderEvidence() async throws {
        let out = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPINLAB_AUTOPLOT_RENDER_DIR"]), isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let f = try makeFixture(); defer { cleanup(f) }
        try addDataset(f, device: "0deg", temperature: "10")
        try addDataset(f, device: "30deg", temperature: "10")
        try addDataset(f, device: "60deg", temperature: "10")
        try addDataset(f, device: "30deg", temperature: "150")
        let preset = try applyPreset(f)
        let runner = runner(f)
        runner.enqueue(triggers: [trigger(f, version: preset.presetVersionID)], libraryStore: f.e.s.store)
        await runner.waitUntilIdle()
        for (index, plot) in try plots(f).enumerated() {
            try #require(plot.picture).write(to: out.appending(path: "auto_plot_\(index)_\(plot.stored.manifest.science.methodID).png"))
        }

        let appState = SpinLabAppState()
        let sheet = ThreeOmegaAutoPlotPresetSheet(isPresented: .constant(true)).environment(\.appContext, appState)
        let hosting = NSHostingView(rootView: sheet)
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
        for _ in 0..<5 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: out.appending(path: "preset_sheet_3w.png"))
        try Data(preset.summaryLines.joined(separator: "\n").utf8).write(to: out.appending(path: "preset_summary.txt"))
    }

    /// Runs the 3ω automation over every Sample of a *copy* of a real Library and prints counts only.
    /// Never point it at the real Library: it applies a preset and saves Plots.
    @Test(
        "Real Library copy: 3ω auto run over all 3ω Samples (opt-in, counts only)",
        .enabled(if: ProcessInfo.processInfo.environment["SPINLAB_AUTOPLOT_LIBRARY_COPY"] != nil, "SPINLAB_AUTOPLOT_LIBRARY_COPY not set")
    )
    func realLibraryCopyRun() async throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPINLAB_AUTOPLOT_LIBRARY_COPY"]), isDirectory: true)
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "t452real_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDir)
        #expect(lease.acquire(rootURL: root) == .writable)
        defer { lease.release(); try? FileManager.default.removeItem(at: lockDir) }
        // The copy may predate the current database schema; the app upgrades it on its first write, so do that here.
        _ = try LibraryAssetDatabase.open(rootURL: root, createIfMissing: false, upgrade: true)
        let service = LibraryAssetService(libraryStore: LibraryStore())
        service.writeLease = lease
        var draft = ThreeOmegaWorkspaceStore(workflowID: "3w").autoPlotPresetDraft()
        draft.enabled = true
        let preset = try service.applyAutoPlotPreset(draft, rootURL: root)
        let catalog = try service.listMeasurementCatalog(includeSourceOnly: false, rootURL: root)
        let samples = Set(catalog.datasets.filter { WorkbenchV2InputRegistry.registration(for: $0)?.workflowID == "3w" }.map(\.sampleUID)).sorted()
        let plotsBefore = try service.listPlots(rootURL: root).count
        let runner = AutoPlotRunner(workflows: [ThreeOmegaAutoPlotWorkflow()])
        runner.makeService = { _ in service }
        let start = Date()
        runner.enqueue(triggers: samples.map {
            AutoPlotTrigger(datasetIDs: [], datasetRevision: 1, sampleUID: $0, intent: AutoPlotIntent(presetVersionID: preset.presetVersionID, workflowID: "3w"), rootURL: root)
        }, libraryStore: LibraryStore())
        await runner.waitUntilIdle()
        var counts: [String: Int] = [:]
        var reasons: [String: Int] = [:]
        for report in runner.reports {
            let kind = report.subjectID.hasPrefix("sample|") ? "comparison" : "device"
            switch report.result {
            case .published: counts["\(kind) published", default: 0] += 1
            case .alreadyPublished: counts["\(kind) already", default: 0] += 1
            case let .skipped(reason): counts["\(kind) skipped", default: 0] += 1; reasons["\(kind): \(reason)", default: 0] += 1
            case let .failed(reason, _): counts["\(kind) failed", default: 0] += 1; reasons["FAILED \(kind): \(reason)", default: 0] += 1
            case let .cancelled(reason): counts["\(kind) cancelled", default: 0] += 1; reasons["CANCELLED \(kind): \(reason)", default: 0] += 1
            }
        }
        print("T452-REAL samples=\(samples.count) plotsBefore=\(plotsBefore) plotsAfter=\(try service.listPlots(rootURL: root).count) seconds=\(Int(Date().timeIntervalSince(start)))")
        for (key, value) in counts.sorted(by: { $0.key < $1.key }) { print("T452-REAL count \(key)=\(value)") }
        for (key, value) in reasons.sorted(by: { $0.key < $1.key }) { print("T452-REAL reason \(value)x \(key)") }
        #expect(counts.keys.allSatisfy { !$0.hasSuffix("failed") && !$0.hasSuffix("cancelled") })
    }

    @Test("2ω and 3ω automatic plots on the same Datasets keep distinct receipts, labels, and reopen settings")
    func distinctHarmonicsKeepDistinctAutoPlots() async throws {
        let f = try makeFixture(); defer { cleanup(f) }
        Self.steps += 1
        _ = try R.dataset(f.e, csv: R.csv(R.fieldsOe(steps: Self.steps), harmonics: ["1", "2", "3"], temperature: "30"),
                          conditions: R.conditions(device: "0deg", temperature: "30"))
        Self.steps += 1
        _ = try R.dataset(f.e, csv: R.csv(R.fieldsOe(steps: Self.steps), harmonics: ["1", "2", "3"], temperature: "30"),
                          conditions: R.conditions(device: "30deg", temperature: "30"))

        let p3 = try applyPreset(f, harmonic: 3)
        let r3 = runner(f)
        r3.enqueue(triggers: [trigger(f, version: p3.presetVersionID)], libraryStore: f.e.s.store)
        await r3.waitUntilIdle()
        let plotsAfter3 = try plots(f)
        #expect(plotsAfter3.count == 3) // 2 device plots + 1 comparison plot for 3ω

        let p2 = try applyPreset(f, harmonic: 2)
        let r2 = runner(f)
        r2.enqueue(triggers: [trigger(f, version: p2.presetVersionID)], libraryStore: f.e.s.store)
        await r2.waitUntilIdle()
        let plotsAfter2 = try plots(f)
        #expect(plotsAfter2.count == 6) // 3 more distinct plots for 2ω; 3ω plots untouched
        let harmonics = Set(plotsAfter2.compactMap { $0.stored.manifest.science.declaredInputs?["harmonic"] })
        #expect(harmonics == ["2", "3"])

        // Saved 2ω device & comparison plots carry 2ω labels, renderStored succeeds, and reopen restores harmonic=2.
        let plots2w = plotsAfter2.filter { $0.stored.manifest.science.declaredInputs?["harmonic"] == "2" }
        #expect(plots2w.count == 3)
        for item in plots2w {
            #expect(item.stored.manifest.yAxisLabel.contains("2ω"))
            _ = try ThreeOmegaWorkspaceStore.renderStored(item.stored, styleDefaults: [:])
            let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
            store.prepareToOpenFormalPlot(
                manifest: item.stored.manifest,
                target: FormalPlotReplaceTarget(plotID: item.row.record.id, expectedRevision: 1, expectedInputs: []),
                libraryRootPath: f.root.path
            )
            #expect(store.standardRun.harmonic == 2)
        }
    }

    /// Opt-in isolated verifier for any local multi-folder 123w/3w batch directory (zero real data in repo).
    /// Reads the source directory read-only, imports into a fresh temporary V2 Library, verifies slicing,
    /// dual-harmonic (2ω & 3ω) comparison, formal plot save/reopen, and cleans up the temp Library.
    @Test(
        "Isolated local batch verification (opt-in via SPINLAB_THREE_OMEGA_BATCH_DIR)",
        .enabled(if: ProcessInfo.processInfo.environment["SPINLAB_THREE_OMEGA_BATCH_DIR"] != nil, "SPINLAB_THREE_OMEGA_BATCH_DIR not set")
    )
    func isolatedLocalBatchVerification() async throws {
        let batchURL = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPINLAB_THREE_OMEGA_BATCH_DIR"]), isDirectory: true)
        let filter = InboxImportFilterService()
        let keptURLs = filter.scanMeasurementSourceFiles(
            from: [batchURL],
            allowedFileExtensions: ["csv"],
            ignoredFileExtensions: ["png", "log", "txt", "json"]
        )
        #expect(!keptURLs.isEmpty)

        let f = try makeFixture(); defer { cleanup(f) }
        var sampleUIDs: [String: String] = [:]
        var sourceCount = 0
        var datasetCount = 0
        var rowCounts: Set<Int> = []

        for fileURL in keptURLs {
            let parsed = withBundledRules { provider in
                FilenameRuleParser(ruleSet: provider.ruleSet()).parse(from: fileURL)
            }
            let sampleKey = try #require(parsed.folderDerivedSampleKeys.first)
            let device: String?
            if case let .text(text)? = parsed.typedConditions["device"] {
                device = text
            } else {
                device = nil
            }
            #expect(parsed.workflowID?.lowercased() == "3w")
            let uid: String
            if let existing = sampleUIDs[sampleKey] {
                uid = existing
            } else {
                let sample = try AssetTestSupport.makeSample(store: f.e.s.store, root: f.root, batch: sampleKey)
                uid = try #require(sample.sampleUID)
                sampleUIDs[sampleKey] = uid
            }

            var conds: [String: ContextConditionValue] = [:]
            if let device {
                conds[ConditionFieldCatalog.deviceID] = ContextConditionValue(value: device, origin: .manual)
            }
            let ingested = try f.service.ingestSource(
                SourceIngestRequest(
                    sourceFileURL: fileURL, targetSampleUID: uid, operationID: UUID().uuidString,
                    context: SourceContextInput(workflowID: "3w", workflowOrigin: .manual, conditions: conds),
                    effectiveChannels: nil
                ), rootURL: f.root
            )
            sourceCount += 1
            let std = try P2a.standardize(f.e, ingested.sourceID, name: fileURL.lastPathComponent, adapter: DelimitedTextStandardizationAdapter())
            datasetCount += std.datasetIDs.count
            for dsID in std.datasetIDs {
                let resolved = try P2a.resolve(f.e, dsID)
                if let field = try? resolved.requireUniqueColumn(SemanticColumnQuery(quantity: .externalMagneticField, role: .sweepAxis)) {
                    rowCounts.insert(field.values.count)
                }
            }
        }

        print("BATCH-VERIFY samples=\(sampleUIDs.count) sources=\(sourceCount) datasets=\(datasetCount) rowCounts=\(rowCounts.sorted())")
        // Eligibility is per harmonic. A missing fit can exclude just one comparison.
        struct ExpectedPlot: Hashable {
            let samples: [String]
            let harmonic: String
            let method: String
            let datasets: Set<String>
        }
        var expected = Set<ExpectedPlot>()
        let comparisonMethod = ThreeOmegaWorkspaceStore(workflowID: "3w").autoPlotPresetDraft().comparisonMethod
        for sampleKey in sampleUIDs.keys.sorted() {
            let uid = sampleUIDs[sampleKey]!
            let hits = try ThreeOmegaAutoPlotWorkflow.hits(sampleUID: uid, rootURL: f.root, service: f.service)
            let ing3 = ThreeOmegaPlotComputation.ingest(hits: hits, harmonic: 3, resolveStandard: ThreeOmegaWorkspaceStore.libraryResolver(rootPath: f.root.path))
            let ing2 = ThreeOmegaPlotComputation.ingest(hits: hits, harmonic: 2, resolveStandard: ThreeOmegaWorkspaceStore.libraryResolver(rootPath: f.root.path))
            for (harmonic, sweeps) in [("3", ing3.fieldSweeps), ("2", ing2.fieldSweeps)] {
                for group in Dictionary(grouping: sweeps, by: \.device).values {
                    expected.insert(ExpectedPlot(samples: [uid], harmonic: harmonic, method: "3w_field_sweep_nomega_v1",
                                                 datasets: Set(group.map(\.stableSourceRef))))
                }
                let comparison = ThreeOmegaSampleComparison.compute(
                    sweeps: sweeps, quantity: .rahe3omega, method: comparisonMethod
                )
                let refs = comparison.plottedSourceRefs(view: .byTemperature)
                if !refs.isEmpty {
                    expected.insert(ExpectedPlot(samples: [uid], harmonic: harmonic, method: "3w_rahe_nomega_vs_device_v1", datasets: refs))
                }
            }
            let cmp3WA = ThreeOmegaSampleComparison.compute(sweeps: ing3.fieldSweeps, quantity: .rahe3omega, method: .window)
            let cmp3HFE = ThreeOmegaSampleComparison.compute(sweeps: ing3.fieldSweeps, quantity: .rahe3omega, method: .highField)
            let cmp2WA = ThreeOmegaSampleComparison.compute(sweeps: ing2.fieldSweeps, quantity: .rahe3omega, method: .window)

            func diffNV(_ result: ThreeOmegaSampleComparison.Result, targetT: Double) -> String {
                guard let g = result.comparableGroups.first(where: { abs($0.temperatureK - targetT) < 1.0 }),
                      let p0 = g.points.first(where: { abs(($0.angle ?? -999) - 0) < 0.5 }),
                      let p30 = g.points.first(where: { abs(($0.angle ?? -999) - 30) < 0.5 }) else { return "n/a" }
                // R_AHE (Ohm) * I_rms (A) * 1e9 = V_AHE (nV)
                let v0 = p0.value * p0.currentA * 1e9
                let v30 = p30.value * p30.currentA * 1e9
                return String(format: "%+.1f", v30 - v0)
            }
            print("BATCH-SAMPLE \(sampleKey) sweeps=\(ing3.fieldSweeps.count) cmp3=\(cmp3WA.comparableGroups.count) cmp2=\(cmp2WA.comparableGroups.count) | 3w70WA=\(diffNV(cmp3WA, targetT: 70)) 3w70HFE=\(diffNV(cmp3HFE, targetT: 70)) 3w30WA=\(diffNV(cmp3WA, targetT: 30)) 2w70WA=\(diffNV(cmp2WA, targetT: 70))")
        }

        // Run auto-plot for both 3ω and 2ω across all samples in the isolated copy.
        let p3 = try applyPreset(f, harmonic: 3)
        let r3 = runner(f)
        r3.enqueue(triggers: sampleUIDs.values.sorted().map {
            AutoPlotTrigger(datasetIDs: [], datasetRevision: 1, sampleUID: $0, intent: AutoPlotIntent(presetVersionID: p3.presetVersionID, workflowID: "3w"), rootURL: f.root)
        }, libraryStore: f.e.s.store)
        await r3.waitUntilIdle()
        let plots3 = try plots(f).count

        let p2 = try applyPreset(f, harmonic: 2)
        let r2 = runner(f)
        r2.enqueue(triggers: sampleUIDs.values.sorted().map {
            AutoPlotTrigger(datasetIDs: [], datasetRevision: 1, sampleUID: $0, intent: AutoPlotIntent(presetVersionID: p2.presetVersionID, workflowID: "3w"), rootURL: f.root)
        }, libraryStore: f.e.s.store)
        await r2.waitUntilIdle()
        let allPlots = try plots(f)
        print("BATCH-PLOTS after3w=\(plots3) totalAfter2w=\(allPlots.count)")
        #expect(!expected.isEmpty)
        #expect(plots3 == expected.filter { $0.harmonic == "3" }.count)
        #expect(allPlots.count == expected.count)
        for plot in allPlots {
            let science = plot.stored.manifest.science
            let key = ExpectedPlot(samples: plot.row.sampleUIDs, harmonic: science.declaredInputs?["harmonic"] ?? "",
                                   method: science.methodID, datasets: Set(plot.row.inputs.map(\.datasetID)))
            #expect(expected.remove(key) != nil)
        }
        #expect(expected.isEmpty)
    }
}
