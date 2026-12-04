import Foundation
import Testing
@testable import SpinLabApp

/// Synthetic fixtures for Task 11 P2a. Every Library and Rules Book here is a temporary directory.
enum P2a {
    typealias T = AssetTestSupport

    struct Env {
        let s: T.Scenario
        let rules: URL
        var service: LibraryAssetService { s.service }
        var root: URL { s.root }
    }

    static func makeEnv(profiles: [String]? = nil, enabled: Set<String> = ["RT"]) throws -> Env {
        let s = try T.makeScenario()
        let rules = FileManager.default.temporaryDirectory.appending(path: "SpinLab_P2a_rules_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
        let env = Env(s: s, rules: rules)
        if let profiles { try write(env, profiles: profiles) }
        s.service.mappingConfiguration = MeasurementMappingConfiguration(
            enabledWorkflows: enabled,
            loadBook: { MeasurementMappingBookLoader.load(configDirectoryURL: rules) },
            filenameRules: { FilenameRuleSet.empty() }
        )
        return env
    }

    static func cleanup(_ e: Env) {
        try? FileManager.default.removeItem(at: e.root)
        try? FileManager.default.removeItem(at: e.rules)
    }

    static func write(_ e: Env, profiles: [String]) throws {
        try writeBook(e, "{\"schemaVersion\":1,\"profiles\":[\(profiles.joined(separator: ","))]}")
    }

    static func writeBook(_ e: Env, _ text: String) throws {
        try Data(text.utf8).write(to: e.rules.appending(path: MeasurementMappingBook.fileName))
    }

    static func removeBook(_ e: Env) throws {
        try FileManager.default.removeItem(at: e.rules.appending(path: MeasurementMappingBook.fileName))
    }

    // MARK: Profiles

    static let temperatureColumn = """
    {"match":{"rawLabel":"Temperature (K)"},"quantity":"temperature","sourceUnit":"K","role":"sweepAxis","harmonic":{"kind":"unspecified"},"valueOrigin":"measured","channelSlot":"file","required":true}
    """
    static let fieldColumn = """
    {"match":{"rawLabel":"Magnetic Field (Oe)"},"quantity":"field","sourceUnit":"Oe","role":"sweepAxis","harmonic":{"kind":"unspecified"},"valueOrigin":"measured","channelSlot":"file","required":false}
    """
    static func bridgeColumn(unit: String = "ohm", extra: String = "") -> String {
        """
        {"match":{"bridgeTemplate":"Bridge {N} Resistance (Ohms)"},"quantity":"rxx","sourceUnit":"\(unit)","role":"longitudinal","harmonic":{"kind":"dc"},"valueOrigin":"instrumentComputed","channelSlot":"ch{N}","required":true\(extra)}
        """
    }

    static func ppmsProfile(
        id: String = "rt_ppms", version: Int = 1, columns: [String]? = nil, extraApplicability: String = ""
    ) -> String {
        """
        {"id":"\(id)","version":\(version),"displayName":"RT PPMS","deviceScope":"channelScoped",
         "applicability":{"containerFormat":"ppmsDAT","requiredWorkflowID":"RT","requiredRawLabels":["Temperature (K)"],"excludedFilenameTokens":["MR"]\(extraApplicability)},
         "channelBinding":{"mode":"templatePerConfirmedChannel","bridgeColumnTemplate":"Bridge {N} Resistance (Ohms)"},
         "columnMappings":[\((columns ?? [temperatureColumn, fieldColumn, bridgeColumn()]).joined(separator: ","))],
         "requiredSignals":[{"quantity":"temperature","role":"sweepAxis","scope":"file"},{"quantity":"rxx","role":"longitudinal","scope":"perConfirmedChannel"}],
         "undeclaredColumnPolicy":"allowDeclaredAuxiliary",
         "knownAuxiliaryRawLabels":["Comment","Time Stamp (sec)"],
         "knownAuxiliaryTemplates":["UnconfirmedBridgeResistance"]}
        """
    }

    static let lvmNames = ["I", "1st X", "1st Y", "1st R", "1st Theta", "2nd X", "2nd Y", "2nd R", "2nd Theta", "R_H"]

    static func lvmProfile(id: String = "rt_lvm", checkTolerance: Double = 0.001) -> String {
        func column(_ index: Int, _ body: String) -> String {
            "{\"match\":{\"sourceColumnIndex\":\(index),\"declaredColumnName\":\"\(lvmNames[index])\"},\(body),\"channelSlot\":\"file\"}"
        }
        let current = column(0, "\"quantity\":\"current\",\"sourceUnit\":\"A\",\"role\":\"excitation\",\"harmonic\":{\"kind\":\"order\",\"order\":1},\"amplitudeBasis\":\"rms\",\"valueOrigin\":\"setpoint\",\"required\":true")
        let voltage = column(1, "\"quantity\":\"voltage\",\"sourceUnit\":\"mV\",\"role\":\"longitudinal\",\"harmonic\":{\"kind\":\"order\",\"order\":1},\"component\":\"x\",\"amplitudeBasis\":\"rms\",\"valueOrigin\":\"measured\",\"required\":true")
        let phase = column(4, "\"quantity\":\"voltage\",\"sourceUnit\":\"radian\",\"role\":\"longitudinal\",\"harmonic\":{\"kind\":\"order\",\"order\":1},\"component\":\"theta\",\"valueOrigin\":\"measured\",\"required\":false")
        let resistance = column(9, "\"quantity\":\"rxx\",\"sourceUnit\":\"ohm\",\"role\":\"longitudinal\",\"harmonic\":{\"kind\":\"order\",\"order\":1},\"valueOrigin\":\"instrumentComputed\",\"required\":true")
        let aux = [2, 3, 5, 6, 7, 8].map { "\"\(lvmNames[$0])\"" }.joined(separator: ",")
        return """
        {"id":"\(id)","version":1,"displayName":"RT LVM","deviceScope":"singleDevice",
         "applicability":{"containerFormat":"zurichLVM","requiredWorkflowID":"RT","firstColumnHeaderName":"I","expectedDataColumnCount":10},
         "columnMappings":[\([current, voltage, phase, resistance].joined(separator: ","))],
         "requiredSignals":[{"quantity":"rxx","role":"longitudinal","scope":"file"}],
         "consistencyChecks":[{"kind":"resistanceMatchesVoltageOverCurrent","resistance":{"quantity":"rxx"},"voltage":{"quantity":"voltage","component":"x"},"current":{"quantity":"current"},"relativeTolerance":\(checkTolerance)}],
         "undeclaredColumnPolicy":"allowDeclaredAuxiliary","knownAuxiliaryRawLabels":[\(aux)]}
        """
    }

    // MARK: Files

    /// `bridges[i]` are the cells of bridge `i+1`.
    static func ppms(temperature: [String] = ["300", "200", "100"], field: [String] = ["0", "10000", "-10000"], bridges: [[String]]? = nil) -> Data {
        let cells = bridges ?? [["1", "2", "3"], ["10", "20", "30"], ["100", "200", "300"]]
        let header = ["Comment", "Time Stamp (sec)", "Temperature (K)", "Magnetic Field (Oe)"]
            + cells.indices.map { "Bridge \($0 + 1) Resistance (Ohms)" }
        var lines = ["[Header]", "TITLE,synthetic", "[Data]", header.joined(separator: ",")]
        for row in temperature.indices {
            lines.append((["", String(row + 1), temperature[row], field[row]] + cells.map { $0[row] }).joined(separator: ","))
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    /// Current in A, in-phase voltage in mV, resistance in ohm with R = V/I.
    static func lvm(extraRow: String? = nil) -> Data {
        var lines = [lvmNames.joined(separator: "\t"), "", "Tableau:"]
        for r in [5.0, 6.0, 7.0] {
            lines.append(["0.001", String(r), "0", String(r), "1.5707963267948966", "0", "0", "0", "0", String(r)].joined(separator: "\t"))
        }
        if let extraRow { lines.append(extraRow) }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    // MARK: Library steps

    @discardableResult
    static func ingest(
        _ e: Env, name: String = "run_RT.dat", bytes: Data? = nil, uid: String? = nil, workflow: String? = "RT",
        origin: ContextOrigin = .manual, channels: [String]? = ["ch2"]
    ) throws -> String {
        let file = try WP1SourceIngestTests.writeFile(bytes ?? ppms(), name: name)
        return try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: uid ?? e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(workflowID: workflow, workflowOrigin: workflow == nil ? .unknown : origin),
                effectiveChannels: channels?.map { EffectiveChannel(id: $0) }
            ), rootURL: e.root
        ).sourceID
    }

    static func adapter(for name: String) -> any AssetStandardizationAdapter {
        name.hasSuffix(".lvm") ? ZurichLVMStandardizationAdapter() : PPMSDATStandardizationAdapter()
    }

    @discardableResult
    static func standardize(
        _ e: Env, _ sourceID: String, name: String = "run_RT.dat", op: String = UUID().uuidString,
        adapter custom: (any AssetStandardizationAdapter)? = nil, profile: String? = nil
    ) throws -> StandardizationResult {
        try e.service.standardizeSource(
            sourceID: sourceID, adapter: custom ?? adapter(for: name), operationID: op, rootURL: e.root, mappingProfileID: profile
        )
    }

    static func resolve(_ e: Env, _ datasetID: String) throws -> ResolvedMeasurement {
        try e.service.resolveMeasurementInput(datasetID: datasetID, rootURL: e.root)
    }

    /// The one analysis-side consumer of this suite: it only asks for meanings.
    static func longitudinalResistance(_ resolved: ResolvedMeasurement) throws -> [String: [Double]] {
        var result: [String: [Double]] = [:]
        for channel in resolved.effectiveChannels ?? [] {
            result[channel.id] = try resolved.requireUniqueColumn(
                SemanticColumnQuery(quantity: .rxx, role: .longitudinal, channelID: channel.id)
            ).values
        }
        return result
    }

    static func count(_ e: Env, _ sql: String) throws -> Int {
        let db = try #require(try LibraryAssetDatabase.open(rootURL: e.root, createIfMissing: false))
        return try db.query(sql).count
    }
}

extension P2a {
    /// Content hash of the unedited PPMS profile.
    static func ppmsHash() throws -> String {
        let book = try #require(MeasurementMappingBookLoader.decode(Data("{\"schemaVersion\":1,\"profiles\":[\(ppmsProfile())]}".utf8)).book)
        return try book.profiles[0].contentHash()
    }
}
