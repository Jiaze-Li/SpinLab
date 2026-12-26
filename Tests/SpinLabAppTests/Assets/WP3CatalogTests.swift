import Foundation
import Testing
@testable import SpinLabApp

/// WP3 (Task 11 batch B): public measurement catalog, the single read seam and the V2 search hits.
/// Synthetic fixtures in isolated temporary Libraries only.
@Suite("WP3 catalog, read seam and hits")
struct WP3CatalogTests {
    typealias T = AssetTestSupport
    typealias I = WP1SourceIngestTests

    /// A PPMS-like AHE sweep: a field loop with a linear background and a switching step on each bridge.
    static func ahe(seed: Double = 0, bridges: [Int] = [1, 2, 3]) -> Data {
        var fields: [Double] = []
        var h = -20000.0
        while h < 20000 { fields.append(h); h += 1000 }
        fields.append(20000)
        var h2 = 20000.0
        while h2 > -20000 { fields.append(h2); h2 -= 1000 }
        fields.append(-20000)
        let columns = ["Comment", "Time Stamp (sec)", "Temperature (K)", "Magnetic Field (Oe)"]
            + bridges.map { "Bridge \($0) Resistance (Ohms)" }
        var lines = ["[Header]", "TITLE,synthetic", "[Data]", columns.joined(separator: ",")]
        var state = -1.0
        for (index, field) in fields.enumerated() {
            let upSweep = index <= 40
            if upSweep, field >= 3000 { state = 1 }
            if !upSweep, field <= -3000 { state = -1 }
            let resistances = bridges.map { b -> String in
                let value = Double(b) * 0.001 * field + (0.5 + 0.1 * Double(b)) * state + 100 * Double(b) + seed
                return String(value)
            }
            lines.append((["", String(index + 1), "10.0", String(field)] + resistances).joined(separator: ","))
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    struct Env {
        let s: T.Scenario
        var service: LibraryAssetService { s.service }
    }

    static func makeEnv() throws -> Env {
        let s = try T.makeScenario()
        s.service.mappingConfiguration = MeasurementMappingConfiguration(
            enabledWorkflows: [], loadBook: { .failed(code: "mapping_book_unavailable", detail: "none") }, filenameRules: { nil }
        )
        return Env(s: s)
    }

    @discardableResult
    static func store(
        _ e: Env, uid: String, name: String = "AHE_10K.dat", bytes: Data? = nil, workflow: String? = "ahe",
        channels: [String]? = ["ch1", "ch2", "ch3"], conditions: [String: String] = ["temperature": "10K"],
        measuredAt: String? = nil, standardize: Bool = true
    ) throws -> (sourceID: String, datasetIDs: [String]) {
        let file = try I.writeFile(bytes ?? ahe(), name: name)
        let context = SourceContextInput(
            workflowID: workflow, workflowOrigin: workflow == nil ? .unknown : .manual,
            conditions: conditions.mapValues { ContextConditionValue(value: $0, origin: .manual) },
            measuredAt: measuredAt, measuredAtOrigin: measuredAt == nil ? .unknown : .rule
        )
        let receipt = try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: uid, operationID: UUID().uuidString, context: context,
                effectiveChannels: channels?.map { EffectiveChannel(id: $0) }
            ), rootURL: e.s.root
        )
        guard standardize else { return (receipt.sourceID, []) }
        let adapter = StandardizationAdapterRegistry.adapter(fileName: name, confirmedWorkflowID: workflow)
        let result = try e.service.standardizeSource(
            sourceID: receipt.sourceID, adapter: adapter, operationID: UUID().uuidString, rootURL: e.s.root
        )
        return (receipt.sourceID, result.datasetIDs)
    }

    // MARK: AC7 — catalog

    @Test("Catalog rows carry the confirmed workflow, conditions, channels and time of each Sample's own Source")
    func catalogRows() throws {
        let e = try Self.makeEnv(); defer { try? FileManager.default.removeItem(at: e.s.root) }
        let a = try Self.store(e, uid: e.s.uidA, channels: ["ch1"], measuredAt: "2026-11-01T10:00:00Z")
        let b = try Self.store(e, uid: e.s.uidB, channels: ["ch3", "ch2"], conditions: ["temperature": "20K"], measuredAt: "2026-11-03T10:00:00Z")
        let catalog = try e.service.listMeasurementCatalog(rootURL: e.s.root)
        #expect(catalog.datasets.count == 2 && catalog.sourceOnly.isEmpty)
        let ea = try #require(catalog.datasets.first { $0.datasetID == a.datasetIDs[0] })
        let eb = try #require(catalog.datasets.first { $0.datasetID == b.datasetIDs[0] })
        #expect(ea.sampleUID == e.s.uidA && ea.effectiveChannelIDs == ["ch1"] && ea.workflowID == "ahe")
        #expect(eb.sampleUID == e.s.uidB && eb.effectiveChannelIDs == ["ch2", "ch3"])
        #expect(ea.conditionValues == ["temperature": "10K"] && eb.conditionValues == ["temperature": "20K"])
        #expect(ea.measuredAt == "2026-11-01T10:00:00Z" && ea.datasetFormat == MeasurementTableCodec.format)
        #expect(ea.batchID == "PN501" && eb.batchID == "PN502" && ea.sourceID == a.sourceID)

        // Filters: Sample, workflow, condition, channel, time window. An unknown time never matches a window.
        func ids(_ q: MeasurementCatalogQuery) throws -> [String] {
            try e.service.listMeasurementCatalog(query: q, rootURL: e.s.root).datasets.map(\.datasetID)
        }
        #expect(try ids(.init(sampleUID: e.s.uidB)) == [b.datasetIDs[0]])
        #expect(try ids(.init(workflowID: "AHE")).count == 2 && (try ids(.init(workflowID: "rt"))).isEmpty)
        #expect(try ids(.init(conditions: ["temperature": " 20k "])) == [b.datasetIDs[0]])
        #expect(try ids(.init(effectiveChannelID: "ch3")) == [b.datasetIDs[0]])
        let formatter = ISO8601DateFormatter()
        #expect(try ids(.init(measuredFrom: formatter.date(from: "2026-11-02T00:00:00Z"))) == [b.datasetIDs[0]])
        #expect(try ids(.init(measuredThrough: formatter.date(from: "2026-11-02T00:00:00Z"))) == [a.datasetIDs[0]])
    }

    @Test("Unknown workflow, channels, conditions and time stay unknown and never match a filter")
    func unknownIsNotMatched() throws {
        let e = try Self.makeEnv(); defer { try? FileManager.default.removeItem(at: e.s.root) }
        let u = try Self.store(e, uid: e.s.uidA, workflow: nil, channels: nil, conditions: [:])
        let entry = try #require(try e.service.listMeasurementCatalog(rootURL: e.s.root).datasets.first)
        #expect(entry.datasetID == u.datasetIDs[0] && entry.workflowID == nil && !entry.workflowOrigin.isConfirmed)
        #expect(entry.effectiveChannels == nil && entry.conditions.isEmpty && entry.measuredAt == nil)
        func count(_ q: MeasurementCatalogQuery) throws -> Int { try e.service.listMeasurementCatalog(query: q, rootURL: e.s.root).datasets.count }
        #expect(try count(.init(workflowID: "ahe")) == 0)
        #expect(try count(.init(effectiveChannelID: "ch1")) == 0)
        #expect(try count(.init(conditions: ["temperature": "10K"])) == 0)
        #expect(try count(.init(measuredFrom: .distantPast)) == 0)
        #expect(try count(.init(sampleUID: e.s.uidA)) == 1)
    }

    @Test("Source-only Sources are listed separately and never as Datasets; trashed Samples disappear from both")
    func sourceOnlyAndTrash() throws {
        let e = try Self.makeEnv(); defer { try? FileManager.default.removeItem(at: e.s.root) }
        let ok = try Self.store(e, uid: e.s.uidA)
        let pending = try Self.store(e, uid: e.s.uidA, name: "pending.dat", standardize: false)
        let refused = try Self.store(e, uid: e.s.uidB, name: "notes.xyz", workflow: "mr", channels: nil)
        var catalog = try e.service.listMeasurementCatalog(rootURL: e.s.root)
        #expect(catalog.datasets.map(\.datasetID) == [ok.datasetIDs[0]])
        #expect(Set(catalog.sourceOnly.map(\.sourceID)) == [pending.sourceID, refused.sourceID])
        #expect(catalog.sourceOnly.first { $0.sourceID == pending.sourceID }?.standardization == .pending)

        _ = try e.s.store.moveSampleToTrash(sample: e.s.sampleA, rootURL: e.s.root)
        catalog = try e.service.listMeasurementCatalog(rootURL: e.s.root)
        #expect(catalog.datasets.isEmpty && catalog.sourceOnly.map(\.sourceID) == [refused.sourceID])
    }

    // MARK: AC7 — the read seam

    @Test("resolveMeasurementInput returns the faithful table with identity and context; cross-Sample and stale reads fail")
    func resolverReads() throws {
        let e = try Self.makeEnv(); defer { try? FileManager.default.removeItem(at: e.s.root) }
        let a = try Self.store(e, uid: e.s.uidA, channels: ["ch1"])
        let id = a.datasetIDs[0]
        let resolved = try e.service.resolveMeasurementInput(datasetID: id, expectedSampleUID: e.s.uidA, expectedRevision: 1, rootURL: e.s.root)
        #expect(resolved.identity == ResolvedMeasurementIdentity(datasetID: id, revision: 1, sourceID: a.sourceID, sampleUID: e.s.uidA, originalFileName: "AHE_10K.dat"))
        #expect(resolved.workflowID == "ahe" && resolved.conditions == ["temperature": "10K"])
        let table = try resolved.loaded
        #expect(resolved.effectiveChannels?.map(\.id) == ["ch1"] && table.format == .ppmsDAT)
        let expected = try PPMSDATLoader().load(fileURL: try I.writeFile(Self.ahe(), name: "x.dat"))
        #expect(table.signals.map { $0.values.map(\.bitPattern) } == expected.signals.map { $0.values.map(\.bitPattern) })

        // Another Sample's signal is never read as this Sample's.
        #expect(throws: LibraryAssetError.self) {
            _ = try e.service.resolveMeasurementInput(datasetID: id, expectedSampleUID: e.s.uidB, rootURL: e.s.root)
        }
        #expect(throws: LibraryAssetError.self) {
            _ = try e.service.resolveMeasurementInput(datasetID: id, expectedRevision: 7, rootURL: e.s.root)
        }
        _ = try e.s.store.moveSampleToTrash(sample: e.s.sampleA, rootURL: e.s.root)
        #expect(throws: LibraryAssetError.self) { _ = try e.service.resolveMeasurementInput(datasetID: id, rootURL: e.s.root) }
    }

    @Test("Unconfirmed channels come back as nil, never as 'all channels'")
    func resolverUnknownChannels() throws {
        let e = try Self.makeEnv(); defer { try? FileManager.default.removeItem(at: e.s.root) }
        let a = try Self.store(e, uid: e.s.uidA, channels: nil)
        let resolved = try e.service.resolveMeasurementInput(datasetID: a.datasetIDs[0], rootURL: e.s.root)
        #expect(resolved.effectiveChannels == nil)
    }

    // MARK: AC7 — Workbench hits

    @Test("Only registered, confirmed workflows become hits; Source-only, MR and unknown-workflow tables do not")
    func hitsRespectRegistry() throws {
        let e = try Self.makeEnv(); defer { try? FileManager.default.removeItem(at: e.s.root) }
        let ahe = try Self.store(e, uid: e.s.uidA, measuredAt: "2026-11-01T10:00:00Z")
        _ = try Self.store(e, uid: e.s.uidA, name: "unknown.dat", workflow: nil, channels: nil, conditions: [:])
        _ = try Self.store(e, uid: e.s.uidB, name: "MR.dat", workflow: "mr", channels: nil)
        _ = try Self.store(e, uid: e.s.uidB, name: "pending.dat", standardize: false)
        let afmFile = try T.writeFixture()
        let afm = try T.ingest(e.s, file: afmFile, target: e.s.uidB)

        let useCase = SearchWorkflowMeasurementsUseCase()
        let hits = try useCase.standardDatasetHits(
            rootURL: e.s.root, libraryAccess: e.s.store, textTokens: [], numericTerms: [], displayNameByID: ["ahe": "AHE", "afm": "AFM"]
        )
        #expect(Set(hits.map(\.id)) == [ahe.datasetIDs[0], afm.datasetIDs[0]])
        let hit = try #require(hits.first { $0.id == ahe.datasetIDs[0] })
        #expect(hit.workflowID == "ahe" && hit.channels == ["ch1", "ch2", "ch3"] && hit.conditions == ["temperature": "10K"])
        #expect(hit.appliedAt == ISO8601DateFormatter().date(from: "2026-11-01T10:00:00Z"))
        #expect(hit.measurementFilePath.isEmpty && hit.sourceFilePath.isEmpty)
        guard case let .datasetV2(datasetID, sourceID, sampleUID, name, channels)? = hit.inputRef else { Issue.record("no input ref"); return }
        #expect(datasetID == ahe.datasetIDs[0] && sourceID == ahe.sourceID && sampleUID == e.s.uidA && name == "AHE_10K.dat" && channels == hit.channels)
        // The AFM hit keeps its workflow and its dataset channels.
        #expect(hits.first { $0.id == afm.datasetIDs[0] }?.workflowID == "afm")

        // Text search covers workflow, conditions, channels and file name; an unrelated word matches nothing.
        func ids(_ tokens: [String]) throws -> Set<String> {
            Set(try useCase.standardDatasetHits(rootURL: e.s.root, libraryAccess: e.s.store, textTokens: tokens, numericTerms: [], displayNameByID: [:]).map(\.id))
        }
        #expect(try ids(["ahe"]) == [ahe.datasetIDs[0]])
        #expect(try ids(["10k"]) == [ahe.datasetIDs[0]])
        #expect(try ids(["ch3"]) == [ahe.datasetIDs[0]])
        #expect(try ids(["nonexistentword"]).isEmpty)
    }

    @Test("Numeric terms match the owning Sample's numeric tags like V1; a missing tag falls back to a text token")
    func numericTerms() throws {
        let e = try Self.makeEnv(); defer { try? FileManager.default.removeItem(at: e.s.root) }
        let ahe = try Self.store(e, uid: e.s.uidA)
        let useCase = SearchWorkflowMeasurementsUseCase()
        // The fixture Sample has no numeric tags, so a numeric term can only match by text token.
        let none = try useCase.standardDatasetHits(
            rootURL: e.s.root, libraryAccess: e.s.store, textTokens: [],
            numericTerms: [(value: 60, field: "能量", fallbackToken: "60mj")], displayNameByID: [:]
        )
        #expect(none.isEmpty)
        let tags = SearchWorkflowMeasurementsUseCase.numericTermsSatisfied(
            [(value: 60, field: "能量", fallbackToken: "60mj")], sampleNumericTags: ["能量": 61], tokens: []
        )
        #expect(tags)
        #expect(!SearchWorkflowMeasurementsUseCase.numericTermsSatisfied(
            [(value: 60, field: "能量", fallbackToken: "60mj")], sampleNumericTags: ["能量": 90], tokens: ["60mj"]
        ))
        #expect(SearchWorkflowMeasurementsUseCase.numericTermsSatisfied(
            [(value: 60, field: "能量", fallbackToken: "60mj")], sampleNumericTags: [:], tokens: ["60mj"]
        ))
        _ = ahe
    }

    @Test("Growth parameters live on the Batch: numeric search finds the Dataset through batch.json, wrong values and other Batches do not match")
    func numericTermsReadBatchGrowth() throws {
        let e = try Self.makeEnv(); defer { try? FileManager.default.removeItem(at: e.s.root) }
        let a = try Self.store(e, uid: e.s.uidA)
        let b = try Self.store(e, uid: e.s.uidB, name: "AHE_B.dat")
        // Batch A (PN501) records growth temperature 800 and oxygen pressure 5; Batch B has none.
        let batchURL = e.s.store.v2BatchDirectoryURL(e.s.root, batchID: e.s.sampleA.batchId).appending(path: "batch.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: batchURL)) as? [String: Any])
        json["numericTags"] = ["生长温度": 800.0, "氧压": 5.0]
        try JSONSerialization.data(withJSONObject: json).write(to: batchURL)
        let useCase = SearchWorkflowMeasurementsUseCase()
        func ids(_ terms: [(value: Double, field: String, fallbackToken: String)]) throws -> Set<String> {
            Set(try useCase.standardDatasetHits(rootURL: e.s.root, libraryAccess: e.s.store, textTokens: [], numericTerms: terms, displayNameByID: [:]).map(\.id))
        }
        #expect(try ids([(value: 800, field: "生长温度", fallbackToken: "800c")]) == Set(a.datasetIDs))
        #expect(try ids([(value: 810, field: "生长温度", fallbackToken: "810c")]) == Set(a.datasetIDs), "inside the default tolerance")
        #expect(try ids([(value: 300, field: "生长温度", fallbackToken: "300c")]).isEmpty)
        #expect(try ids([(value: 800, field: "生长温度", fallbackToken: "800c"), (value: 5, field: "氧压", fallbackToken: "5pa")]) == Set(a.datasetIDs))
        // The other Batch's data never matches Batch A's parameters.
        #expect(try ids([(value: 800, field: "生长温度", fallbackToken: "800c")]).isDisjoint(with: Set(b.datasetIDs)))
        // The catalog entry carries the merged tags.
        let entry = try #require(try e.service.listMeasurementCatalog(query: MeasurementCatalogQuery(datasetID: a.datasetIDs[0]), rootURL: e.s.root).datasets.first)
        #expect(entry.sampleNumericTags["生长温度"] == 800)
    }

    @Test("A V2 hit carries the owner Sample's key like a V1 hit, so the Workbench finds the Sample's numeric display")
    func hitSampleKeyFindsNumericDisplay() async throws {
        let e = try Self.makeEnv(); defer { try? FileManager.default.removeItem(at: e.s.root) }
        let a = try Self.store(e, uid: e.s.uidA)
        let afm = try T.ingest(e.s, file: try T.writeFixture(), target: e.s.uidB)
        // Batch A shows its growth temperature in titles and legends; Batch B shows nothing.
        let batchURL = e.s.store.v2BatchDirectoryURL(e.s.root, batchID: e.s.sampleA.batchId).appending(path: "batch.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: batchURL)) as? [String: Any])
        json["numericDisplay"] = ["生长温度": "800"]
        try JSONSerialization.data(withJSONObject: json).write(to: batchURL)
        _ = try e.s.store.syncIndexFromFilesystem(rootURL: e.s.root)

        let hits = try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
            rootURL: e.s.root, libraryAccess: e.s.store, textTokens: [], numericTerms: [], displayNameByID: [:]
        )
        let aheHit = try #require(hits.first { $0.id == a.datasetIDs[0] })
        let afmHit = try #require(hits.first { $0.id == afm.datasetIDs[0] })
        #expect(e.s.sampleA.id != e.s.sampleA.displayName, "the fixture must tell the key from the display name")
        #expect(aheHit.sampleKey == e.s.sampleA.id && afmHit.sampleKey == e.s.sampleB.id)

        let display = await SpinLabDataActor().lookupSampleNumericDisplays(
            libraryRootPath: e.s.root.path, sampleKeys: [aheHit.sampleKey, afmHit.sampleKey]
        )
        #expect(display[aheHit.sampleKey]?["生长温度"] == "800")
        #expect(display[afmHit.sampleKey] == nil)
    }

    @Test("A Source with an unconfirmed workflow is a table Dataset but no AHE hit, and a standardized one cannot be amended yet")
    func standardizedSourceCannotBeAmendedIntoAHit() throws {
        let e = try Self.makeEnv(); defer { try? FileManager.default.removeItem(at: e.s.root) }
        let u = try Self.store(e, uid: e.s.uidA, workflow: nil, channels: nil, conditions: [:])
        func hitCount() throws -> Int {
            try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
                rootURL: e.s.root, libraryAccess: e.s.store, textTokens: [], numericTerms: [], displayNameByID: [:]
            ).count
        }
        #expect(try hitCount() == 0)
        #expect(throws: LibraryAssetError.contextCorrectionRequiresDatasetRevision(u.sourceID)) {
            try e.service.amendSourceContext(
                sourceID: u.sourceID, operationID: "amend-1",
                changes: SourceContextAmendment(workflowID: "ahe", effectiveChannels: [EffectiveChannel(id: "ch1")]), rootURL: e.s.root
            )
        }
        #expect(try hitCount() == 0)
        // Filled in before standardization, the same facts do make it a hit.
        let v = try Self.store(e, uid: e.s.uidB, workflow: nil, channels: nil, conditions: [:], standardize: false)
        _ = try e.service.amendSourceContext(
            sourceID: v.sourceID, operationID: "amend-2",
            changes: SourceContextAmendment(workflowID: "ahe", effectiveChannels: [EffectiveChannel(id: "ch1")]), rootURL: e.s.root
        )
        _ = try e.service.standardizeSource(
            sourceID: v.sourceID, adapter: PPMSDATStandardizationAdapter(), operationID: "std-after", rootURL: e.s.root
        )
        #expect(try hitCount() == 1)
    }
}
