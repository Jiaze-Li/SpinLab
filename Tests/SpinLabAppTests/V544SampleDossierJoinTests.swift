import Foundation
import Testing
@testable import SpinLabApp

/// Phase 4: SampleDossierBuilder join-rule coverage. `SampleDossierIndex` is a
/// pure, read-only join of `LibraryIndex` + `ObsidianVaultIndex` — batch join
/// is exact `batchId` equality, and no rule (Library-wins/Obsidian-wins) is ever
/// applied globally (see Phase 4 spec §13–§15).
@Suite("V5.4.4 SampleDossierBuilder join rules")
struct V544SampleDossierJoinTests {
    private func makeBatch(id: String, metadata: [String: String] = [:], numericDisplay: [String: String] = [:]) -> LibraryBatch {
        LibraryBatch(
            id: id,
            displayName: id,
            sheetName: "Sheet1",
            metadata: metadata,
            numericTags: [:],
            numericDisplay: numericDisplay,
            sampleKeys: [],
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    private func emptyLibrary(batches: [LibraryBatch] = []) -> LibraryIndex {
        LibraryIndex(
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0),
            registryInternalPath: nil,
            registrySourcePath: nil,
            batches: batches,
            samples: []
        )
    }

    private func emptyObsidian(
        batches: [ObsidianVaultIndex.BatchRecord] = [],
        notes: [ObsidianNoteRecord] = []
    ) -> ObsidianVaultIndex {
        ObsidianVaultIndex(
            batches: batches,
            diagnostics: [],
            notes: notes
        )
    }

    private func claim(_ value: String, notePath: String = "note.md", rawKey: String = "field") -> ObsidianFieldClaim {
        ObsidianFieldClaim(value: value, provenance: ObsidianProvenance(notePath: notePath, rawKey: rawKey, rawValue: value))
    }

    @Test("8. Library-only Batch has no Obsidian counterpart")
    func libraryOnlyBatch() {
        let library = emptyLibrary(batches: [makeBatch(id: "PN200")])
        let dossier = SampleDossierBuilder.build(library: library, obsidian: emptyObsidian())
        let batch = dossier.batches.first { $0.batchId == "PN200" }
        #expect(batch != nil)
        #expect(batch?.growthFields.isEmpty == true)
    }

    @Test("9. Obsidian-only Batch has no Library counterpart")
    func obsidianOnlyBatch() {
        let obsidianBatch = ObsidianVaultIndex.BatchRecord(
            batchId: "PN201",
            growthClaims: [.growthTemperature: [claim("700 C")]]
        )
        let dossier = SampleDossierBuilder.build(library: emptyLibrary(), obsidian: emptyObsidian(batches: [obsidianBatch]))
        let batch = dossier.batches.first { $0.batchId == "PN201" }
        #expect(batch?.growthFields[.growthTemperature] == .obsidianOnly("700 C"))
    }

    @Test("10. matching Batch joins by exact batchId equality")
    func matchingBatch() {
        let library = emptyLibrary(batches: [makeBatch(id: "PN202", numericDisplay: ["温度": "700"])])
        let obsidianBatch = ObsidianVaultIndex.BatchRecord(
            batchId: "PN202",
            growthClaims: [.growthTemperature: [claim("700 C")]]
        )
        let dossier = SampleDossierBuilder.build(library: library, obsidian: emptyObsidian(batches: [obsidianBatch]))
        #expect(dossier.batches.count == 1)
        #expect(dossier.batches[0].growthFields[.growthTemperature] == .agreement("700 C"))
    }

    @Test("12. agreement field: both sides carry the same normalized growth value")
    func agreementField() {
        let library = emptyLibrary(batches: [makeBatch(id: "PN204", numericDisplay: ["温度": "700"])])
        let obsidianBatch = ObsidianVaultIndex.BatchRecord(
            batchId: "PN204",
            growthClaims: [.growthTemperature: [claim("700 C")]]
        )
        let dossier = SampleDossierBuilder.build(library: library, obsidian: emptyObsidian(batches: [obsidianBatch]))
        #expect(dossier.batches.first?.growthFields[.growthTemperature] == .agreement("700 C"))
    }

    @Test("13. conflict field: both sides carry different growth values, surfaced not silently overwritten")
    func conflictField() {
        let library = emptyLibrary(batches: [makeBatch(id: "PN205", numericDisplay: ["温度": "700"])])
        let obsidianBatch = ObsidianVaultIndex.BatchRecord(
            batchId: "PN205",
            growthClaims: [.growthTemperature: [claim("720 C")]]
        )
        let dossier = SampleDossierBuilder.build(library: library, obsidian: emptyObsidian(batches: [obsidianBatch]))
        #expect(dossier.batches.first?.growthFields[.growthTemperature] == .conflict(library: "700", obsidian: "720 C"))
    }

    @Test("14. duplicate Obsidian notes agreeing on the same batch reconcile to one value")
    func duplicateNotesAgreeing() {
        let obsidianBatch = ObsidianVaultIndex.BatchRecord(
            batchId: "PN206",
            growthClaims: [.growthTemperature: [claim("700 C", notePath: "a.md"), claim("700", notePath: "b.md")]]
        )
        let dossier = SampleDossierBuilder.build(library: emptyLibrary(), obsidian: emptyObsidian(batches: [obsidianBatch]))
        #expect(dossier.batches.first?.growthFields[.growthTemperature] == .obsidianOnly("700 C"))
    }

    @Test("15. duplicate Obsidian notes conflicting on the same batch surface an explicit internal conflict, not first-wins")
    func duplicateNotesConflicting() {
        let obsidianBatch = ObsidianVaultIndex.BatchRecord(
            batchId: "PN207",
            growthClaims: [.growthTemperature: [claim("700 C", notePath: "a.md"), claim("720 C", notePath: "b.md")]]
        )
        let dossier = SampleDossierBuilder.build(library: emptyLibrary(), obsidian: emptyObsidian(batches: [obsidianBatch]))
        guard case .obsidianInternalConflict(let claims, let libraryValue) = dossier.batches.first?.growthFields[.growthTemperature] else {
            Issue.record("expected obsidianInternalConflict, got \(String(describing: dossier.batches.first?.growthFields[.growthTemperature]))")
            return
        }
        #expect(libraryValue == nil)
        #expect(Set(claims.map(\.value)) == Set(["700 C", "720 C"]))
        #expect(Set(claims.map(\.provenance.notePath)) == Set(["a.md", "b.md"]))
    }

    @Test("15b. Obsidian-internal conflict still carries the Library value alongside, not forced into .conflict/.agreement")
    func duplicateNotesConflictingWithLibraryValue() {
        let library = emptyLibrary(batches: [makeBatch(id: "PN208", numericDisplay: ["温度": "700"])])
        let obsidianBatch = ObsidianVaultIndex.BatchRecord(
            batchId: "PN208",
            growthClaims: [.growthTemperature: [claim("700 C", notePath: "a.md"), claim("720 C", notePath: "b.md")]]
        )
        let dossier = SampleDossierBuilder.build(library: library, obsidian: emptyObsidian(batches: [obsidianBatch]))
        guard case .obsidianInternalConflict(let claims, let libraryValue) = dossier.batches.first?.growthFields[.growthTemperature] else {
            Issue.record("expected obsidianInternalConflict")
            return
        }
        #expect(libraryValue == "700")
        #expect(claims.count == 2)
    }

    @Test("field-specific normalization: dates differing only past the year-month-day must not agree")
    func dateMismatchIsNotAgreement() {
        let library = emptyLibrary(batches: [makeBatch(id: "PN400", metadata: ["日期": "2026-08-10"])])
        let obsidianBatch = ObsidianVaultIndex.BatchRecord(
            batchId: "PN400",
            growthClaims: [.growthDate: [claim("2026-08-20")]]
        )
        let dossier = SampleDossierBuilder.build(library: library, obsidian: emptyObsidian(batches: [obsidianBatch]))
        #expect(dossier.batches.first?.growthFields[.growthDate] == .conflict(library: "2026-08-10", obsidian: "2026-08-20"))
    }

    @Test("field-specific normalization: pulse recipes differing past the first number must not agree")
    func pulseMismatchIsNotAgreement() {
        let library = emptyLibrary(batches: [makeBatch(id: "PN401", metadata: ["预打": "500/600"])])
        let obsidianBatch = ObsidianVaultIndex.BatchRecord(
            batchId: "PN401",
            growthClaims: [.pulseCount: [claim("500/3000")]]
        )
        let dossier = SampleDossierBuilder.build(library: library, obsidian: emptyObsidian(batches: [obsidianBatch]))
        #expect(dossier.batches.first?.growthFields[.pulseCount] == .conflict(library: "500/600", obsidian: "500/3000"))
    }

    @Test("field-specific normalization: numeric value agrees across unit spelling ('700 C' == '700 °C')")
    func numericFieldAgreesAcrossUnitSpelling() {
        let library = emptyLibrary(batches: [makeBatch(id: "PN402", numericDisplay: ["温度": "700 C"])])
        let obsidianBatch = ObsidianVaultIndex.BatchRecord(
            batchId: "PN402",
            growthClaims: [.growthTemperature: [claim("700 °C")]]
        )
        let dossier = SampleDossierBuilder.build(library: library, obsidian: emptyObsidian(batches: [obsidianBatch]))
        #expect(dossier.batches.first?.growthFields[.growthTemperature] == .agreement("700 °C"))
    }
}
