import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Task 11 P2b A0: one instrument layout, referenced once, expands into the ordinary complete
/// profile. Synthetic data only; the second "experiment" here exists only to prove reuse.
@Suite("Mapping Book instrument layouts")
struct MeasurementMappingLayoutTests {
    typealias P = P2a

    static let layout = """
    {"id":"syn_ppms","version":1,"containerFormat":"ppmsDAT","requiredRawLabels":["Temperature (K)"],
     "channelTemplates":{"bridgeColumnTemplate":"Bridge {N} Resistance (Ohms)"},
     "columns":[
      {"id":"t","match":{"rawLabel":"Temperature (K)"},"quantity":"temperature","sourceUnit":"K","valueOrigin":"measured"},
      {"id":"h","match":{"rawLabel":"Magnetic Field (Oe)"},"quantity":"field","sourceUnit":"Oe","valueOrigin":"measured"},
      {"id":"r","match":{"bridgeTemplate":"Bridge {N} Resistance (Ohms)"},"quantityChoices":["rxx","rxy"],"sourceUnit":"ohm","valueOrigin":"instrumentComputed"}],
     "knownAuxiliaryRawLabels":["Comment"]}
    """

    static let tColumn = #"{"column":"t","role":"sweepAxis","harmonic":{"kind":"unspecified"},"channelSlot":"file","required":true}"#
    static let hColumn = #"{"column":"h","role":"auxiliary","harmonic":{"kind":"unspecified"},"channelSlot":"file","required":false}"#
    static let rColumn = #"{"column":"r","quantity":"rxx","role":"longitudinal","harmonic":{"kind":"dc"},"channelSlot":"ch{N}","required":true}"#

    static func layered(
        id: String = "rt_ppms", workflow: String = "RT", reference: String = #"{"id":"syn_ppms","version":1}"#,
        columns: [String] = [tColumn, hColumn, rColumn], signal: String = #""quantity":"rxx","role":"longitudinal""#,
        applicability: String = "", binding: String = "", extra: String = ""
    ) -> String {
        """
        {"id":"\(id)","version":1,"displayName":"RT PPMS","deviceScope":"channelScoped","layout":\(reference),
         "applicability":{"requiredWorkflowID":"\(workflow)","excludedFilenameTokens":["MR"]\(applicability)},
         "channelBinding":{"mode":"templatePerConfirmedChannel"\(binding)},
         "columnMappings":[\(columns.joined(separator: ","))],
         "requiredSignals":[{"quantity":"temperature","role":"sweepAxis","scope":"file"},{\(signal),"scope":"perConfirmedChannel"}],
         "undeclaredColumnPolicy":"allowDeclaredAuxiliary",
         "knownAuxiliaryRawLabels":["Time Stamp (sec)"],"knownAuxiliaryTemplates":["UnconfirmedBridgeResistance"]\(extra)}
        """
    }

    static func book(_ profiles: [String], layouts: [String] = [layout], schema: Int = 2) -> String {
        "{\"schemaVersion\":\(schema),\"layouts\":[\(layouts.joined(separator: ","))],\"profiles\":[\(profiles.joined(separator: ","))]}"
    }

    private func load(_ text: String) -> MeasurementMappingBookLoad { MeasurementMappingBookLoader.decode(Data(text.utf8)) }

    /// The flat spelling of `layered()`.
    private var flat: String {
        P.ppmsProfile().replacingOccurrences(
            of: P.fieldColumn,
            with: P.fieldColumn.replacingOccurrences(of: #""role":"sweepAxis""#, with: #""role":"auxiliary""#)
        )
    }

    @Test("The layered and the flat spelling are the same profile: same snapshot, same hash, same Dataset")
    func equivalence() throws {
        let layeredProfile = try #require(load(Self.book([Self.layered()])).book?.profiles.first)
        let flatProfile = try #require(load("{\"schemaVersion\":1,\"profiles\":[\(flat)]}").book?.profiles.first)
        #expect(layeredProfile == flatProfile)
        #expect(try layeredProfile.canonicalJSON() == flatProfile.canonicalJSON())

        let e = try P.makeEnv(profiles: [flat]); defer { P.cleanup(e) }
        let source = try P.ingest(e)
        let operation = UUID().uuidString
        let id = try #require(try P.standardize(e, source, op: operation).datasetIDs.first)
        // Rewriting the book with the layered spelling changes nothing that was bound.
        try P.writeBook(e, Self.book([Self.layered()]))
        #expect(try P.standardize(e, source, op: operation).datasetIDs == [id])
        #expect(try P.standardize(e, source).datasetIDs == [id])
    }

    @Test("Two experiments read one layout with their own roles, channels and requirements")
    func reuse() throws {
        let synthetic = Self.layered(
            id: "syn_field_sweep", workflow: "SYN",
            columns: [
                Self.tColumn,
                Self.hColumn.replacingOccurrences(of: #""role":"auxiliary""#, with: #""role":"sweepAxis""#),
                Self.rColumn.replacingOccurrences(of: #""quantity":"rxx","role":"longitudinal""#, with: #""quantity":"rxy","role":"transverse""#)
            ],
            signal: #""quantity":"rxy","role":"transverse""#
        )
        let profiles = try #require(load(Self.book([Self.layered(), synthetic, P.lvmProfile()])).book?.profiles)
        #expect(profiles.map(\.id) == ["rt_ppms", "syn_field_sweep", "rt_lvm"])
        #expect(profiles[0].columnMappings.map(\.quantity) == [.temperature, .externalMagneticField, .rxx])
        #expect(profiles[1].columnMappings.map(\.quantity) == [.temperature, .externalMagneticField, .rxy])
        #expect(profiles[0].columnMappings.map(\.match) == profiles[1].columnMappings.map(\.match))
        #expect(profiles[0] == load("{\"schemaVersion\":1,\"profiles\":[\(flat)]}").book?.profiles.first)

        let e = try P.makeEnv(enabled: ["RT", "SYN"]); defer { P.cleanup(e) }
        try P.writeBook(e, Self.book([Self.layered(), synthetic]))
        for (workflow, quantity, role) in [("RT", PhysicalQuantityID.rxx, SignalRole.longitudinal), ("SYN", .rxy, .transverse)] {
            let bytes = P.ppms(temperature: ["300", "200", workflow == "RT" ? "100" : "50"])
            let source = try P.ingest(e, name: "run_\(workflow).dat", bytes: bytes, workflow: workflow)
            let id = try #require(try P.standardize(e, source).datasetIDs.first)
            let column = try P.resolve(e, id).requireUniqueColumn(.init(quantity: quantity, role: role, channelID: "ch2"))
            #expect(column.values == [10, 20, 30])
        }
    }

    @Test("A layout reference that is unknown, duplicated, overriding or mismatched refuses the whole book", arguments: [
        ("unknown layout", book([layered(reference: #"{"id":"other","version":1}"#)])),
        ("layout version", book([layered(reference: #"{"id":"syn_ppms","version":2}"#)])),
        ("unknown column", book([layered(columns: [tColumn, rColumn, #"{"column":"x","harmonic":{"kind":"unspecified"},"channelSlot":"file","required":false}"#])])),
        ("column twice", book([layered(columns: [tColumn, tColumn, rColumn])])),
        ("fixed quantity restated", book([layered(columns: [tColumn.replacingOccurrences(of: #""column":"t""#, with: #""column":"t","quantity":"temperature""#), rColumn])])),
        ("choice missing", book([layered(columns: [tColumn, rColumn.replacingOccurrences(of: #""quantity":"rxx","#, with: "")])])),
        ("choice not offered", book([layered(columns: [tColumn, rColumn.replacingOccurrences(of: #""quantity":"rxx""#, with: #""quantity":"voltage""#)])])),
        ("unit restated", book([layered(columns: [tColumn.replacingOccurrences(of: #""column":"t""#, with: #""column":"t","sourceUnit":"C""#), rColumn])])),
        ("match restated", book([layered(columns: [tColumn.replacingOccurrences(of: #""column":"t""#, with: #""column":"t","match":{"rawLabel":"x"}"#), rColumn])])),
        ("origin restated", book([layered(columns: [tColumn.replacingOccurrences(of: #""column":"t""#, with: #""column":"t","valueOrigin":"setpoint""#), rColumn])])),
        ("container restated", book([layered(applicability: #","containerFormat":"ppmsDAT""#)])),
        ("template restated", book([layered(binding: #","bridgeColumnTemplate":"B {N}""#)])),
        ("auxiliary repeated", book([layered().replacingOccurrences(of: #""Time Stamp (sec)""#, with: #""Comment""#)])),
        ("duplicate layout", book([layered()], layouts: [layout, layout])),
        ("duplicate column id", book([layered()], layouts: [layout.replacingOccurrences(of: #""id":"h""#, with: #""id":"t""#)])),
        ("same source column", book([layered()], layouts: [layout.replacingOccurrences(of: "Magnetic Field (Oe)\"},", with: "Temperature (K)\"},")])),
        ("wrong unit family", book([layered()], layouts: [layout.replacingOccurrences(of: #""sourceUnit":"ohm""#, with: #""sourceUnit":"K""#)])),
        ("layout under schema 1", book([layered()], schema: 1)),
        ("unreferenced layout under schema 1", book([P.ppmsProfile()], schema: 1))
    ])
    func refusals(name: String, text: String) {
        guard case let .failed(code, detail) = load(text) else { Issue.record("\(name) was accepted"); return }
        #expect(["mapping_invalid", "mapping_book_corrupt"].contains(code), "\(name): \(code) \(detail)")
    }

    @Test("A layout that does not fit the file refuses it: missing evidence column, contradicting unit, unknown column")
    func fileMismatch() throws {
        func refusal(_ text: String, bytes: Data = P.ppms()) throws -> String? {
            let e = try P.makeEnv(); defer { P.cleanup(e) }
            try P.writeBook(e, text)
            let result = try P.standardize(e, try P.ingest(e, bytes: bytes))
            guard case let .notStandardized(code, _) = result else { return nil }
            return code
        }
        let needsMore = Self.layout.replacingOccurrences(
            of: #""requiredRawLabels":["Temperature (K)"]"#, with: #""requiredRawLabels":["Temperature (K)","Number of Readings"]"#
        )
        #expect(try refusal(Self.book([Self.layered()], layouts: [needsMore])) == "mapping_missing")
        let kiloohm = Self.layout.replacingOccurrences(of: #""sourceUnit":"ohm""#, with: #""sourceUnit":"kohm""#)
        #expect(try refusal(Self.book([Self.layered()], layouts: [kiloohm])) == "unit_mismatch")
        var text = String(decoding: P.ppms(), as: UTF8.self)
        text = text.replacingOccurrences(of: "Time Stamp (sec)", with: "Surprise")
        #expect(try refusal(Self.book([Self.layered()]), bytes: Data(text.utf8)) == "undeclared_columns")
    }

    @Test("Changing a layout changes the hash of its referrers only, and never an existing Dataset")
    func layoutChange() throws {
        let changed = Self.layout.replacingOccurrences(of: #""knownAuxiliaryRawLabels":["Comment"]"#, with: #""knownAuxiliaryRawLabels":["Comment","Extra"]"#)
        func hashes(_ layout: String) throws -> [String] {
            try #require(load(Self.book([Self.layered(), P.lvmProfile()], layouts: [layout])).book).profiles.map { try $0.contentHash() }
        }
        let before = try hashes(Self.layout), after = try hashes(changed)
        #expect(before[0] != after[0] && before[1] == after[1])

        let e = try P.makeEnv(); defer { P.cleanup(e) }
        try P.writeBook(e, Self.book([Self.layered()]))
        let source = try P.ingest(e)
        let operation = UUID().uuidString
        let id = try #require(try P.standardize(e, source, op: operation).datasetIDs.first)
        guard case let .standardized(original) = try P.resolve(e, id).table else { Issue.record("not mapped"); return }

        try P.writeBook(e, Self.book([Self.layered()], layouts: [changed]))
        guard case let .standardized(reread) = try P.resolve(e, id).table else { Issue.record("not mapped"); return }
        #expect(reread.mappingProvenance == original.mappingProvenance)
        #expect(try P.resolve(e, id).identity.revision == 1)
        #expect(throws: (any Error).self) { try P.standardize(e, source, op: operation) }
        #expect(throws: (any Error).self) { try P.standardize(e, source) }
    }
}
