import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Task 11 P3: AHE semantic mapping, consumer alignment, codec v1 refusal + #272 upgrade, and negative cases.
@Suite("AHE semantic workflow (P3)")
struct AHESemanticWorkflowTests {
    typealias P = P2a
    typealias F = RTFixtures
    typealias W4 = WP4AHEClosedLoopTests

    private func makeEnv(enabled: Set<String> = ["RT", "AHE"]) throws -> P.Env {
        let e = try P.makeEnv(enabled: enabled)
        try P.writeBook(e, F.defaultBookText())
        return e
    }

    @Test("AHE PPMS DAT standardizes both Ohm and Ohm-m variants, preserving T/ohm and per-row DC excitation",
          arguments: ["Ohm", "Ohm-m"])
    func ppmsVariantsAndUnits(resistivityUnit: String) throws {
        let e = try makeEnv(); defer { P.cleanup(e) }
        let bytes = W4.ahe41(resistivityUnit: resistivityUnit)
        let file = try WP1SourceIngestTests.writeFile(bytes, name: "ch2_smp_AHE_10K.dat")
        let source = try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(
                    workflowID: "AHE", workflowOrigin: .manual,
                    conditions: ["temperature": ContextConditionValue(value: "10K", origin: .manual)]
                ),
                effectiveChannels: [EffectiveChannel(id: "ch2")]
            ),
            rootURL: e.root
        ).sourceID

        let std = try P.standardize(e, source, name: "ch2_smp_AHE_10K.dat")
        let datasetID = try #require(std.datasetIDs.first)
        let resolved = try P.resolve(e, datasetID)

        let fieldCol = try resolved.requireUniqueColumn(.init(quantity: .externalMagneticField, role: .sweepAxis))
        #expect(fieldCol.canonicalUnit == .magneticField(.tesla))
        #expect(abs(fieldCol.values[0] - (-2.0)) < 1e-12) // -20000 Oe -> -2.0 T

        let rxyCol = try resolved.requireUniqueColumn(.init(quantity: .rxy, role: .transverse, harmonic: .dc, channelID: "ch2"))
        #expect(rxyCol.canonicalUnit == .resistance(.ohm))
        #expect(rxyCol.semantics.harmonic == .dc)

        let excCol = try resolved.requireUniqueColumn(.init(quantity: .current, role: .excitation, channelID: "ch2"))
        #expect(excCol.semantics.amplitudeBasis == .dc && abs(excCol.values[0] - 0.1) < 1e-12) // 100 uA -> 0.1 mA

        // Source bytes preserved bit-for-bit.
        #expect(try e.service.readSource(sourceID: source, rootURL: e.root).bytes == bytes)
    }

    @Test("Refuses conflicting filename markers, unconfirmed channels, empty bridges, unknown columns, and NaN-only Rxy")
    func negativeMappingCases() throws {
        func refusal(_ bytes: Data, name: String, channels: [String]? = ["ch2"]) throws -> String? {
            let e = try makeEnv(); defer { P.cleanup(e) }
            let source = try P.ingest(e, name: name, bytes: bytes, workflow: "AHE", channels: channels)
            let result = try P.standardize(e, source, name: name)
            guard case let .notStandardized(code, _) = result else { return nil }
            return code
        }

        let valid = W4.ahe41(bridges: [2])
        for badName in ["a_2w_AHE.dat", "a_3w_AHE.dat", "a_2ω_AHE.dat", "a_3ω_AHE.dat", "a_Rxx_AHE.dat"] {
            #expect(try refusal(valid, name: badName) == "mapping_missing", "\(badName)")
        }
        #expect(try refusal(valid, name: "a_AHE.dat", channels: nil) == "channel_unconfirmed")
        #expect(try refusal(W4.ahe41(bridges: [1]), name: "a_AHE.dat", channels: ["ch2"]) == "missing_required_signal")

        // Unknown extra column refused.
        let extraBytes = Data((String(decoding: valid, as: UTF8.self)
            .replacingOccurrences(of: "Map 29 ()", with: "Map 29 (),Extra Col")).utf8)
        #expect(try refusal(extraBytes, name: "a_AHE.dat") == "undeclared_columns")

        // Valid zero values in a complete field loop are accepted.
        let zeroHeader = F.ppmsHeader(resistivityUnit: "Ohm").joined(separator: ",")
        let zeroRows = [-20000, 0, 20000, 0, -20000].enumerated().map { i, field in
            var row = Array(repeating: "", count: 41)
            row[1] = String(i + 1); row[3] = "10.0"; row[4] = String(field); row[20] = "0"
            return row.joined(separator: ",")
        }
        let zeroBytes = Data((["[Header]", "BYAPP, Resistivity, 2.1, 1.0", "[Data]", zeroHeader] + zeroRows).joined(separator: "\n").utf8)
        #expect(try refusal(zeroBytes, name: "zero_AHE.dat") == nil)
    }

    @Test("Codec v1 unmapped AHE dataset is explicitly refused, then #272 correction upgrades it to codec v2 without deleting")
    func codecV1RefusalAndCorrectionUpgrade() throws {
        // 1. Ingest and standardize under unmapped (v1) configuration.
        let e = try makeEnv(enabled: []); defer { P.cleanup(e) }
        let bytes = W4.ahe41(bridges: [1, 2])
        let source = try P.ingest(e, name: "legacy_AHE.dat", bytes: bytes, workflow: "AHE", channels: ["ch1", "ch2"])
        let v1Std = try P.standardize(e, source, name: "legacy_AHE.dat")
        let datasetID = try #require(v1Std.datasetIDs.first)

        let hit = try #require(
            try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
                rootURL: e.root, libraryAccess: e.s.store, textTokens: [], numericTerms: [], displayNameByID: [:]
            ).first { $0.id == datasetID }
        )
        let selection = AHEPlotSelectionItem(
            sampleKey: hit.sampleKey, sourceFilePath: hit.measurementFilePath, channel: .ch1,
            conditions: hit.conditions, workflowID: "ahe", sampleSubstrate: hit.sampleSubstrate,
            batchID: hit.batchID, hitID: hit.id, inputRef: hit.inputRef
        )

        // Semantic consumer refuses codec v1 unmapped dataset.
        let refused = try IngestAHESelectionsUseCase().executeResolvingInputs(
            selections: [selection],
            resolveStandardInput: AHEWorkspaceStore.defaultStandardInputResolver(rootPath: e.root.path)
        )
        #expect(refused.result.series.isEmpty)
        #expect(refused.result.warnings.contains { $0.contains("Correct Data") })

        // 2. Enable RT+AHE mapping and upgrade via #272 correction to same Dataset ID, revision 2.
        e.service.mappingConfiguration = MeasurementMappingConfiguration(
            enabledWorkflows: ["RT", "AHE"],
            loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: e.rules) },
            filenameRules: { FilenameRuleSet.empty() }
        )
        let state = try e.service.datasetCorrectionState(sourceID: source, rootURL: e.root)
        let profile = try #require(state.profiles.first { $0.id == "ahe_ppms_resistivity" })
        let adapter = try #require(P.adapter(for: "legacy_AHE.dat") as? any MeasurementTableLoadingAdapter)
        let revised = try e.service.correctSourceAndReviseDataset(
            DatasetCorrectionRequest(
                sourceID: source, datasetID: datasetID, sampleUID: state.sampleUID,
                expectedRevision: state.revision, expectedContextDigest: state.contextDigest,
                effectiveChannels: [EffectiveChannel(id: "ch1"), EffectiveChannel(id: "ch2")],
                profileID: profile.id, profileHash: profile.contentHash, confirmsSignalSourceChange: true
            ),
            adapter: adapter, operationID: "upgrade-v1-to-v2", rootURL: e.root
        )
        #expect(revised.datasetID == datasetID && revised.revision == 2)

        // Now V2 semantic consumer succeeds and binds to revision 2.
        let upgraded = try IngestAHESelectionsUseCase().executeResolvingInputs(
            selections: [selection],
            resolveStandardInput: AHEWorkspaceStore.defaultStandardInputResolver(rootPath: e.root.path)
        )
        #expect(upgraded.result.series.count == 1)
        #expect(upgraded.resolvedInputs[datasetID]?.revision == 2)
    }

    @Test("Outdated search conditions warn and live resolved conditions win; wrong workflow is refused")
    func outdatedSearchConditionsAndWrongWorkflow() throws {
        let e = try makeEnv(); defer { P.cleanup(e) }
        let bytes = W4.ahe41(bridges: [1])
        let source = try P.ingest(e, name: "cond_AHE.dat", bytes: bytes, workflow: "AHE", channels: ["ch1"])
        let datasetID = try #require(try P.standardize(e, source, name: "cond_AHE.dat").datasetIDs.first)

        let hit = try #require(
            try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
                rootURL: e.root, libraryAccess: e.s.store, textTokens: [], numericTerms: [], displayNameByID: [:]
            ).first { $0.id == datasetID }
        )
        let staleSelection = AHEPlotSelectionItem(
            sampleKey: hit.sampleKey, sourceFilePath: hit.measurementFilePath, channel: .ch1,
            conditions: ["temperature": "999K"], workflowID: "ahe", sampleSubstrate: hit.sampleSubstrate,
            batchID: hit.batchID, hitID: hit.id, inputRef: hit.inputRef
        )
        let res = try IngestAHESelectionsUseCase().executeResolvingInputs(
            selections: [staleSelection],
            resolveStandardInput: AHEWorkspaceStore.defaultStandardInputResolver(rootPath: e.root.path)
        )
        #expect(res.result.series.count == 1)
        #expect(res.result.warnings.contains { $0.contains("conditions or channels changed after the search") })
        #expect(res.result.series[0].metadata["temperature"] == hit.conditions["temperature"])

        // RT dataset cannot be consumed as AHE.
        let rtSource = try P.ingest(e, name: "is_RT.dat", bytes: F.ppms(), workflow: "RT", channels: ["ch2"])
        let rtID = try #require(try P.standardize(e, rtSource, name: "is_RT.dat").datasetIDs.first)
        let rtRef = WorkbenchInputRef.datasetV2(
            datasetID: rtID, sourceID: rtSource, sampleUID: e.s.uidA, originalFileName: "is_RT.dat", channelIDs: ["ch2"]
        )
        let rtSel = AHEPlotSelectionItem(
            sampleKey: hit.sampleKey, sourceFilePath: rtID, channel: .ch2,
            conditions: [:], workflowID: "ahe", sampleSubstrate: "", batchID: "", hitID: rtID, inputRef: rtRef
        )
        let wrongWf = try IngestAHESelectionsUseCase().executeResolvingInputs(
            selections: [rtSel],
            resolveStandardInput: AHEWorkspaceStore.defaultStandardInputResolver(rootPath: e.root.path)
        )
        #expect(wrongWf.result.series.isEmpty)
        #expect(wrongWf.result.warnings.contains { $0.contains("not confirmed as an AHE measurement") })
    }

    @Test("Missing or RT-only Mapping Book fails closed for AHE with Rules Book guidance while keeping RT working")
    func rtOnlyOrMissingBookFailsClosedWithoutBreakingRT() throws {
        // 1. Missing book: AHE fails closed with mapping_book_unavailable and Rules Book next step.
        let missingEnv = try P.makeEnv(enabled: ["RT", "AHE"]); defer { P.cleanup(missingEnv) }
        let aheMissing = try P.ingest(missingEnv, name: "ahe_missing.dat", bytes: W4.ahe41(bridges: [1]), workflow: "AHE", channels: ["ch1"])
        let missingRes = try P.standardize(missingEnv, aheMissing, name: "ahe_missing.dat")
        guard case let .notStandardized(missingCode, _) = missingRes else {
            Issue.record("expected notStandardized when book missing"); return
        }
        #expect(missingCode == "mapping_book_unavailable")
        #expect(StandardizationRefusalText.nextStep(missingCode)?.contains("measurement_mappings.json") == true)

        // 2. RT-only book (upgrade scenario): RT still maps; AHE stays Source-only with mapping_missing + Rules Book guidance.
        let rtOnlyEnv = try makeEnv()
        defer { P.cleanup(rtOnlyEnv) }
        var bookJSON = try #require(try JSONSerialization.jsonObject(with: Data(try F.defaultBookText().utf8)) as? [String: Any])
        let allProfiles = try #require(bookJSON["profiles"] as? [[String: Any]])
        bookJSON["profiles"] = allProfiles.filter { ($0["id"] as? String)?.hasPrefix("rt_") == true }
        let rtOnlyData = try JSONSerialization.data(withJSONObject: bookJSON)
        try P.writeBook(rtOnlyEnv, String(decoding: rtOnlyData, as: UTF8.self))

        let rtSrc = try P.ingest(rtOnlyEnv, name: "rt_ok.dat", bytes: F.ppms(), workflow: "RT", channels: ["ch2"])
        let rtStd = try P.standardize(rtOnlyEnv, rtSrc, name: "rt_ok.dat")
        #expect(rtStd.datasetIDs.count == 1)

        let aheSrc = try P.ingest(rtOnlyEnv, name: "ahe_upgrade.dat", bytes: W4.ahe41(bridges: [1]), workflow: "AHE", channels: ["ch1"])
        let aheStd = try P.standardize(rtOnlyEnv, aheSrc, name: "ahe_upgrade.dat")
        #expect(aheStd.datasetIDs.isEmpty)
        guard case let .notStandardized(rtOnlyCode, _) = aheStd else {
            Issue.record("expected notStandardized when book is RT-only"); return
        }
        #expect(rtOnlyCode == "mapping_missing")
        #expect(StandardizationRefusalText.nextStep(rtOnlyCode)?.contains("measurement_mappings.json") == true)
    }
}
