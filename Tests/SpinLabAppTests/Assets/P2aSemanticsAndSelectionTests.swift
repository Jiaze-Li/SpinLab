import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Task 11 P2a AC1–AC3: units and semantics, configurable selection and typed refusals, and the
/// DAT / LVM / test-only CSV paths up to the same semantic consumer. Synthetic data only.
@Suite("P2a semantics, mapping selection and semantic reads")
struct P2aSemanticsAndSelectionTests {
    typealias P = P2a

    private func refusal(_ result: StandardizationResult) -> String? {
        if case let .notStandardized(code, _) = result { return code }
        return nil
    }

    /// One fresh Library per case: ingest, standardize, expect a refusal that keeps the Source and makes no Dataset.
    private func expectRefusal(
        _ code: String, profiles: [String]? = [P.ppmsProfile()], book: String? = nil, name: String = "run_RT.dat",
        bytes: Data? = nil, channels: [String]? = ["ch2"], workflow: String? = "RT", profile: String? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let e = try P.makeEnv(profiles: profiles); defer { P.cleanup(e) }
        if let book { try P.writeBook(e, book) }
        let source = try P.ingest(e, name: name, bytes: bytes, workflow: workflow, channels: channels)
        let result = try P.standardize(e, source, name: name, profile: profile)
        #expect(refusal(result) == code, "got \(result)", sourceLocation: sourceLocation)
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") == 0, sourceLocation: sourceLocation)
        _ = try e.service.readSource(sourceID: source, rootURL: e.root)
    }

    // MARK: AC1

    @Test("Mapped values are converted once into canonical units (Oe→T, mohm→ohm), keep their provenance and survive reopening")
    func canonicalValuesAndProvenance() throws {
        let columns = [P.temperatureColumn, P.fieldColumn, P.bridgeColumn(unit: "ohm")]
        let e = try P.makeEnv(profiles: [P.ppmsProfile(columns: columns)]); defer { P.cleanup(e) }
        let source = try P.ingest(e, bytes: P.ppms(temperature: ["300", "0", "100"]), channels: ["ch2"])
        let id = try #require(try P.standardize(e, source).datasetIDs.first)

        let reopened = LibraryAssetService(libraryStore: LibraryStore())
        let resolved = try reopened.resolveMeasurementInput(datasetID: id, rootURL: e.root)
        #expect(resolved.isSemanticallyMapped)
        let field = try resolved.requireUniqueColumn(.init(quantity: .externalMagneticField))
        #expect(field.canonicalUnit == .magneticField(.tesla))
        #expect(field.values == [0, 1, -1])
        let temperature = try resolved.requireUniqueColumn(.init(quantity: .temperature))
        #expect(temperature.values == [300, 0, 100])   // a real zero is a value
        #expect(try P.longitudinalResistance(resolved) == ["ch2": [10, 20, 30]])
        guard case let .standardized(dataset) = resolved.table else { Issue.record("not v2"); return }
        #expect(dataset.mappingProvenance.profileID == "rt_ppms" && !dataset.mappingProvenance.profileContentHash.isEmpty)
        #expect(dataset.effectiveContext.workflowID == "RT" && dataset.effectiveContext.effectiveChannels?.map(\.id) == ["ch2"])
        // Re-encoding what was read gives the same numbers: nothing converts twice.
        let again = try MeasurementTableCodec.decodeMapped(files: Dictionary(uniqueKeysWithValues:
            MeasurementTableCodec.encode(mapped: dataset).files.map { ($0.name, $0.data) }))
        #expect(again.columns.map { $0.values.map(\.bitPattern) } == dataset.columns.map { $0.values.map(\.bitPattern) })

        // Version 1 consumers cannot receive a mapped table.
        #expect(throws: MeasurementTableCodec.CodecError.requiresSemanticConsumer) { _ = try resolved.loaded }
        #expect(throws: MeasurementTableCodec.CodecError.requiresSemanticConsumer) {
            _ = try e.service.loadDataset(datasetID: id, codec: MeasurementTableCodec(), rootURL: e.root)
        }
    }

    @Test("A guessed condition never comes back from a mapped Dataset; an unmapped one is unchanged",
          arguments: [true, false])
    func fallbackConditionsStayOut(isMapped: Bool) throws {
        let e = try P.makeEnv(profiles: [P.ppmsProfile()], enabled: isMapped ? ["RT"] : []); defer { P.cleanup(e) }
        let file = try WP1SourceIngestTests.writeFile(P.ppms(), name: "run_RT.dat")
        let source = try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(workflowID: "RT", workflowOrigin: .manual, conditions: [
                    "field": ContextConditionValue(value: "1 T", origin: .manual),
                    "current": ContextConditionValue(value: "5 mA", origin: .fallback)
                ]),
                effectiveChannels: [EffectiveChannel(id: "ch2")]
            ), rootURL: e.root
        ).sourceID
        let id = try #require(try P.standardize(e, source).datasetIDs.first)
        let expected = isMapped ? ["field": "1 T"] : ["field": "1 T", "current": "5 mA"]
        let resolved = try P.resolve(e, id)
        #expect(resolved.isSemanticallyMapped == isMapped)
        #expect(resolved.workflowID == "RT" && resolved.conditions == expected)
        let listed = try e.service.listMeasurementCatalog(query: .init(datasetID: id), rootURL: e.root)
        #expect(listed.datasets.first?.conditionValues == expected)
        let byGuess = try e.service.listMeasurementCatalog(query: .init(conditions: ["current": "5 mA"]), rootURL: e.root)
        #expect(byGuess.datasets.map(\.datasetID) == (isMapped ? [] : [id]))
    }

    @Test("A mapped header-only file is refused as no_data_rows: Source kept, no Dataset")
    func mappedHeaderOnlyIsSourceOnly() throws {
        try expectRefusal("no_data_rows", bytes: P.ppms(temperature: [], field: [], bridges: [[], [], []]))
    }

    @Test("A version 1 table stays in source units and refuses semantic queries")
    func legacyIsUnmapped() throws {
        let e = try P.makeEnv(profiles: [P.ppmsProfile()], enabled: []); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        let id = try #require(try P.standardize(e, source).datasetIDs.first)
        let resolved = try P.resolve(e, id)
        #expect(!resolved.isSemanticallyMapped)
        #expect(try resolved.loaded.signals.first { $0.rawLabel == "Magnetic Field (Oe)" }?.values == [0, 10000, -10000])
        #expect(throws: SemanticColumnLookupError.unmappedDataset(datasetID: id)) {
            try resolved.requireUniqueColumn(.init(quantity: .temperature))
        }
    }

    @Test("dc, an order, unknown and unspecified are distinct; illegal combinations and historical identifiers are refused")
    func semanticLegality() throws {
        let all: [HarmonicSpec] = [.dc, .order(1), .order(3), .unknown, .unspecified]
        for value in all {
            #expect(try JSONDecoder().decode(HarmonicSpec.self, from: JSONEncoder().encode(value)) == value)
        }
        #expect(Set(all).count == all.count)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(HarmonicSpec.self, from: Data("{\"kind\":\"order\"}".utf8)) }
        func violation(_ q: PhysicalQuantityID, _ role: SignalRole?, _ h: HarmonicSpec, _ basis: AmplitudeBasis? = nil) -> String? {
            MeasurementColumnSemantics(quantity: q, role: role, harmonic: h, component: nil, amplitudeBasis: basis, valueOrigin: .measured, channelSlot: "file").violation
        }
        #expect(violation(.rxx, .longitudinal, .dc) == nil)
        #expect(violation(.rxx, .transverse, .dc) != nil)
        #expect(violation(.rxx, .longitudinal, .unspecified) != nil)
        #expect(violation(.temperature, .sweepAxis, .dc) != nil)
        #expect(violation(.resistance1omega, .longitudinal, .order(1)) != nil)
        #expect(violation(.voltage, .longitudinal, .order(1), .dc) != nil)
        #expect(violation(.voltage, .longitudinal, .dc, .peak) != nil)
        // Historical identifiers still decode where they were already stored.
        #expect(PhysicalQuantityID(rawValue: PhysicalQuantityID.resistance1omega.rawValue) == .resistance1omega)
    }

    @Test("The design example profile loads verbatim")
    func designExampleLoads() throws {
        // Verbatim §3.1 example preserved after removing docs/architecture/spinlab/execution/.
        let json = """
        {
          "schemaVersion": 1,
          "profiles": [
            {
              "id": "rt_ppms_dat_standard",
              "version": 1,
              "displayName": "RT PPMS DAT (Bridge N = Rxx)",
              "deviceScope": "channelScoped",
              "applicability": {
                "containerFormat": "ppmsDAT",
                "requiredWorkflowID": "RT",
                "firstColumnHeaderName": null,
                "expectedDataColumnCount": null,
                "requiredRawLabels": ["Temperature (K)"],
                "requiredFilenameTokens": [],
                "excludedFilenameTokens": ["MR", "AHE", "XY"],
                "headerSignatureHash": null
              },
              "channelBinding": {
                "mode": "templatePerConfirmedChannel",
                "bridgeColumnTemplate": "Bridge {N} Resistance (Ohms)",
                "excitationColumnTemplate": "Bridge {N} Excitation (uA)"
              },
              "columnMappings": [
                {
                  "match": { "rawLabel": "Temperature (K)" },
                  "quantity": "temperature",
                  "sourceUnit": "K",
                  "role": "sweepAxis",
                  "harmonic": { "kind": "unspecified" },
                  "component": null,
                  "amplitudeBasis": null,
                  "valueOrigin": "measured",
                  "channelSlot": "file",
                  "required": true
                },
                {
                  "match": { "bridgeTemplate": "Bridge {N} Resistance (Ohms)" },
                  "quantity": "rxx",
                  "sourceUnit": "ohm",
                  "role": "longitudinal",
                  "harmonic": { "kind": "dc" },
                  "component": null,
                  "amplitudeBasis": null,
                  "valueOrigin": "instrumentComputed",
                  "channelSlot": "ch{N}",
                  "required": true
                }
              ],
              "requiredSignals": [
                { "quantity": "temperature", "role": "sweepAxis", "scope": "file" },
                { "quantity": "rxx", "role": "longitudinal", "scope": "perConfirmedChannel" }
              ],
              "requiredContext": [],
              "consistencyChecks": [],
              "undeclaredColumnPolicy": "allowDeclaredAuxiliary",
              "knownAuxiliaryRawLabels": ["Comment", "Time Stamp (sec)", "Status (code)", "Sample Position (deg)", "Magnetic Field (Oe)"],
              "knownAuxiliaryTemplates": ["Bridge {N} Resistivity*", "Bridge {N} Excitation (uA)", "UnconfirmedBridgeResistance"]
            }
          ]
        }
        """
        let loaded = MeasurementMappingBookLoader.decode(Data(json.utf8))
        #expect(loaded.book?.profiles.map(\.id) == ["rt_ppms_dat_standard"], "\(loaded)")
    }

    // MARK: AC2 — configuration and refusals

    @Test("Adding a profile to the Rules Book is enough for a new layout; the same book serves every wiring of that layout")
    func addAndReuseByConfigurationOnly() throws {
        let e = try P.makeEnv(profiles: []); defer { P.cleanup(e) }
        let renamed = Data(String(decoding: P.ppms(), as: UTF8.self).replacingOccurrences(of: "Temperature (K)", with: "Sample Temp (K)").utf8)
        let first = try P.ingest(e, bytes: renamed, channels: ["ch2"])
        #expect(refusal(try P.standardize(e, first)) == "mapping_missing")
        let variant = P.ppmsProfile(id: "rt_variant").replacingOccurrences(of: "Temperature (K)", with: "Sample Temp (K)")
        try P.write(e, profiles: [P.ppmsProfile(), variant])
        let id = try #require(try P.standardize(e, first).datasetIDs.first)
        #expect(try P.longitudinalResistance(try P.resolve(e, id)) == ["ch2": [10, 20, 30]])
        // Another Sample with another bridge reuses the same profile.
        let second = try P.ingest(e, bytes: renamed, uid: e.s.uidB, channels: ["ch1", "ch3"])
        let other = try #require(try P.standardize(e, second).datasetIDs.first)
        #expect(try P.longitudinalResistance(try P.resolve(e, other)) == ["ch1": [1, 2, 3], "ch3": [100, 200, 300]])
    }

    @Test("Only confirmed bridges are readable, and a channel must be named when there are several")
    func confirmedChannelsOnly() throws {
        let e = try P.makeEnv(profiles: [P.ppmsProfile()]); defer { P.cleanup(e) }
        let one = try #require(try P.standardize(e, try P.ingest(e, channels: ["ch2"])).datasetIDs.first)
        let resolved = try P.resolve(e, one)
        #expect(throws: SemanticColumnLookupError.channelNotConfirmed(channelID: "ch1")) {
            try resolved.requireUniqueColumn(.init(quantity: .rxx, channelID: "ch1"))
        }
        let two = try #require(try P.standardize(e, try P.ingest(e, uid: e.s.uidB, channels: ["ch1", "ch2"])).datasetIDs.first)
        let both = try P.resolve(e, two)
        #expect(throws: SemanticColumnLookupError.ambiguousColumn(.init(quantity: .rxx), matchCount: 2)) {
            try both.requireUniqueColumn(.init(quantity: .rxx))
        }
        #expect(try both.matchingColumns(.init(quantity: .rxy)).isEmpty)
        #expect(throws: SemanticColumnLookupError.missingColumn(.init(quantity: .rxy))) { try both.requireUniqueColumn(.init(quantity: .rxy)) }
    }

    @Test("Zero, several and manually chosen incompatible profiles are refused without scoring")
    func selection() throws {
        try expectRefusal("mapping_missing", profiles: [])
        try expectRefusal("mapping_missing", name: "run_MR.dat")
        // Enabled workflow that is only a fallback guess: refused, never routed back to version 1.
        let guessed = try P.makeEnv(profiles: [P.ppmsProfile()]); defer { P.cleanup(guessed) }
        #expect(refusal(try P.standardize(guessed, try P.ingest(guessed, origin: .fallback))) == "mapping_missing")
        try expectRefusal("mapping_conflict", profiles: [P.ppmsProfile(id: "a"), P.ppmsProfile(id: "b")])
        try expectRefusal("mapping_incompatible", name: "run_MR.dat", profile: "rt_ppms")
        try expectRefusal("mapping_missing", profile: "nope")
        // A manual choice resolves a conflict.
        let e = try P.makeEnv(profiles: [P.ppmsProfile(id: "a"), P.ppmsProfile(id: "b")]); defer { P.cleanup(e) }
        #expect(try P.standardize(e, try P.ingest(e), profile: "b").datasetIDs.count == 1)
    }

    @Test("A missing, corrupt or invalid Mapping Book refuses an enabled workflow and never falls back to version 1")
    func bookFailures() throws {
        try expectRefusal("mapping_book_unavailable", profiles: nil)
        try expectRefusal("mapping_book_corrupt", book: "{ not json")
        try expectRefusal("mapping_book_corrupt", book: "{\"schemaVersion\":2,\"profiles\":[]}")
        try expectRefusal("mapping_book_corrupt", profiles: [P.ppmsProfile(extraApplicability: ",\"excludedFilenameToken\":[\"x\"]")])
        // Wrong unit family, rxx declared transverse, required current without an amplitude basis.
        try expectRefusal("mapping_invalid", profiles: [P.ppmsProfile(columns: [P.temperatureColumn, P.bridgeColumn(unit: "T")])])
        try expectRefusal("mapping_invalid", profiles: [P.ppmsProfile(columns: [P.temperatureColumn, P.bridgeColumn().replacingOccurrences(of: "longitudinal", with: "transverse")])])
        try expectRefusal("mapping_invalid", profiles: [P.lvmProfile().replacingOccurrences(of: "\"amplitudeBasis\":\"rms\",\"valueOrigin\":\"setpoint\"", with: "\"valueOrigin\":\"setpoint\"")])
        // Peak and RMS are never combined or converted.
        try expectRefusal("mapping_invalid", profiles: [P.lvmProfile().replacingOccurrences(of: "\"amplitudeBasis\":\"rms\",\"valueOrigin\":\"setpoint\"", with: "\"amplitudeBasis\":\"peak\",\"valueOrigin\":\"setpoint\"")])
    }

    @Test("Undeclared columns, unit contradictions, missing channels and missing signals are typed refusals")
    func signalFailures() throws {
        try expectRefusal("undeclared_columns", profiles: [P.ppmsProfile(columns: [P.temperatureColumn, P.bridgeColumn()])])
        try expectRefusal("unit_mismatch", profiles: [P.ppmsProfile(columns: [P.temperatureColumn.replacingOccurrences(of: "Temperature (K)", with: "Temperature (K)"), P.fieldColumn, P.bridgeColumn(unit: "kohm")])])
        try expectRefusal("channel_unconfirmed", channels: nil)
        try expectRefusal("channel_conflict", channels: ["file"])
        // The reference bridge has data, the confirmed one is empty: never substituted.
        let empty = ["", "", ""]
        try expectRefusal("missing_required_signal", bytes: P.ppms(bridges: [["1", "2", "3"], ["4", "5", "6"], empty]), channels: ["ch3"])
        try expectRefusal("missing_required_signal", bytes: P.ppms(bridges: [["1", "2", "3"]]), channels: ["ch3"])
        try expectRefusal("missing_required_signal", bytes: P.ppms(temperature: empty))
        try expectRefusal("missing_required_signal", bytes: P.ppms(temperature: ["300", "", ""], bridges: [["1", "2", "3"], ["", "5", "6"]]))
        try expectRefusal(
            "missing_required_signal", profiles: [P.ppmsProfile(columns: [P.temperatureColumn, P.fieldColumn, P.bridgeColumn(extra: ",\"missingValuePolicy\":\"requireComplete\"")])],
            bytes: P.ppms(bridges: [["1", "2", "3"], ["4", "", "6"]])
        )
    }

    @Test("Real zeros are values; partially missing rows stay in place as NaN with a diagnostic")
    func zerosAndPartialRows() throws {
        let e = try P.makeEnv(profiles: [P.ppmsProfile()]); defer { P.cleanup(e) }
        let source = try P.ingest(e, bytes: P.ppms(temperature: ["0", "0", "0"], field: ["0", "0", "0"], bridges: [["1", "2", "3"], ["0", "", "0"]]))
        let id = try #require(try P.standardize(e, source).datasetIDs.first)
        let resolved = try P.resolve(e, id)
        let values = try #require(try P.longitudinalResistance(resolved)["ch2"])
        #expect(values[0] == 0 && values[1].isNaN && values[2] == 0)
        guard case let .standardized(dataset) = resolved.table else { Issue.record("not v2"); return }
        #expect(dataset.diagnostics.contains { $0.code == "mapping.missingValuesKept" })
    }

    @Test("Mixed-width LVM refuses as unsupported_layout; short row and consistency mismatch standardize with diagnostics")
    func unsupportedLayouts() throws {
        let wide = P.lvm(extraRow: Array(repeating: "1", count: 21).joined(separator: "\t"))
        try expectRefusal("unsupported_layout", profiles: [P.lvmProfile()], name: "a_RT.lvm", bytes: wide, channels: nil)

        let e1 = try P.makeEnv(profiles: [P.lvmProfile()]); defer { P.cleanup(e1) }
        let s1 = try P.ingest(e1, name: "short_RT.lvm", bytes: P.lvm(extraRow: "1\t2"), channels: nil)
        let id1 = try #require(try P.standardize(e1, s1, name: "short_RT.lvm").datasetIDs.first)
        guard case let .standardized(ds1) = try P.resolve(e1, id1).table else { Issue.record("expected standardized"); return }
        #expect(ds1.diagnostics.contains { $0.code == "malformedRow.tooFewFields" })

        let e2 = try P.makeEnv(profiles: [P.lvmProfile()]); defer { P.cleanup(e2) }
        let s2 = try P.ingest(e2, name: "mismatch_RT.lvm", bytes: P.lvm(extraRow: "0.001\t5\t0\t5\t0\t0\t0\t0\t0\t999"), channels: nil)
        let id2 = try #require(try P.standardize(e2, s2, name: "mismatch_RT.lvm").datasetIDs.first)
        guard case let .standardized(ds2) = try P.resolve(e2, id2).table else { Issue.record("expected standardized"); return }
        #expect(ds2.diagnostics.contains { $0.code == "mapping.consistencyNote" })
    }

    @Test("An overlong DAT row standardizes with malformedRow.tooManyFields diagnostic")
    func truncatedRows() throws {
        let overlong = Data((String(decoding: P.ppms(), as: UTF8.self) + "\n,4,50,0,4,40,400,extra").utf8)
        let e = try P.makeEnv(profiles: [P.ppmsProfile()]); defer { P.cleanup(e) }
        let source = try P.ingest(e, bytes: overlong)
        let id = try #require(try P.standardize(e, source).datasetIDs.first)
        guard case let .standardized(ds) = try P.resolve(e, id).table else { Issue.record("expected standardized"); return }
        #expect(ds.diagnostics.contains { $0.code == "malformedRow.tooManyFields" })
    }

    @Test("A broken book touches nothing outside the enabled workflows: other tables, AFM and Source-only files")
    func notEnabledIsUnaffected() throws {
        let e = try P.makeEnv(profiles: nil); defer { P.cleanup(e) }
        try P.writeBook(e, "{ not json")
        let ahe = try P.ingest(e, name: "AHE_10K.dat", workflow: "ahe", channels: ["ch1"])
        let id = try #require(try P.standardize(e, ahe).datasetIDs.first)
        #expect(!(try P.resolve(e, id)).isSemanticallyMapped)
        _ = try P.T.ingest(e.s, target: e.s.uidA)
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE format != 'measurement_table_v1' AND kind = 'dataset';") == 1)
        let mr = try P.ingest(e, name: "run_MR.dat", bytes: P.ppms(field: ["1", "2", "3"]), workflow: "mr", channels: ["ch1"])
        #expect(refusal(try e.service.standardizeSource(sourceID: mr, adapter: nil, operationID: "mr", rootURL: e.root)) == "no_adapter")
        #expect(MeasurementMappingConfiguration.production.enabledWorkflows == ["RT", "ahe", "3w", "MR"])
    }

    // MARK: AC3 — one consumer for DAT, LVM and a format added only in tests

    @Test("A confirmed single-device LVM file offers the virtual file channel to catalog, reader and consumer")
    func lvmEndToEnd() throws {
        let e = try P.makeEnv(profiles: [P.ppmsProfile(), P.lvmProfile()]); defer { P.cleanup(e) }
        let source = try P.ingest(e, name: "dev_RT.lvm", bytes: P.lvm(), channels: nil)
        let id = try #require(try P.standardize(e, source, name: "dev_RT.lvm").datasetIDs.first)
        let catalog = try e.service.listMeasurementCatalog(query: .init(effectiveChannelID: "file"), rootURL: e.root)
        #expect(catalog.datasets.map(\.datasetID) == [id] && catalog.datasets.first?.effectiveChannelIDs == ["file"])
        let resolved = try P.resolve(e, id)
        #expect(try P.longitudinalResistance(resolved) == ["file": [5, 6, 7]])
        let voltage = try resolved.requireUniqueColumn(.init(quantity: .voltage, harmonic: .order(1), component: .x))
        #expect(voltage.canonicalUnit == .voltage(.volt) && voltage.values == [0.005, 0.006, 0.007] && voltage.semantics.amplitudeBasis == .rms)
        let current = try resolved.requireUniqueColumn(.init(quantity: .current))
        #expect(current.canonicalUnit == .current(.milliampere) && current.values == [1, 1, 1] && current.semantics.amplitudeBasis == .rms)
        let phase = try resolved.requireUniqueColumn(.init(quantity: .voltage, component: .theta))
        #expect(phase.canonicalUnit == .angle(.degree) && abs(phase.values[0] - 90) < 1e-9)
        // Nothing virtual is stored.
        #expect(try e.service.effectiveChannels(sourceID: source, rootURL: e.root) == nil)
    }

    @Test("Equivalent temperature and resistance in DAT and LVM reach the same consumer with the same numbers")
    func datLvmEquivalence() throws {
        let lvm = P.lvmProfile().replacingOccurrences(
            of: "\"columnMappings\":[",
            with: "\"columnMappings\":[{\"match\":{\"sourceColumnIndex\":5},\"quantity\":\"temperature\",\"sourceUnit\":\"K\",\"role\":\"sweepAxis\",\"harmonic\":{\"kind\":\"unspecified\"},\"valueOrigin\":\"measured\",\"channelSlot\":\"file\",\"required\":true},"
        ).replacingOccurrences(of: "\"2nd X\",", with: "")
        // The synthetic DAT declares the same first-harmonic resistance as the LVM profile.
        let ppms = P.ppmsProfile().replacingOccurrences(of: "{\"kind\":\"dc\"}", with: "{\"kind\":\"order\",\"order\":1}")
        let e = try P.makeEnv(profiles: [ppms, lvm]); defer { P.cleanup(e) }
        let rows = [(300, 10), (200, 20), (100, 30)].map { "0.001\t\($0.1)\t0\t\($0.1)\t0\t\($0.0)\t0\t0\t0\t\($0.1)" }
        let bytes = Data(([P.lvmNames.joined(separator: "\t"), "", "Tableau:"] + rows).joined(separator: "\n").utf8)
        let dat = try #require(try P.standardize(e, try P.ingest(e)).datasetIDs.first)
        let other = try P.ingest(e, name: "dev_RT.lvm", bytes: bytes, uid: e.s.uidB, channels: nil)
        let file = try #require(try P.standardize(e, other, name: "dev_RT.lvm").datasetIDs.first)
        func curve(_ id: String) throws -> [[Double]] {
            let resolved = try P.resolve(e, id)
            let r = try P.longitudinalResistance(resolved)
            return [try resolved.requireUniqueColumn(.init(quantity: .temperature)).values, try #require(r.values.first)]
        }
        #expect(try curve(dat) == [[300, 200, 100], [10, 20, 30]])
        #expect(try curve(file) == curve(dat))
        func meaning(_ id: String, _ query: SemanticColumnQuery) throws -> [String] {
            let column = try P.resolve(e, id).requireUniqueColumn(query)
            let s = column.semantics
            return ["\(s.quantity)", "\(String(describing: s.role))", "\(s.harmonic)", "\(String(describing: s.component))",
                    "\(String(describing: s.amplitudeBasis))", "\(s.valueOrigin)", "\(column.canonicalUnit)"]
        }
        for query in [SemanticColumnQuery(quantity: .temperature, role: .sweepAxis, harmonic: .unspecified),
                      SemanticColumnQuery(quantity: .rxx, role: .longitudinal, harmonic: .order(1))] {
            #expect(try meaning(file, query) == meaning(dat, query))
        }
        for id in [dat, file] {
            #expect(try P.resolve(e, id).matchingColumns(.init(quantity: .rxx, harmonic: .dc)).isEmpty)
        }
    }

    @Test("A phase column is never returned for a query that does not ask for the phase")
    func phaseOnlyWhenAsked() throws {
        let e = try P.makeEnv(profiles: [P.lvmProfile()]); defer { P.cleanup(e) }
        let id = try #require(try P.standardize(e, try P.ingest(e, name: "dev_RT.lvm", bytes: P.lvm(), channels: nil), name: "dev_RT.lvm").datasetIDs.first)
        let columns = try P.resolve(e, id).matchingColumns(.init(quantity: .voltage))
        #expect(columns.map(\.semantics.component) == [.x])
    }

    @Test("The same bytes owned by two Samples are not a single-device file: refused, or hidden if ownership appears later")
    func singleDeviceNeedsOneOwner() throws {
        let e = try P.makeEnv(profiles: [P.lvmProfile()]); defer { P.cleanup(e) }
        let first = try P.ingest(e, name: "dev_RT.lvm", bytes: P.lvm(), channels: nil)
        let id = try #require(try P.standardize(e, first, name: "dev_RT.lvm").datasetIDs.first)
        let second = try P.ingest(e, name: "dev_RT.lvm", bytes: P.lvm(), uid: e.s.uidB, channels: nil)
        #expect(refusal(try P.standardize(e, second, name: "dev_RT.lvm")) == "channel_conflict")
        let resolved = try P.resolve(e, id)
        #expect(resolved.effectiveChannels == nil)
        #expect(try resolved.matchingColumns(.init(quantity: .rxx)).isEmpty)
        #expect(try e.service.listMeasurementCatalog(query: .init(effectiveChannelID: "file"), rootURL: e.root).datasets.isEmpty)
    }

    @Test("A newly ingested LVM file can save a formal Plot on the file channel and read it back")
    func lvmFormalPlot() throws {
        let e = try P.makeEnv(profiles: [P.lvmProfile()]); defer { P.cleanup(e) }
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "p2alease_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: lockDir)
        #expect(lease.acquire(rootURL: e.root) == .writable)
        e.service.writeLease = lease
        defer { lease.release(); try? FileManager.default.removeItem(at: lockDir) }
        let source = try P.ingest(e, name: "dev_RT.lvm", bytes: P.lvm(), channels: nil)
        let id = try #require(try P.standardize(e, source, name: "dev_RT.lvm").datasetIDs.first)
        let resolved = try P.resolve(e, id)
        let y = try resolved.requireUniqueColumn(.init(quantity: .rxx, channelID: "file")).values
        let x = try resolved.requireUniqueColumn(.init(quantity: .current)).values
        func publish(channel: String) throws -> PlotCommitResult {
            let ref = PlotInputRef(datasetID: id, channelID: channel, revision: 1)
            let content = try XYCurvesPlotCodec.encode(
                series: [WorkbenchPlotSeries(label: "R", x: x, y: y, sourceRef: id)],
                bindings: [.init(identityKey: "k", sampleUID: e.s.uidA, datasetID: id, channelID: channel)], inputs: [ref],
                sampleUIDsByDataset: [id: e.s.uidA], png: Data([0x89, 0x50, 0x4E, 0x47]), title: "t", resolvedTitle: "t",
                xAxisLabel: "I", yAxisLabel: "R", science: .init(methodID: "test", fieldUnit: .tesla, minGapFraction: 0),
                display: TabRenderState(), showPlotGrid: false, legendAnchor: "", chartStyleOverrides: [:], globalPlotDefaults: [:],
                workflowID: "rt", workflowLabel: "RT", channelSummary: channel, savedAt: Date(), appVersion: "test"
            )
            return try e.service.publishPlot(content: content, inputs: [ref], operationID: UUID().uuidString, capturedRootURL: e.root, rootURL: e.root)
        }
        #expect(throws: LibraryAssetError.self) { try publish(channel: "ch1") }
        let saved = try publish(channel: "file")
        let stored = try XYCurvesPlotCodec.decode(files: try LibraryAssetService(libraryStore: LibraryStore()).loadPlot(plotID: saved.plotID, rootURL: e.root).files)
        #expect(stored.series.first?.y == y && stored.manifest.inputs.first?.channelID == "file")
        // A refused amendment leaves the saved Plot untouched and current.
        let row = try e.service.listPlots(rootURL: e.root)
        #expect(throws: LibraryAssetError.contextCorrectionRequiresDatasetRevision(source)) {
            try e.service.amendSourceContext(sourceID: source, operationID: "late", changes: SourceContextAmendment(effectiveChannels: [EffectiveChannel(id: "ch1")]), rootURL: e.root)
        }
        #expect(try e.service.listPlots(rootURL: e.root) == row)
    }

    /// A new container added by a test only: a faithful CSV reader plus its adapter.
    private struct SyntheticCSVAdapter: MeasurementTableLoadingAdapter {
        var adapterID: String { "synthetic_csv@1" }
        func load(sourceBytes: Data, originalFileName: String) throws -> LoadedMeasurement {
            var lines = String(decoding: sourceBytes, as: UTF8.self).split(separator: "\n").map { $0.split(separator: ",").map(String.init) }
            let names = lines.removeFirst()
            let signals = names.indices.map { index in
                MeasurementColumn(stableSourceKey: "csv\(index)", rawLabel: names[index], sourceColumnIndex: index,
                                  values: lines.map { Double($0[index]) ?? .nan }, sourceUnit: .undeclared)
            }
            return LoadedMeasurement(sourceFilePath: originalFileName, format: .delimitedText, signals: signals, rowCount: lines.count)
        }
        func standardize(sourceBytes: Data, originalFileName: String) throws -> [StandardizedDatasetItem] {
            try MeasurementTableAdapterSupport.item(from: load(sourceBytes: sourceBytes, originalFileName: originalFileName))
        }
    }

    @Test("A test-only CSV reader plus one profile reaches the same consumer through the public entry")
    func syntheticFormat() throws {
        let profile = """
        {"id":"rt_csv","version":1,"displayName":"CSV","deviceScope":"singleDevice",
         "applicability":{"containerFormat":"delimitedText","requiredWorkflowID":"RT"},
         "columnMappings":[
          {"match":{"rawLabel":"T_C"},"quantity":"temperature","sourceUnit":"C","role":"sweepAxis","harmonic":{"kind":"unspecified"},"valueOrigin":"measured","channelSlot":"file","required":true},
          {"match":{"rawLabel":"R_k"},"quantity":"rxx","sourceUnit":"kohm","role":"longitudinal","harmonic":{"kind":"dc"},"valueOrigin":"measured","channelSlot":"file","required":true},
          {"match":{"rawLabel":"V"},"quantity":"voltage","sourceUnit":"V","role":"longitudinal","harmonic":{"kind":"dc"},"valueOrigin":"measured","channelSlot":"file","required":false}],
         "requiredSignals":[{"quantity":"rxx","scope":"file"}],"undeclaredColumnPolicy":"reject"}
        """
        let e = try P.makeEnv(profiles: [profile]); defer { P.cleanup(e) }
        let source = try P.ingest(e, name: "x_RT.csv", bytes: Data("T_C,R_k,V\n0,1.5,2\n25,2.5,3\n".utf8), channels: nil)
        let id = try #require(try P.standardize(e, source, adapter: SyntheticCSVAdapter()).datasetIDs.first)
        let resolved = try P.resolve(e, id)
        #expect(try P.longitudinalResistance(resolved) == ["file": [1500, 2500]])
        #expect(try resolved.requireUniqueColumn(.init(quantity: .temperature)).values == [273.15, 298.15])
        // An optional signal without an amplitude basis is stored but cannot be consumed as an amplitude.
        #expect(throws: SemanticColumnLookupError.missingAmplitudeBasis(.voltage)) { try resolved.requireUniqueColumn(.init(quantity: .voltage)) }
    }
}
