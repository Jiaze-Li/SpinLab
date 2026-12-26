import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// specs/03 K7 — an RT file becomes one Dataset per channel, each with its own device.
@Suite("RT: one Dataset per channel")
struct RTPerChannelTests {
    typealias P = P2a
    typealias F = RTFixtures

    static let r1 = ["1", "2", "3"], r2 = ["120.5", "45.25", "80"], r3 = ["7", "8", "9"]

    func ingest(
        _ e: P.Env, _ channels: [EffectiveChannel], bytes: Data = F.ppms(), device: String? = nil, name: String = "two_RT.dat"
    ) throws -> String {
        let file = try WP1SourceIngestTests.writeFile(bytes, name: name)
        let conditions = device.map { ["device": ContextConditionValue(value: $0, origin: .rule)] } ?? [:]
        return try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(workflowID: "RT", workflowOrigin: .manual, conditions: conditions),
                effectiveChannels: channels
            ), rootURL: e.root
        ).sourceID
    }

    func channel(_ id: String, _ device: String? = nil) -> EffectiveChannel { EffectiveChannel(id: id, device: device) }

    /// The Datasets of a standardization, by their channel.
    func datasets(_ e: P.Env, _ result: StandardizationResult) throws -> [String: ResolvedMeasurement] {
        var byChannel: [String: ResolvedMeasurement] = [:]
        for id in result.datasetIDs {
            let resolved = try P.resolve(e, id)
            #expect(resolved.effectiveChannels?.count == 1)
            byChannel[try #require(resolved.effectiveChannels?.first?.id)] = resolved
        }
        return byChannel
    }

    func refusal(_ result: StandardizationResult) -> String? {
        if case let .notStandardized(code, _) = result { return code }
        return nil
    }

    func notice(_ e: P.Env) throws -> String? {
        try e.service.sourceStatusSummaries(forSampleUID: e.s.uidA, rootURL: e.root).first?.notice
    }

    @Test("Two channels give two Datasets, each with its own channel, device and values")
    func split() throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        let source = try ingest(e, [channel("ch1", "30deg"), channel("ch2", "60deg")])
        let made = try datasets(e, try P.standardize(e, source))
        #expect(made.keys.sorted() == ["ch1", "ch2"])
        #expect(made["ch1"]?.conditions["device"] == "30deg" && made["ch2"]?.conditions["device"] == "60deg")
        #expect(try P.longitudinalResistance(try #require(made["ch1"])) == ["ch1": [1, 2, 3]])
        #expect(try P.longitudinalResistance(try #require(made["ch2"])) == ["ch2": [120.5, 45.25, 80]])
        let catalog = try e.service.listMeasurementCatalog(rootURL: e.root).datasets
        #expect(Set(catalog.map { "\($0.effectiveChannelIDs?.joined() ?? "")=\($0.conditionValues["device"] ?? "")" }) == ["ch1=30deg", "ch2=60deg"])
        #expect(try notice(e) == nil)
    }

    @Test("A channel without a stated device keeps the file Source-only until it is filled in")
    func unknownDevice() throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        // A specific device named once for the whole file cannot belong to two channels.
        let source = try ingest(e, [channel("ch1", "30deg"), channel("ch2")], device: "30deg")
        #expect(refusal(try P.standardize(e, source)) == "channel_device_unknown")
        #expect(try e.service.listMeasurementCatalog(rootURL: e.root).datasets.isEmpty)

        // What was already stated cannot be changed through the supplement.
        #expect(throws: LibraryAssetError.self) {
            try e.service.amendSourceContext(
                sourceID: source, operationID: "change",
                changes: SourceContextAmendment(effectiveChannels: [channel("ch1", "90deg"), channel("ch2", "60deg")]), rootURL: e.root
            )
        }
        let receipt = try e.service.amendSourceContext(
            sourceID: source, operationID: "fill",
            changes: SourceContextAmendment(effectiveChannels: [channel("ch1"), channel("ch2", "60deg")]), rootURL: e.root
        )
        #expect(receipt.changedFields == ["channelDevices"])
        let made = try datasets(e, try P.standardize(e, source))
        #expect(made["ch1"]?.conditions["device"] == "30deg" && made["ch2"]?.conditions["device"] == "60deg")
    }

    @Test("A file measured on the whole piece applies wafer to every channel")
    func wafer() throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        let made = try datasets(e, try P.standardize(e, try ingest(e, [channel("ch1"), channel("ch2")], device: "wafer")))
        #expect(made.values.map { $0.conditions["device"] } == ["wafer", "wafer"])
    }

    @Test("A channel without data makes no Dataset, says so, and needs no device")
    func emptyChannel() throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        let bytes = F.ppms(resistance: [1: Self.r1, 3: Self.r3])
        let source = try ingest(e, [channel("ch1", "30deg"), channel("ch2")], bytes: bytes)
        let made = try datasets(e, try P.standardize(e, source))
        #expect(made.keys.sorted() == ["ch1"] && made["ch1"]?.conditions["device"] == "30deg")
        #expect(try notice(e)?.contains("ch2 has no data") == true)

        let none = try ingest(e, [channel("ch2", "30deg"), channel("ch4", "60deg")], bytes: bytes, name: "none_RT.dat")
        #expect(refusal(try P.standardize(e, none)) == "missing_required_signal")
    }

    @Test("When only one of several confirmed channels has data, the file's device is that channel's")
    func onlyOneChannelWithData() throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        let source = try ingest(e, [channel("ch1"), channel("ch2")], bytes: F.ppms(resistance: [1: Self.r1]), device: "device2")
        let made = try datasets(e, try P.standardize(e, source))
        #expect(made.keys.sorted() == ["ch1"] && made["ch1"]?.conditions["device"] == "device2")
        #expect(try e.service.listMeasurementCatalog(rootURL: e.root).datasets.map { $0.conditionValues["device"] } == ["device2"])
        let id = try #require(made["ch1"]?.identity.datasetID)
        #expect(try e.service.datasetCorrectionState(sourceID: source, datasetID: id, rootURL: e.root).current.conditions["device"]?.value == "device2")
    }

    @Test("A single channel with an unknown device and data in some rows still gives a Dataset, with a notice")
    func singleChannelPartialData() throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        let source = try ingest(e, [channel("ch2")], bytes: F.ppms(resistance: [2: ["120.5", "", "80"]]))
        let result = try P.standardize(e, source)
        #expect(result.datasetIDs.count == 1)
        #expect(try P.resolve(e, result.datasetIDs[0]).conditions["device"] == nil)
        #expect(try notice(e)?.contains("ch2 has data in only 2 of 3 rows") == true)
    }

    @Test("One per-channel Dataset can be corrected: its device and channel only, its sibling untouched")
    func correction() throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        let source = try ingest(e, [channel("ch1", "30deg"), channel("ch2", "60deg")])
        let made = try datasets(e, try P.standardize(e, source))
        let first = try #require(made["ch1"]?.identity.datasetID)
        let second = try #require(made["ch2"]?.identity.datasetID)
        let adapter = try #require(P.adapter(for: "two_RT.dat") as? any MeasurementTableLoadingAdapter)

        func correct(
            _ datasetID: String, conditions: [String: String] = [:], channels: [EffectiveChannel]? = nil
        ) throws -> DatasetCorrectionReceipt {
            let state = try e.service.datasetCorrectionState(sourceID: source, datasetID: datasetID, rootURL: e.root)
            let profile = try #require(state.profiles.first { $0.id == "rt_ppms_resistivity" })
            return try e.service.correctSourceAndReviseDataset(
                DatasetCorrectionRequest(
                    sourceID: source, datasetID: datasetID, sampleUID: state.sampleUID, expectedRevision: state.revision,
                    expectedContextDigest: state.contextDigest, conditions: conditions, effectiveChannels: channels,
                    profileID: profile.id, profileHash: profile.contentHash, confirmsSignalSourceChange: true
                ),
                adapter: adapter, operationID: UUID().uuidString, rootURL: e.root
            )
        }
        func code(_ body: () throws -> DatasetCorrectionReceipt) -> String? {
            do { _ = try body() } catch let LibraryAssetError.correctionRefused(code, _) { return code } catch { return "\(error)" }
            return nil
        }

        #expect(code { try correct(first, conditions: ["temperature": "77K"]) } == "shared_information")
        #expect(code { try correct(first, channels: [channel("ch2")]) } == "channel_taken")

        let device = try correct(first, conditions: ["device": "90deg"])
        #expect(device.revision == 2 && device.changedFields.contains("condition:device"))
        let redevised = try P.resolve(e, first)
        #expect(redevised.conditions["device"] == "90deg")
        // Only the device changed: same channel, same values.
        #expect(redevised.effectiveChannels?.map(\.id) == ["ch1"])
        #expect(try P.longitudinalResistance(redevised) == ["ch1": [1, 2, 3]])
        // The Source still records every channel, and none of the file-wide conditions changed.
        func recorded() throws -> [String] {
            try #require(try e.service.effectiveChannels(sourceID: source, rootURL: e.root)).map { "\($0.id)=\($0.device ?? "-")" }
        }
        #expect(try recorded() == ["ch1=90deg", "ch2=60deg"])
        #expect(try e.service.sourceContext(sourceID: source, rootURL: e.root)?.conditions["device"] == nil)
        #expect(try P.resolve(e, second).identity.revision == 1)
        #expect(try P.resolve(e, second).conditions["device"] == "60deg")

        _ = try correct(first, channels: [channel("ch3")])
        let moved = try P.resolve(e, first)
        #expect(moved.effectiveChannels?.map(\.id) == ["ch3"] && moved.conditions["device"] == "90deg")
        #expect(try P.longitudinalResistance(moved) == ["ch3": [7, 8, 9]])
        let catalog = try e.service.listMeasurementCatalog(rootURL: e.root).datasets
        #expect(Set(catalog.compactMap { $0.effectiveChannelIDs?.joined() }) == ["ch2", "ch3"])

        #expect(try recorded() == ["ch2=60deg", "ch3=90deg"])

        // The sibling can still be corrected after the first one changed the Source.
        #expect(try correct(second, conditions: ["device": "120deg"]).revision == 2)
        #expect(try recorded() == ["ch2=120deg", "ch3=90deg"])

        // The recorded standardization matches the Source as it now is: asking again returns the same Datasets.
        let again = try P.standardize(e, source)
        #expect(Set(again.datasetIDs) == [first, second], "\(again)")
        #expect(try P.resolve(e, first).identity.revision == 3 && P.resolve(e, second).identity.revision == 2)
    }

    @Test(
        "Confirming a file in the Inbox stores each channel's device for RT, in any case of the id, and for no other workflow",
        arguments: [("RT", ["ch1=30deg", "ch2=60deg"]), ("rt", ["ch1=30deg", "ch2=60deg"]), ("ahe", ["ch1=-", "ch2=-"])]
    )
    func inboxRecordsDevicePerChannel(workflow: String, stored: [String]) throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        let file = try WP1SourceIngestTests.writeFile(F.ppms(), name: "RT_ch1_30deg_ch2_60deg.dat")
        let pending = SpinLabDomain.PendingImport(
            id: UUID(), fileName: file.lastPathComponent, sourceFilePath: file.path, originalFilePath: file.path,
            parsedHints: FilenameRuleParser(ruleSet: loadSeededRulesForTest().ruleSet).parse(from: file)
        )
        let draft = PendingImportConfirmationDraft(
            batchName: "", sampleName: "", measurementName: "", workflowID: workflow, conditionValues: [:],
            selectedExistingProjectName: PendingImportConfirmationDraft.noProjectOption, newProjectName: "",
            v2Targets: [V2IngestTarget(sampleUID: e.s.uidA, ingestOperationID: "op", effectiveChannelIDs: ["ch1", "ch2"])]
        )
        let result = try InboxArchiveApplyService(makeAssetService: { _ in e.service }).apply(
            pending: pending, targets: [], libraryIndex: try e.s.store.syncIndexFromFilesystem(rootURL: e.root),
            libraryStore: e.s.store, libraryRootURL: e.root, draft: draft
        )
        let source = try #require(result.v2TargetResults.first?.sourceID)
        let channels = try #require(try e.service.effectiveChannels(sourceID: source, rootURL: e.root))
        #expect(channels.map { "\($0.id)=\($0.device ?? "-")" } == stored)
    }

    @Test("Each channel's device comes from its own part of the file name, never from the channel number")
    func deviceFromFileName() throws {
        let parser = FilenameRuleParser(ruleSet: loadSeededRulesForTest().ruleSet)
        let hints = parser.parse(from: URL(fileURLWithPath: "/tmp/PN40/RT_ch1_30deg_ch2_60deg_ch3.dat")).channelHints
        #expect(hints.map(\.device) == ["30deg", "60deg", nil])
        var target = V2IngestTarget(sampleUID: "smp_x", effectiveChannelIDs: ["ch1", "ch3"])
        #expect(target.channelDevice("ch1", hints: hints) == "30deg" && target.channelDevice("ch3", hints: hints) == "")
        target.setChannelDevice("wafer", for: "ch3")
        #expect(target.channelDevice("ch3", hints: hints) == "wafer")
        // An emptied field stays empty instead of returning to what the file name said.
        target.setChannelDevice("", for: "ch1")
        #expect(target.channelDevice("ch1", hints: hints) == "")
        // Once the file is stored for this Sample, the draft no longer changes.
        target.ingestedSourceID = "ast_x"
        target.setChannelDevice("90deg", for: "ch1")
        #expect(target.channelDevice("ch1", hints: hints) == "")
        func device(_ name: String) -> String? { parser.parse(from: URL(fileURLWithPath: "/tmp/SL134/" + name)).conditionValues["device"] }
        #expect(device("RT_30deg_3mA.lvm") == "30deg")
        // Only a number followed by deg, or "wafer": a word containing deg is not a device.
        #expect(device("RT_degassed_devices_oxidedeg_3mA.lvm") == nil)
    }
}
