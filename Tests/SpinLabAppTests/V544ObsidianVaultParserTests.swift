import Foundation
import Testing
@testable import SpinLabApp

/// Phase 4: ObsidianVaultParser fixture coverage, built from real frontmatter
/// variation observed in the live vault audit — substrate lists, scalar
/// substrate, key aliases, missing date and unresolved batch identity, none of
/// which should ever be silently guessed.
@Suite("V5.4.4 ObsidianVaultParser")
struct V544ObsidianVaultParserTests {
    private func withVaultFixture<T>(_ files: [String: String], _ body: (URL) throws -> T) throws -> T {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SL-obsidian-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for (relativePath, contents) in files {
            let url = root.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
        return try body(root)
    }

    @Test("1. note with multiple substrates yields one Batch record and keeps every substrate as written")
    func noteWithMultipleSubstrates() throws {
        try withVaultFixture([
            "pn114.md": """
            ---
            date: 2026-08-10
            lab: E3-L4
            material: SRO
            substrate:
              - STO 111
              - STO 110
            temperature: 750 C
            energy: 100 mJ
            pressure: 80 mT
            sample height: 83 mm
            pulse: 500/600
            ---
            """
        ]) { root in
            let index = ObsidianVaultParser.parseVault(at: root)
            #expect(index.batches.count == 1)
            #expect(index.batches.first?.batchId == "PN114")
            #expect(index.notes.first?.substrateEntries.map(\.raw) == ["STO 111", "STO 110"])
        }
    }

    @Test("5. key aliases: Core/core, 'sample height', temperature/pressure/energy/pulse all normalize")
    func keyAliasesNormalize() throws {
        try withVaultFixture([
            "lno17.md": """
            ---
            date: 2026-08-18
            lab: E3-L4
            material: LNO
            substrate:
              - STO 001
            temperature: 750 C
            energy: 95 mJ
            pressure: 120 mT
            sample height: 83 mm
            pulse: 1000/3000
            ---
            """
        ]) { root in
            let index = ObsidianVaultParser.parseVault(at: root)
            let batch = try #require(index.batches.first)
            #expect(batch.growthClaims[.growthTemperature]?.first?.value == "750 C")
            #expect(batch.growthClaims[.oxygenPressure]?.first?.value == "120 mT")
            #expect(batch.growthClaims[.laserEnergy]?.first?.value == "95 mJ")
            #expect(batch.growthClaims[.pulseCount]?.first?.value == "1000/3000")
            #expect(batch.growthClaims[.targetSubstrateDistance]?.first?.value == "83 mm")
            #expect(batch.growthClaims[.growthDate]?.first?.value == "2026-08-18")
        }
    }

    @Test("6. missing date is preserved with a diagnostic, never guessed")
    func missingDateProducesDiagnostic() throws {
        try withVaultFixture([
            "nno1.md": """
            ---
            lab: E3-L4
            material: NNO
            substrate:
              - STO 001
            temperature: 750 C
            ---
            """
        ]) { root in
            let index = ObsidianVaultParser.parseVault(at: root)
            #expect(index.batches.first?.growthClaims[.growthDate] == nil)
            #expect(index.diagnostics.contains { $0.kind == .missingGrowthDate })
        }
    }

    @Test("7. note with an empty substrate field yields no substrate entry, never a guessed one")
    func emptySubstrateIsNotGuessed() throws {
        try withVaultFixture([
            "nco9.md": """
            ---
            date: 2026-08-02
            lab: E3-L4
            material: NCO
            substrate:
            temperature: 400 C
            test_3w: invalid
            ---
            """
        ]) { root in
            let index = ObsidianVaultParser.parseVault(at: root)
            #expect(index.batches.first?.batchId == "NCO9")
            #expect(index.notes.first?.substrateEntries.isEmpty == true)
        }
    }

    @Test("note with no frontmatter block at all is skipped, not treated as a record")
    func noFrontmatterIsSkipped() throws {
        try withVaultFixture([
            "RT.md": "- [ ] LNO3\n- [ ] LNO4\n"
        ]) { root in
            let index = ObsidianVaultParser.parseVault(at: root)
            #expect(index.notes.isEmpty)
            #expect(index.batches.isEmpty)
        }
    }

    @Test("note with no batch-shaped filename token is unresolved at the batch level")
    func unresolvedBatchIdentity() throws {
        try withVaultFixture([
            "untitled.md": """
            ---
            date: 2026-08-01
            material: SRO
            substrate:
              - STO 001
            ---
            """
        ]) { root in
            let index = ObsidianVaultParser.parseVault(at: root)
            #expect(index.batches.isEmpty)
            #expect(index.diagnostics.contains { $0.kind == .unresolvedBatchIdentity })
        }
    }

    @Test("test-status and free-text observation keys never become growth claims or raw fields")
    func statusAndObservationKeysAreNotGrowthEvidence() throws {
        try withVaultFixture([
            "nno7.md": """
            ---
            date: 2026-08-01
            material: NNO
            substrate: STO 001
            core: 开始摸nno
            note: 长着长着分子泵不对劲了
            test_3w: planned
            ---
            """
        ]) { root in
            let index = ObsidianVaultParser.parseVault(at: root)
            let note = try #require(index.notes.first)
            #expect(note.rawFields.map(\.provenance.rawKey) == ["material"])
            #expect(note.substrateEntries.map(\.raw) == ["STO 001"])
            #expect(Set(note.growthClaims.keys) == [.growthDate])
        }
    }
}
