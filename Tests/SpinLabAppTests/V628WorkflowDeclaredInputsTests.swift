import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

@Suite("Workflow declared inputs (#407 Step 1)")
struct V628WorkflowDeclaredInputsTests {

    private func loadBundledRuleSet() throws -> FilenameRuleSet {
        let result = loadSeededRulesForTest()
        var ruleSet = result.ruleSet
        _ = ruleSet.compile()
        return ruleSet
    }

    @Test("Bundled workflow.json declares shared device and per-workflow inputs, while afm omits device")
    func bundledWorkflowDeclarations() throws {
        let defs = try withTempRulesDirectory(prefix: "SL-v628-wf") { _, paths in
            seedBundledRulesForTest(at: paths)
            return WorkflowDefinitionStore(fileURL: paths.workflowURL).loadResult().definitions
        }
        let byID = Dictionary(uniqueKeysWithValues: defs.map { ($0.id, $0) })

        #expect(byID["MR"]?.declaredInputs.contains(where: { $0.id == "device" }) == true)
        #expect(byID["ahe"]?.declaredInputs.contains(where: { $0.id == "device" }) == true)
        #expect(byID["3w"]?.declaredInputs.contains(where: { $0.id == "device" }) == true)
        let threeOmegaTempSources = byID["3w"]?.declaredInputs.filter { $0.id == "temperature" }.map(\.source)
        #expect(threeOmegaTempSources == [.instrumentLabel, .filenameToken])
        #expect(byID["3w"]?.conditionFields.filter { $0.definitionID == "temperature" }.count == 1)
        #expect(byID["RT"]?.declaredInputs.contains(where: { $0.id == "temperature" && $0.source == .instrumentLabel }) == true)
        #expect(byID["XY"]?.declaredInputs.contains(where: { $0.id == "phiOffset" && $0.source == .filenameToken && $0.unit == "deg" }) == true)
        #expect(byID["IV"]?.declaredInputs.contains(where: { $0.id == "field" && $0.source == .instrumentLabel && $0.unit == "T" }) == true)
        #expect(byID["afm"]?.declaredInputs.isEmpty == true)
        #expect(byID["rsm"]?.declaredInputs.isEmpty == true)
    }

    @Test("AHE and MR keep the exact LVM temperature or short token and leave absent temperatures unknown")
    func aheAndMRTemperatureHints() throws {
        let parser = FilenameRuleParser(ruleSet: try loadBundledRuleSet())
        for workflow in ["AHE", "MR"] {
            let stem = "/tmp/PN101_111_0deg_\(workflow)"
            let labelled = parser.parse(from: URL(fileURLWithPath: stem + "_80K_T_50.003 K_Iac_0.001 A.lvm"))
            #expect(labelled.typedConditions["temperature"] == .quantity(50.003, unit: "K"))
            let short = parser.parse(from: URL(fileURLWithPath: stem + "_300K_scan.lvm"))
            #expect(short.typedConditions["temperature"] == .quantity(300, unit: "K"))
            let unknown = parser.parse(from: URL(fileURLWithPath: stem + "_Iac_0.001 A.lvm"))
            #expect(unknown.typedConditions["temperature"] == nil)
        }
    }

    @Test("Instrument-labelled values are recognized by label first and masked from short-token scanning")
    func instrumentLabelMaskingAndExactValues() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)

        // Position_0.000000 degree must be ignored and NOT read as device; 180deg is the device.
        // T_50.004 K is read exact without rounding; Iac/Vg/Ig are ignored.
        let url = URL(fileURLWithPath: "/tmp/20260430140313PN80_001_180deg_3w__Position_0.000000 degree_Iac_0.001000 A_T_50.004 K_Vg_0.000000 V_Ig_0.000000 A.lvm")
        let hints = parser.parse(from: url)

        #expect(hints.typedConditions["device"] == .text("180deg"))
        #expect(hints.typedConditions["temperature"] == .quantity(50.004, unit: "K"))
        #expect(hints.typedConditions["current"] == nil)
        #expect(hints.typedConditions["field"] == nil)
    }

    @Test("3w temperature prefers T_ instrument label and falls back to UnitBook short token when absent")
    func threeOmegaTemperaturePriorityAndShortTokenFallback() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)

        // PN104-style with T_ label (plus an extra 100K short token): T_ label wins and short token is not read.
        let pn104WithExtraShortToken = URL(fileURLWithPath: "/tmp/20260813123456_PN104_110_90deg_3w_100K_Position_0.000000 degree_Iac_0.001000 A_T_90.004 K_Vg_0.000000 V_Ig_0.000000 A.lvm")
        let pn104Hints = parser.parse(from: pn104WithExtraShortToken)
        #expect(pn104Hints.typedConditions["device"] == .text("90deg"))
        #expect(pn104Hints.typedConditions["temperature"] == .quantity(90.004, unit: "K"))

        // SL135-style legacy LVM without T_ label: falls back to short token 100K via UnitBook.
        let sl135URL = URL(fileURLWithPath: "/tmp/SL135_3w_device10_2mA_100K_20251117071431.lvm")
        let sl135Hints = parser.parse(from: sl135URL)
        #expect(sl135Hints.typedConditions["temperature"] == .quantity(100.0, unit: "K"))
        #expect(sl135Hints.typedConditions["current"] == nil)
        #expect(sl135Hints.typedConditions["device"] == nil)

        // Short token in Celsius converts to Kelvin via UnitBook.
        let celsiusURL = URL(fileURLWithPath: "/tmp/SL135_3w_device10_2mA_25C_20251117071431.lvm")
        let celsiusHints = parser.parse(from: celsiusURL)
        #expect(celsiusHints.typedConditions["temperature"].map {
            if case .quantity(let v, let u) = $0 { return u == "K" && abs(v - 298.15) < 1e-9 }
            return false
        } == true)
    }

    @Test("IV LVM H_... Oe converts to Tesla via UnitBook and XY 90shift resolves to 90 deg")
    func unitBookConversionAndPhiOffset() throws {
        let ruleSet = try loadBundledRuleSet()
        let parser = FilenameRuleParser(ruleSet: ruleSet)

        let ivURL = URL(fileURLWithPath: "/tmp/PN80_30deg_IV_H_25000 Oe_T_10 K.lvm")
        let ivHints = parser.parse(from: ivURL)
        #expect(ivHints.typedConditions["device"] == .text("30deg"))
        #expect(ivHints.typedConditions["field"] == .quantity(2.5, unit: "T"))
        #expect(ivHints.typedConditions["temperature"] == .quantity(10.0, unit: "K"))

        let xyURL = URL(fileURLWithPath: "/tmp/PN80_wafer_xy_90shift_T_80 K.lvm")
        let xyHints = parser.parse(from: xyURL)
        #expect(xyHints.typedConditions["device"] == .text("wafer"))
        #expect(xyHints.typedConditions["phiOffset"] == .quantity(90.0, unit: "deg"))
        #expect(xyHints.typedConditions["temperature"] == .quantity(80.0, unit: "K"))

        // afm does not declare device
        let afmURL = URL(fileURLWithPath: "/tmp/PN80_30deg_sample.ibw")
        let afmHints = parser.parse(from: afmURL)
        #expect(afmHints.typedConditions["device"] == nil)
    }

    @Test("TypedConditionAccessor reads typed values and converts legacy condition strings via UnitBook")
    func typedConditionAccessorConversions() {
        let hit = WorkflowMeasurementSearchHit(
            fileHitID: "/tmp/a.spinlab.json",
            measurementFilePath: "/tmp/a.lvm",
            sourceFilePath: "/tmp/a.lvm",
            workflowID: "IV",
            workflowDisplayName: "IV",
            workflowCanonicalID: "IV",
            batchID: "PN80",
            sampleKey: "PN80",
            sampleSubstrate: "STO",
            conditions: ["temperature": "25 C", "field": "0.5T", "shift": "90shift", "device": "30deg"],
            channels: [],
            appliedAt: Date()
        )
        #expect(hit.temperatureK.map { abs($0 - 298.15) < 1e-9 } == true)
        #expect(hit.fieldT == 0.5)
        #expect(hit.phiOffsetDeg == 90.0)
        #expect(hit.deviceName == "30deg")

        let typedHit = WorkflowMeasurementSearchHit(
            fileHitID: "/tmp/b.spinlab.json",
            measurementFilePath: "/tmp/b.lvm",
            sourceFilePath: "/tmp/b.lvm",
            workflowID: "IV",
            workflowDisplayName: "IV",
            workflowCanonicalID: "IV",
            batchID: "PN80",
            sampleKey: "PN80",
            sampleSubstrate: "STO",
            conditions: [:],
            typedConditions: [
                "temperature": .quantity(50.004, unit: "K"),
                "field": .quantity(2.5, unit: "T"),
                "phiOffset": .quantity(45.0, unit: "deg"),
                "device": .text("60deg")
            ],
            channels: [],
            appliedAt: Date()
        )
        #expect(typedHit.temperatureK == 50.004)
        #expect(typedHit.fieldT == 2.5)
        #expect(typedHit.phiOffsetDeg == 45.0)
        #expect(typedHit.deviceName == "60deg")
    }

    @Test("New device is auto-added to Sample deviceGeometry on V2 import and noted in summary; wafer and duplicates are not")
    func autoAddNewDeviceOnV2Import() throws {
        let s = try AssetTestSupport.makeScenario()
        let root = s.root
        defer { try? FileManager.default.removeItem(at: root) }

        let store = s.store
        let sampleUID = s.uidA
        let sampleDir = store.v2SampleDirectoryURL(root, sampleUID: sampleUID)

        let sourceDir = root.appending(path: "_input")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let file1 = sourceDir.appending(path: "PN80_30deg_MR_10K.dat")
        try Data("dummy data 1".utf8).write(to: file1)
        let file2 = sourceDir.appending(path: "PN80_30deg_MR_20K.dat")
        try Data("dummy data 2".utf8).write(to: file2)
        let file3 = sourceDir.appending(path: "PN80_wafer_MR_30K.dat")
        try Data("dummy data 3".utf8).write(to: file3)

        let service = InboxArchiveApplyService(makeAssetService: { _ in s.service })

        func makePending(_ url: URL, device: String) -> SpinLabDomain.PendingImport {
            SpinLabDomain.PendingImport(
                fileName: url.lastPathComponent,
                sourceFilePath: url.path,
                parsedHints: SpinLabDomain.ParsedFilenameHints(
                    workflowID: "MR",
                    conditionValues: ["device": device],
                    typedConditions: ["device": .text(device)]
                )
            )
        }

        func makeDraft(_ device: String, opID: String) -> PendingImportConfirmationDraft {
            PendingImportConfirmationDraft(
                batchName: "PN80",
                sampleName: "PN80",
                measurementName: "MR",
                workflowID: "MR",
                conditionValues: ["device": device],
                selectedExistingProjectName: PendingImportConfirmationDraft.noProjectOption,
                newProjectName: "",
                v2Targets: [V2IngestTarget(sampleUID: sampleUID, ingestOperationID: opID)]
            )
        }

        // First import of 30deg adds row with empty dimensions and reports addedDevices
        let r1 = try service.apply(
            pending: makePending(file1, device: "30deg"),
            libraryStore: store,
            libraryRootURL: root,
            draft: makeDraft("30deg", opID: "op-1")
        )
        #expect(r1.addedDevices == ["30deg"])
        let diskAfter1 = store.decodeSample(from: sampleDir.appending(path: "sample.json"))
        #expect(diskAfter1?.deviceGeometry?.devices.count == 1)
        #expect(diskAfter1?.deviceGeometry?.devices.first?.key == SampleDeviceKey(angleDeg: 30))
        #expect(diskAfter1?.deviceGeometry?.devices.first?.lxxUm == nil)

        // Second import of 30deg does not duplicate or re-report
        let r2 = try service.apply(
            pending: makePending(file2, device: "30deg"),
            libraryStore: store,
            libraryRootURL: root,
            draft: makeDraft("30deg", opID: "op-2")
        )
        #expect(r2.addedDevices.isEmpty)
        let diskAfter2 = store.decodeSample(from: sampleDir.appending(path: "sample.json"))
        #expect(diskAfter2?.deviceGeometry?.devices.count == 1)

        // Import of wafer does not add a row
        let r3 = try service.apply(
            pending: makePending(file3, device: "wafer"),
            libraryStore: store,
            libraryRootURL: root,
            draft: makeDraft("wafer", opID: "op-3")
        )
        #expect(r3.addedDevices.isEmpty)
        let diskAfter3 = store.decodeSample(from: sampleDir.appending(path: "sample.json"))
        #expect(diskAfter3?.deviceGeometry?.devices.count == 1)
    }

    @Test("ApplyCoordinator propagates addedDevices into InboxApplyOutcome and import summary includes new device")
    func applyCoordinatorSummaryIncludesNewDevice() async throws {
        let s = try AssetTestSupport.makeScenario()
        let root = s.root
        defer { try? FileManager.default.removeItem(at: root) }

        let store = s.store
        let sampleUID = s.uidA
        let sampleDir = store.v2SampleDirectoryURL(root, sampleUID: sampleUID)
        let sample = try #require(store.decodeSample(from: sampleDir.appending(path: "sample.json")))

        let sourceDir = try makeTestInputFolder("dropped")
        defer { try? FileManager.default.removeItem(at: sourceDir) }
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        let file = sourceDir.appending(path: "PN80_45deg_MR_10K.dat")
        try Data("dummy data".utf8).write(to: file)

        var pending = SpinLabDomain.PendingImport(
            fileName: file.lastPathComponent,
            sourceFilePath: file.path,
            parsedHints: SpinLabDomain.ParsedFilenameHints(
                workflowID: "MR",
                conditionValues: ["device": "45deg"],
                typedConditions: ["device": .text("45deg")]
            )
        )
        try Data("log".utf8).write(to: sourceDir.appending(path: "run.log"))
        let planner = InboxPageDiscardPlanner()
        _ = planner.plan(folders: [file], supportedExtensions: ["dat"], ignoredExtensions: [], archiveRoots: [:]) { _, _ in
            Issue.record("A single file cannot select its neighbours")
        }
        _ = planner.plan(folders: [sourceDir], supportedExtensions: ["dat"], ignoredExtensions: [], archiveRoots: [:]) { path, files in
            #expect(path == file.resolvingSymlinksInPath().path)
            pending.archiveCompanions = files
        }
        #expect(pending.archiveCompanions == ["run.log"])
        try Data("private".utf8).write(to: sourceDir.appending(path: "later.txt"))
        let draft = PendingImportConfirmationDraft(
            batchName: "PN80",
            sampleName: "PN80",
            measurementName: "MR",
            workflowID: "MR",
            conditionValues: ["device": "45deg"],
            selectedExistingProjectName: PendingImportConfirmationDraft.noProjectOption,
            newProjectName: "",
            v2Targets: [V2IngestTarget(sampleUID: sampleUID, ingestOperationID: "op-coord-1")]
        )
        let snapshot = SpinLabDomain.PendingRoutingSnapshot(
            mode: .fileLevel,
            verdict: .libraryMatched,
            scopes: [],
            unresolvedScopes: [],
            conflicts: [],
            routePlan: SpinLabDomain.RoutePlan(
                planningStatus: .libraryMatched,
                targets: [],
                channelResolutions: [],
                unresolvedChannels: [],
                conflicts: []
            )
        )
        let context = ApplyCoordinator.ApplyContext(
            pendingImports: [pending],
            routingSnapshots: [pending.id: snapshot],
            libraryIndex: LibraryIndex(createdAt: Date(), updatedAt: Date(), registryInternalPath: nil, registrySourcePath: nil, batches: [], samples: [sample]),
            libraryRootURL: root
        )
        let coordinator = ApplyCoordinator()
        let outcome = await coordinator.apply(
            scope: .selected(pending.id),
            context: context,
            libraryStore: store,
            applyService: InboxArchiveApplyService(makeAssetService: { _ in s.service }),
            draftFor: { _ in draft }
        )
        #expect(outcome.appliedIDs.isEmpty, "The Inbox must keep the item pending without a personal archive")
        #expect(outcome.addedDevices.isEmpty)
        #expect(try Data(contentsOf: file) == Data("dummy data".utf8))
        let archive = try makeTestInputFolder("manual-archive")
        defer { try? FileManager.default.removeItem(at: archive) }
        try FileManager.default.createDirectory(at: archive.appending(path: "MR"), withIntermediateDirectories: true)
        let stored = await coordinator.apply(
            scope: .selected(pending.id), context: context, libraryStore: store,
            applyService: InboxArchiveApplyService(makeAssetService: { _ in s.service }),
            draftFor: { _ in draft }, workflowDefinitions: [WorkflowDefinition(id: "MR", displayName: "MR", conditionFields: [])],
            archiveRoots: ["pn": archive, "OTHER": sourceDir]
        )
        #expect(stored.addedDevices == ["45deg"], "\(stored)")
        let copy = archive.appending(path: "MR/PN501 001/45deg/PN80_45deg_MR_10K.dat")
        #expect(try Data(contentsOf: copy) == Data(contentsOf: file))
        let destination = copy.deletingLastPathComponent()
        #expect(try Data(contentsOf: destination.appending(path: "run.log")) == Data("log".utf8))
        #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "later.txt").path))
        let summary = InboxApplySummaryFormatter.summary(appliedCount: stored.appliedIDs.count, addedDevices: stored.addedDevices)
        #expect(summary.contains("new device 45deg"))
    }
}
