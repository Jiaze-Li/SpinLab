import Foundation
import SpinLabCore
import SpinLabDomain

/// 3ω's part in the shared automatic-plot runner (#452). After a 3ω import, every Sample it touched gets
/// one Plot per device (all that device's 3ω Datasets) and, when the Sample comparison (#508) finds a
/// temperature measured on two or more devices with a readable angle, one comparison Plot. Both are
/// drawn by `ThreeOmegaPlotComputation` through `ThreeOmegaFormalFigure` and saved as the same formal
/// Plot the Workbench saves. Only Plots are written; Sample Results still need the user's confirm-write.
///
/// A plot's identity is its Datasets at their revisions: new data gives a new Plot, a user-saved Plot is
/// never touched, and a Plot the user deleted is not redrawn for the same data.
struct ThreeOmegaAutoPlotWorkflow: AutoPlotWorkflowRunning {
    var workflowID: String { ThreeOmegaAutoPlotPreset.workflowID }

    /// One device or one Sample, encoded in the work item's subject.
    enum Subject: Equatable {
        case device(sampleUID: String, device: String)
        case sample(sampleUID: String)

        var id: String {
            switch self {
            case let .device(uid, device): return "device|\(uid)|\(device)"
            case let .sample(uid): return "sample|\(uid)"
            }
        }

        init?(id: String) {
            let parts = id.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            switch (parts.first, parts.count) {
            case ("device", 3): self = .device(sampleUID: parts[1], device: parts[2])
            case ("sample", 2): self = .sample(sampleUID: parts[1])
            default: return nil
            }
        }
    }

    // MARK: Work items

    func workItems(for triggers: [AutoPlotTrigger], rootURL: URL, service: LibraryAssetService) -> [AutoPlotWorkItem] {
        var order: [String] = []
        var bySample: [String: [AutoPlotTrigger]] = [:]
        for trigger in triggers {
            if bySample[trigger.sampleUID] == nil { order.append(trigger.sampleUID) }
            bySample[trigger.sampleUID, default: []].append(trigger)
        }
        return order.flatMap { uid -> [AutoPlotWorkItem] in
            let group = bySample[uid] ?? []
            return sampleItems(
                sampleUID: uid, intentVersion: group.first?.intent.presetVersionID,
                followupIDs: group.compactMap(\.standardizeOperationID), rootURL: rootURL, service: service
            )
        }
    }

    func pendingWorkItems(rootURL: URL, service: LibraryAssetService) -> [AutoPlotWorkItem] {
        guard let run = try? service.autoPlotPresets.beginAutoPlotRun(ThreeOmegaAutoPlotPreset.self, rootURL: rootURL),
              let pending = try? service.pendingAutoPlotFollowups(
                workflowID: workflowID, presetVersionID: run.context.presetVersionID, rootURL: rootURL
              ) else { return [] }
        var order: [String] = []
        var followups: [String: [String]] = [:]
        for row in pending {
            if followups[row.sampleUID] == nil { order.append(row.sampleUID) }
            followups[row.sampleUID, default: []].append(row.standardizeOperationID)
        }
        return order.flatMap {
            sampleItems(sampleUID: $0, intentVersion: run.context.presetVersionID, followupIDs: followups[$0] ?? [], rootURL: rootURL, service: service)
        }
    }

    /// Every attempt one Sample gets: each device it has 3ω Datasets for, then the comparison.
    func sampleItems(
        sampleUID: String, intentVersion: String?, followupIDs: [String], rootURL: URL, service: LibraryAssetService
    ) -> [AutoPlotWorkItem] {
        let devices = (try? Self.hits(sampleUID: sampleUID, rootURL: rootURL, service: service))
            .map { Set($0.map { Self.deviceKey($0) }).sorted() } ?? []
        let subjects = devices.map { Subject.device(sampleUID: sampleUID, device: $0) } + [.sample(sampleUID: sampleUID)]
        return subjects.map { subject in
            AutoPlotWorkItem(
                workflowID: workflowID, subjectID: subject.id, revision: nil, sampleUID: sampleUID,
                intentVersion: intentVersion, label: Self.label(subject), followupIDs: followupIDs
            )
        }
    }

    static func label(_ subject: Subject) -> String {
        switch subject {
        case let .device(_, device): return device.isEmpty ? "3ω files without a device" : "3ω device \(device)"
        case .sample: return "3ω Sample comparison"
        }
    }

    /// Follow-ups close once every attempt that carries them reached a final result.
    func finish(_ results: [(item: AutoPlotWorkItem, result: AutoPlotRunResult)], rootURL: URL, service: LibraryAssetService) {
        var allFinal: [String: Bool] = [:]
        for (item, result) in results {
            for id in item.followupIDs { allFinal[id] = (allFinal[id] ?? true) && result.isFinal }
        }
        let done = allFinal.filter(\.value).map(\.key).sorted()
        try? service.closeAutoPlotFollowups(standardizeOperationIDs: done, rootURL: rootURL)
    }

    // MARK: One attempt

    func run(_ item: AutoPlotWorkItem, rootURL: URL, service: LibraryAssetService) async -> AutoPlotRunResult {
        guard let subject = Subject(id: item.subjectID) else { return .failed("unknown automatic-plot subject", retryable: false) }
        let started: (context: AutoPlotTaskContext, preset: ThreeOmegaAutoPlotPreset)
        do {
            guard let run = try service.autoPlotPresets.beginAutoPlotRun(ThreeOmegaAutoPlotPreset.self, rootURL: rootURL) else {
                return item.intentVersion == nil
                    ? .cancelled("Automatic plotting is off. Turn it on in the 3ω preset first.")
                    : .cancelled("Automatic plotting was turned off.")
            }
            started = run
        } catch {
            return .failed(error.localizedDescription, retryable: true)
        }
        if let version = item.intentVersion, version != started.context.presetVersionID {
            return .cancelled("The preset was changed after this import.")
        }
        let content: Content
        switch await Self.figure(subject: subject, preset: started.preset, rootURL: rootURL, service: service) {
        case let .ended(outcome): return outcome
        case let .made(made): content = made
        }
        return await Task.detached(priority: .utility) {
            Self.publish(content, subject: subject, preset: started.preset, context: started.context, rootURL: rootURL, service: service)
        }.value
    }

    /// A figure ready to save.
    struct Content: Sendable {
        let encoded: StandardizedDatasetContent
        let inputs: [PlotInputRef]
    }

    /// Either a figure to save or the result that ends the attempt (a skip and its reason, a failure).
    enum Figure {
        case made(Content)
        case ended(AutoPlotRunResult)
    }

    /// Loads the Sample's 3ω Datasets, computes and draws the subject's figure, and encodes it as the
    /// Workbench's formal Plot. A skip says why in plain language.
    @MainActor
    static func figure(
        subject: Subject, preset: ThreeOmegaAutoPlotPreset, rootURL: URL, service: LibraryAssetService, sourceIDs: Set<String>? = nil
    ) async -> Figure {
        let tab: ThreeOmegaWorkbenchTab
        let sampleUID: String
        switch subject {
        case let .device(uid, device):
            guard !device.isEmpty else { return .ended(.skipped("These 3ω files name no device, so no per-device plot was made.")) }
            tab = preset.devicePlot == .fieldSweep1omega ? .fieldSweep1omega : .fieldSweep3omega
            sampleUID = uid
        case let .sample(uid):
            tab = preset.comparisonQuantity == .rahe1omega ? .rahe1omegaVsDevice : .rahe3omegaVsDevice
            sampleUID = uid
        }
        let loaded: Loaded
        do {
            loaded = try await Task.detached(priority: .utility) {
                try Self.load(subject: subject, harmonic: preset.harmonic, rootURL: rootURL, service: service, sourceIDs: sourceIDs)
            }.value
        } catch let error as LibraryAssetError {
            switch error {
            case .assetNotFound, .assetNotReady, .ownershipViolation: return .ended(.skipped("The Sample or its measurements are no longer available."))
            default: return .ended(.failed(error.localizedDescription, retryable: true))
            }
        } catch {
            return .ended(.failed(error.localizedDescription, retryable: true))
        }
        guard !loaded.ingestion.fieldSweeps.isEmpty else {
            let reason = loaded.ingestion.warnings.first ?? "no 3ω measurement could be read"
            return .ended(.skipped("Nothing could be analysed: \(reason)"))
        }
        if !loaded.ingestion.fieldSweeps.allSatisfy({ $0.standardInput?.sampleUID == sampleUID }) {
            return .ended(.skipped("A measurement belongs to another Sample now."))
        }

        let figure = Self.drawing(tab: tab, preset: preset, loaded: loaded)
        let prepared: ThreeOmegaFormalFigure.Prepared
        switch figure.outcome {
        case let .prepared(made): prepared = made
        case .empty:
            if tab == .rahe1omegaVsDevice || tab == .rahe3omegaVsDevice {
                return .ended(.skipped("No temperature was measured on two or more devices with a readable angle, so there is nothing to compare."))
            }
            return .ended(.skipped("The figure has nothing to draw."))
        }
        // What the page records for this figure (its manifest cache), not the drawn payload.
        let units = WorkbenchDisplayUnitSettings.restored(preset.displayUnits)
        guard let saved = ThreeOmegaFormalFigure.savedManifestPayload(
            tab, ingestion: loaded.ingestion, workflowID: ThreeOmegaWorkspaceStore.formalWorkflowID, inputFiles: loaded.inputFiles,
            seriesOrder: prepared.visualOrder ?? figure.tabs.state(for: tab).seriesOrder, titleTemplate: preset.titleTemplate,
            titleTokens: loaded.titleTokens, displayUnits: units, methods: figure.methods
        ), let capture = ThreeOmegaFormalFigure.capture(
            tab, ingestion: loaded.ingestion, manifestPayload: saved, libraryRootPath: rootURL.path, rt: nil
        ) else { return .ended(.skipped("A curve in the figure cannot be traced to its data.")) }

        let output: WorkbenchRenderPipeline.Output
        do {
            let input = prepared.input
            output = try await Task.detached(priority: .utility) { try WorkbenchRenderPipeline.render(input) }.value
        } catch {
            return .ended(.failed(error.localizedDescription, retryable: false))
        }
        let science = XYCurvesPlotCodec.ScienceParameters(
            methodID: ThreeOmegaFormalFigure.methodID(tab), fieldUnit: nil, minGapFraction: preset.minGapFraction,
            declaredInputs: ThreeOmegaFormalFigure.declaredInputs(
                tab, harmonic: preset.harmonic, ingestion: loaded.ingestion, deviceTables: loaded.deviceTables, rt: nil,
                focusKey: nil, methods: figure.methods
            )
        )
        do {
            let formal = try XYCurvesFormalPlotContent.make(
                payload: saved, capture: capture, png: output.imageData, display: figure.tabs.state(for: tab),
                science: science, showPlotGrid: figure.tabs.showPlotGrid, legendAnchor: figure.tabs.legendAnchor,
                chartStyleOverrides: figure.tabs.chartStyleOverrides, globalPlotDefaults: preset.globalPlotDefaults,
                workflowID: ThreeOmegaWorkspaceStore.formalWorkflowID, workflowLabel: "3ω", savedAt: Date(), appVersion: AppVersion.current
            )
            return .made(Content(encoded: formal.content, inputs: formal.inputs))
        } catch {
            return .ended(.failed(error.localizedDescription, retryable: false))
        }
    }

    /// What the Workbench would show for these settings: a fresh page's tab state, the preset's style.
    @MainActor
    static func drawing(
        tab: ThreeOmegaWorkbenchTab, preset: ThreeOmegaAutoPlotPreset, loaded: Loaded
    ) -> (outcome: ThreeOmegaFormalFigure.Outcome, tabs: TabRenderManager<ThreeOmegaWorkbenchTab>, methods: ThreeOmegaPlotComputation.Methods) {
        let tabs = TabRenderManager<ThreeOmegaWorkbenchTab>(
            defaultTab: tab, showPlotGrid: preset.showGrid, seriesRenderMode: preset.seriesRenderMode,
            chartStyleOverrides: preset.chartStyleOverrides
        )
        tabs.legendAnchor = preset.legendAnchor
        let settings = ThreeOmegaRendererGlobalSettings(
            workflowID: ThreeOmegaWorkspaceStore.formalWorkflowID, showGrid: preset.showGrid, seriesRenderMode: preset.seriesRenderMode,
            chartStyleOverrides: preset.chartStyleOverrides, globalPlotDefaults: preset.globalPlotDefaults,
            legendAnchor: preset.legendAnchor, minGapFraction: preset.minGapFraction, titleTemplate: preset.titleTemplate,
            titleTokens: loaded.titleTokens, displayUnits: WorkbenchDisplayUnitSettings.restored(preset.displayUnits)
        )
        var methods = ThreeOmegaPlotComputation.Methods()
        methods.rahe1omegaVsDevice = preset.comparisonMethod
        methods.rahe3omegaVsDevice = preset.comparisonMethod
        methods.comparisonView = .byTemperature
        let outcome = ThreeOmegaFormalFigure.prepare(
            tab, ingestion: loaded.ingestion, globalSettings: settings, methods: methods, tabs: tabs,
            tabSnapshot: tabs.displayStateSnapshot(for: tab), fieldSweepSeriesOrder: nil, policy: .clearDisplayOverridesIfSourceChanged
        )
        return (outcome, tabs, methods)
    }

    // MARK: Library reads

    struct Loaded: Sendable {
        let ingestion: ThreeOmegaIngestionResult
        /// The selection's file paths as the page caches them (empty for standard Datasets).
        let inputFiles: [String]
        let titleTokens: [String: String]
        let deviceTables: [String: SampleDeviceGeometry?]
    }

    /// The Sample's 3ω Datasets as the Workbench search lists them; with `sourceIDs`, only those Sources' Datasets.
    static func hits(
        sampleUID: String, rootURL: URL, service: LibraryAssetService, sourceIDs: Set<String>? = nil
    ) throws -> [WorkflowMeasurementSearchHit] {
        try entries(sampleUID: sampleUID, rootURL: rootURL, service: service, sourceIDs: sourceIDs).map { entry, registration in
            SearchWorkflowMeasurementsUseCase.standardHit(entry: entry, registration: registration, displayName: registration.defaultDisplayName)
        }
    }

    /// The catalog rows behind `hits`, with the Workbench registration that reads each one.
    static func entries(
        sampleUID: String, rootURL: URL, service: LibraryAssetService, sourceIDs: Set<String>? = nil
    ) throws -> [(entry: MeasurementCatalogEntry, registration: WorkbenchV2InputRegistration)] {
        let catalog = try service.listMeasurementCatalog(query: MeasurementCatalogQuery(sampleUID: sampleUID), includeSourceOnly: false, rootURL: rootURL)
        return catalog.datasets.compactMap { entry in
            guard entry.sampleUID == sampleUID, sourceIDs.map({ $0.contains(entry.sourceID) }) ?? true,
                  let registration = WorkbenchV2InputRegistry.registration(for: entry),
                  registration.workflowID.lowercased() == ThreeOmegaAutoPlotPreset.workflowID else { return nil }
            return (entry, registration)
        }
    }

    /// The device a hit names, normalised like the 3ω reader (`30deg`, `device2`); empty when none is readable.
    static func deviceKey(_ hit: WorkflowMeasurementSearchHit) -> String {
        let text = TypedConditionAccessor.deviceName(conditions: hit.conditions)
        return text.flatMap { SampleDeviceKey(conditionText: $0)?.canonical } ?? (text ?? "")
    }

    static func load(subject: Subject, harmonic: Int, rootURL: URL, service: LibraryAssetService, sourceIDs: Set<String>? = nil) throws -> Loaded {
        let sampleUID: String
        var hits: [WorkflowMeasurementSearchHit]
        switch subject {
        case let .device(uid, device):
            sampleUID = uid
            hits = try Self.hits(sampleUID: uid, rootURL: rootURL, service: service, sourceIDs: sourceIDs).filter { deviceKey($0) == device }
        case let .sample(uid):
            sampleUID = uid
            hits = try Self.hits(sampleUID: uid, rootURL: rootURL, service: service, sourceIDs: sourceIDs)
        }
        guard !hits.isEmpty else { throw LibraryAssetError.assetNotFound(sampleUID) }
        hits = ThreeOmegaWorkspaceStore.sortedSelectedHits(hits)
        let numericDisplay = hits.first.flatMap { service.libraryStore.loadIndex(from: rootURL)?.sample(matchingDiskKey: $0.sampleKey)?.numericDisplay } ?? [:]
        let ingestion = ThreeOmegaPlotComputation.ingest(
            hits: hits, numericDisplayBySample: hits.first.map { [$0.sampleKey: numericDisplay] } ?? [:], harmonic: harmonic,
            resolveStandard: ThreeOmegaWorkspaceStore.libraryResolver(rootPath: rootURL.path)
        )
        let table = try? LibraryDeviceGeometryService.read(sampleUID: sampleUID, rootURL: rootURL, libraryStore: service.libraryStore)
        return Loaded(
            ingestion: ingestion, inputFiles: hits.map(\.measurementFilePath),
            titleTokens: hits.first.map { ThreeOmegaWorkspaceStore.titleTokens(hit: $0, numericDisplay: numericDisplay) } ?? [:],
            deviceTables: [sampleUID: table ?? nil]
        )
    }

    // MARK: Save

    /// Saves the figure under an identity of what it shows and what it is drawn from. A 1ω figure has its
    /// own kind, so it never shares an identity with the nω figure of the same Datasets. Without a
    /// context (an explicit run, not the automatic one) only the write lease guards the commit.
    static func publish(
        _ content: Content, subject: Subject, preset: ThreeOmegaAutoPlotPreset, context: AutoPlotTaskContext?, rootURL: URL, service: LibraryAssetService
    ) -> AutoPlotRunResult {
        let harmonicSuffix = preset.harmonic == 3 ? "" : "_n\(preset.harmonic)"
        let (kind, key): (String, String) = {
            switch subject {
            case let .device(uid, device): return (preset.devicePlot == .fieldSweep1omega ? "dev1w" : "dev\(harmonicSuffix)", "\(uid)|\(device)")
            case let .sample(uid): return (preset.comparisonQuantity == .rahe1omega ? "cmp1w" : "cmp\(harmonicSuffix)", uid)
            }
        }()
        let operationID = AutoPlotIdentity.operationID(workflowID: ThreeOmegaAutoPlotPreset.workflowID, kind: kind, subject: key, inputs: content.inputs)
        do {
            let outcome: AutoPlotPublishOutcome
            if let context {
                outcome = try service.publishAutoPlot(
                    content: content.encoded, inputs: content.inputs, operationID: operationID,
                    capturedRootURL: rootURL, rootURL: rootURL, context: context
                )
            } else {
                let core = try service.publishPlotCore(
                    content: content.encoded, inputs: content.inputs, operationID: operationID, capturedRootURL: rootURL,
                    rootURL: rootURL, onExistingCommit: .returnReceipt, commitGuard: nil
                )
                outcome = core.alreadyCommitted ? .alreadyPublished : .published(core.result)
            }
            switch outcome {
            case let .published(result): return .published(plotID: result.plotID)
            case .alreadyPublished: return .alreadyPublished
            }
        } catch let error as LibraryAssetError {
            switch error {
            case let .autoPlotCancelled(reason): return .cancelled(reason)
            case let .libraryContextChanged(reason): return .cancelled(reason)
            case .staleRevision: return .skipped("A measurement was corrected before the plot was saved.")
            case .assetNotFound, .assetNotReady, .ownershipViolation:
                return .skipped("A measurement or its Sample is no longer available.")
            default: return .failed(error.localizedDescription, retryable: true)
            }
        } catch {
            return .failed(error.localizedDescription, retryable: true)
        }
    }
}

extension ThreeOmegaWorkspaceStore {
    /// The page's current settings as an automatic-plot preset (not applied, off): the open tab decides which
    /// field sweep a device gets and which quantity the comparison shows; methods, units and style as shown.
    func autoPlotPresetDraft() -> ThreeOmegaAutoPlotPreset {
        let comparison: ThreeOmegaAutoPlotPreset.ComparisonQuantity = tabs.activeTab == .rahe1omegaVsDevice ? .rahe1omega : .rahe3omega
        return ThreeOmegaAutoPlotPreset(
            enabled: false, presetVersionID: "", harmonic: standardRun.harmonic,
            devicePlot: tabs.activeTab == .fieldSweep1omega ? .fieldSweep1omega : .fieldSweepNomega,
            comparisonQuantity: comparison,
            comparisonMethod: comparison == .rahe1omega ? rahe1omegaVsDeviceMethod : rahe3omegaVsDeviceMethod,
            minGapFraction: minGapFraction, displayUnits: displayUnitSettings.persisted() ?? [:], titleTemplate: titleTemplate,
            showGrid: tabs.showPlotGrid, seriesRenderMode: tabs.seriesRenderMode, legendAnchor: tabs.legendAnchor,
            chartStyleOverrides: tabs.chartStyleOverrides, globalPlotDefaults: globalPlotDefaults
        )
    }
}
