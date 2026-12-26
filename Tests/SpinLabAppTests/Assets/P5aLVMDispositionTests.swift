import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Task 11 P5a §4.3–4.4 — the shipped 3ω LVM profiles, and the decision recorded in a Source's own
/// context that every later standardization obeys. Numbers are invented.
@Suite("3ω LVM profiles and recorded disposition")
struct P5aLVMDispositionTests {
    typealias P = P2a

    static let headerLine = "Field 1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H Frequency_after is zurich "
        + "Field1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H"

    static func lvm(width: Int = 11, firstColumn: String = "Field", rows: Int = 5) -> Data {
        var header = headerLine
        if firstColumn != "Field" { header = header.replacingOccurrences(of: "Field", with: firstColumn) }
        var lines = [header, " ", " "]
        let loopFields: [Double] = rows == 5 ? [-10000, 0, 10000, 0, -10000] : (0..<rows).map { Double(-10000 + $0 * 10000) }
        for row in 0..<rows {
            var cells = Array(repeating: "0.002", count: width)
            cells[0] = String(Int(loopFields[row]))
            cells[1] = "0.01"; cells[5] = "0.0004"; cells[9] = "120.5"
            if width > 10 { cells[10] = "317.2" }
            lines.append(cells.joined(separator: "\t"))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    static func env() throws -> P2a.Env {
        let e = try P2a.makeEnv(enabled: ["3w"])
        try P2a.writeBook(e, RTFixtures.defaultBookText())
        return e
    }

    static func ingest(
        _ e: P2a.Env, _ bytes: Data, name: String = "SL1_0deg_3w_10K.lvm", disposition: StandardizationDisposition? = nil,
        withCurrent: Bool = true
    ) throws -> String {
        let file = try WP1SourceIngestTests.writeFile(bytes, name: name)
        var interpretation: [String: String] = [:]
        if let disposition { interpretation[StandardizationDisposition.interpretationKey] = { switch disposition { case let .profile(id): "profile:\(id)"; case .declined: "declined"; case .incomplete: "incomplete" } }() }
        return try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(
                    workflowID: "3w", workflowOrigin: .manual,
                    conditions: withCurrent ? ["current": ContextConditionValue(value: "1", origin: .manual)] : [:],
                    interpretation: interpretation
                ),
                effectiveChannels: nil
            ), rootURL: e.root
        ).sourceID
    }

    static func standardize(_ e: P2a.Env, _ source: String, profile: String? = nil) throws -> StandardizationResult {
        try e.service.standardizeSource(
            sourceID: source, adapter: ZurichLVMStandardizationAdapter(), operationID: UUID().uuidString, rootURL: e.root,
            mappingProfileID: profile
        )
    }

    private func code(_ result: StandardizationResult) -> String? {
        if case let .notStandardized(code, _) = result { return code }
        return nil
    }

    private func harmonics(_ e: P2a.Env, _ result: StandardizationResult) throws -> Set<Int> {
        let resolved = try P.resolve(e, try #require(result.datasetIDs.first))
        guard case let .standardized(dataset) = resolved.table else { return [] }
        return Set(dataset.columns.compactMap { column -> Int? in
            guard let s = column.semantics, s.quantity == .voltage, s.component == .x, case let .order(n) = s.harmonic else { return nil }
            return n
        })
    }

    @Test("The normal profile gives 1ω and 3ω; the field is converted from Oe; the current is computed from the file")
    func normalProfile() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let result = try Self.standardize(e, try Self.ingest(e, Self.lvm()))
        #expect(try harmonics(e, result) == [1, 3])
        let resolved = try P.resolve(e, try #require(result.datasetIDs.first))
        let field = try resolved.requireUniqueColumn(SemanticColumnQuery(quantity: .externalMagneticField, role: .sweepAxis))
        #expect(abs(field.values[0] - (-1.0)) < 1e-12)   // -10000 Oe = -1 T
    }

    @Test("No typed current is needed: it comes from the file")
    func noTypedCurrent() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let result = try Self.standardize(e, try Self.ingest(e, Self.lvm(), withCurrent: false))
        let resolved = try P.resolve(e, try #require(result.datasetIDs.first))
        _ = try resolved.requireUniqueColumn(SemanticColumnQuery(quantity: .current, role: .excitation))
    }

    @Test("A first column that is not Field, or 21 columns, match nothing and stay a Source")
    func contextAndLayout() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        #expect(code(try Self.standardize(e, try Self.ingest(e, Self.lvm(firstColumn: "I"), name: "iv.lvm"))) == "mapping_missing")
        #expect(code(try Self.standardize(e, try Self.ingest(e, Self.lvm(width: 21), name: "wide.lvm"))) != nil)
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") == 0)
    }

    @Test("A recorded 1ω-only decision is obeyed, and automatic selection never picks that profile by itself")
    func oneOmegaOnly() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let bound = try Self.ingest(e, Self.lvm(), name: "a_3w.lvm", disposition: .profile("threeomega_zurich_lvm_1omega_only"))
        #expect(try harmonics(e, try Self.standardize(e, bound)) == [1])
        // The same bytes without a decision are read by the normal profile, never by the explicit-only one.
        let plain = try Self.ingest(e, Self.lvm(), name: "b_3w.lvm")
        #expect(try harmonics(e, try Self.standardize(e, plain)) == [1, 3])
    }

    @Test("A recorded decision cannot be overridden by a manual choice, and the offered profiles follow it")
    func decisionBindsEveryEntry() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let bound = try Self.ingest(e, Self.lvm(), name: "a_3w.lvm", disposition: .profile("threeomega_zurich_lvm_1omega_only"))
        #expect(code(try Self.standardize(e, bound, profile: "threeomega_zurich_lvm")) == "mapping_incompatible")
        let offered = try e.service.applicableMappingProfiles(sourceID: bound, adapter: ZurichLVMStandardizationAdapter(), rootURL: e.root)
        #expect(offered.map(\.id) == ["threeomega_zurich_lvm_1omega_only"])
        let free = try Self.ingest(e, Self.lvm(), name: "c_3w.lvm")
        let all = try e.service.applicableMappingProfiles(sourceID: free, adapter: ZurichLVMStandardizationAdapter(), rootURL: e.root)
        #expect(Set(all.map(\.id)) == [
            "threeomega_zurich_lvm",
            "threeomega_zurich_lvm_1omega_only",
            "threeomega_zurich_lvm_3omega_only",
            "threeomega_zurich_lvm_2nd_only_3omega",
            "threeomega_zurich_lvm_2omega_only"
        ])
    }

    @Test("A source decided not to be standardized stays stored, whatever is asked, and an unreadable decision is not 'no decision'")
    func declined() throws {
        let e = try Self.env(); defer { P.cleanup(e) }
        let declined = try Self.ingest(e, Self.lvm(), name: "noise_3w.lvm", disposition: .declined)
        #expect(code(try Self.standardize(e, declined)) == "standardization_declined")
        #expect(code(try Self.standardize(e, declined, profile: "threeomega_zurich_lvm")) == "standardization_declined")
        #expect(try e.service.applicableMappingProfiles(sourceID: declined, adapter: ZurichLVMStandardizationAdapter(), rootURL: e.root).isEmpty)
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") == 0)
        #expect(StandardizationDisposition(interpretation: [StandardizationDisposition.interpretationKey: "garbled"]) == .declined)
        #expect(StandardizationDisposition(interpretation: [:]) == nil)
    }
}
