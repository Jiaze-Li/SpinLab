import Foundation
import Testing
@testable import SpinLabApp

/// Creating samples uses fixed rules here, so the rules another suite loads cannot change the result.
@Suite("Unified Sample creation and authority guard (PR 220)")
struct UnifiedSampleCreationTests {
    // MARK: helpers

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-unified-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func snapshot(_ root: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        while let url = e?.nextObject() as? URL {
            if (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true { continue }
            if url.lastPathComponent == "_smp_backfill.lock" { continue } // empty housekeeping file, holds no library data
            out[String(url.path.dropFirst(root.path.count))] = try Data(contentsOf: url)
        }
        return out
    }

    private func registrySample(cue: String, batchId: String = "B1", orientation: String = "001", note: String = "") -> LibrarySample {
        LibrarySample(
            id: cue, displayName: "\(batchId) - STO(\(orientation))", batchId: batchId,
            substrateRaw: "STO(\(orientation))", substrateDisplay: "STO(\(orientation))", substrateTokens: ["STO", orientation], substrateTags: ["STO"],
            metadata: note.isEmpty ? [:] : ["Note": note], orderedMetadata: [], numericTags: [:], numericDisplay: [:],
            sourceSheetName: "Sheet1", sourceRowNumber: 2, updatedAt: Date(),
            legacySampleKey: cue, origin: "registry"
        )
    }

    private func legacyDrawer(_ store: LibraryStore, root: URL, id: String, batchId: String = "OLD") throws {
        let sample = LibrarySample(
            id: id, displayName: id, batchId: batchId, substrateRaw: "", substrateDisplay: "", substrateTokens: [],
            substrateTags: [], metadata: [:], orderedMetadata: [], numericTags: [:], numericDisplay: [:],
            sourceSheetName: "Hist", sourceRowNumber: 3, updatedAt: Date()
        )
        let batch = LibraryBatch(id: batchId, displayName: batchId, sheetName: "Hist", metadata: [:], numericTags: [:],
                                 numericDisplay: [:], sampleKeys: [id], updatedAt: Date())
        // Batch may already hold other keys.
        let existing = store.decodeBatch(from: store.resolvedBatchDirectoryURL(root, batchID: batchId).appending(path: "batch.json"))
        var merged = batch
        if let existing { merged.sampleKeys = Array(Set(existing.sampleKeys + [id])).sorted() }
        try store.createDrawer(for: sample, batch: merged, rootURL: root)
    }

    // MARK: AC-1 one rule

    @Test("Identity rule validates, derives phone UIDs deterministically")
    func identityRule() {
        let random = SampleIdentityRule.makeRandomUID()
        #expect(SampleIdentityRule.isValidUID(random))
        #expect(!SampleIdentityRule.isValidUID("smp_"))
        #expect(!SampleIdentityRule.isValidUID("smp_XYZ"))
        #expect(!SampleIdentityRule.isValidUID("LEGACY_01"))
        #expect(!SampleIdentityRule.isValidUID("smp_٣abc"), "Arabic-Indic digit is not ASCII hex")
        #expect(!SampleIdentityRule.isValidUID("smp_abc²"), "superscript digit is not ASCII hex")
        #expect(!SampleIdentityRule.isValidUID("smp_abc½"), "fraction is not ASCII hex")
        #expect(SampleIdentityRule.isValidUID("smp_0a1b-2c"))
        #expect(SampleIdentityRule.uid(forSubmissionId: "ABC-123", index: 0) == "smp_abc-123")
        #expect(SampleIdentityRule.uid(forSubmissionId: "ABC-123", index: 1) == "smp_abc-123-2")
        #expect(SampleIdentityRule.uid(forSubmissionId: "ABC-123", index: 2) == "smp_abc-123-3")
        #expect(PhoneSamplePickup.sampleUID(forSubmission: "ABC-123") == "smp_abc-123")
        #expect(NewSampleFields.sampleUID(base: "smp_abc-123", index: 1) == "smp_abc-123-2")
        #expect(random.hasPrefix("smp_"))
    }

    @Test("Hand-made and phone-style creation both go through createSample and get a valid smp_ UID")
    func bothPathsOneEntry() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(); store.ensureRoot(at: root)
        let settings = LibrarySettings.default
        let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)

        // desktop
        guard case let .success(desktop, _, _) = service.createSample(
            draft: CreateNativeSampleDraft(batchId: "B1", substrateDescription: "STO(001)"),
            rootURL: root, libraryStore: store, settings: settings) else { Issue.record("desktop"); return }
        // phone: deterministic UID, repeated pull is idempotent
        var phoneDraft = CreateNativeSampleDraft(batchId: "B1", substrateDescription: "LAO(001)")
        phoneDraft.sampleUID = PhoneSamplePickup.sampleUID(forSubmission: UUID().uuidString)
        guard case let .success(phone, _, _) = service.createSample(draft: phoneDraft, rootURL: root, libraryStore: store, settings: settings),
              case let .success(phoneAgain, _, again) = service.createSample(draft: phoneDraft, rootURL: root, libraryStore: store, settings: settings)
        else { Issue.record("phone"); return }
        #expect(phone.id == phoneAgain.id)
        #expect(again.samples.filter { $0.id == phone.id }.count == 1)
        let index = try store.readOnlyCompleteIndex(rootURL: root)

        for s in [desktop, phone] {
            #expect(SampleIdentityRule.isValidUID(s.sampleUID ?? ""))
            #expect(s.id == s.sampleUID)
        }
        #expect(desktop.origin == "native" && phone.origin == "native")
        #expect(Set(index.samples.map(\.id)).count == 2)
    }

    // MARK: AC-6 UI

    @Test("Library detail shows the permanent UID, never the old Sample Key")
    func detailShowsUID() {
        var sample = registrySample(cue: "OLD||KEY")
        sample.sampleUID = "smp_0000-1111"
        let sections = LibraryViewComputationService().makeDetailSections(for: sample)
        let labels = sections.allFields.map(\.label)
        #expect(!labels.contains("Sample Key"))
        #expect(sections.allFields.first { $0.label == "Sample UID" }?.value == "smp_0000-1111")
        #expect(!sections.allFields.contains { $0.value == "OLD||KEY" })
        sample.sampleUID = nil
        #expect(LibraryViewComputationService().makeDetailSections(for: sample).allFields
            .first { $0.label == "Sample UID" }?.value == "Not issued yet")
    }

    // MARK: AC-8 authority guard

    @Test("No code outside the creation service creates sample drawers or spells the smp_ rule")
    func creationAuthorityGuard() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/SpinLabApp", directoryHint: .isDirectory)
        var drawerOffenders: [String] = []
        var ruleOffenders: [String] = []
        for url in try requiredSwiftFiles(under: sources) {
            let name = url.lastPathComponent
            let text = try String(contentsOf: url, encoding: .utf8)
            let code = text.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            if code.contains(".createDrawer(for:"), !["NativeSampleCreationService.swift"].contains(name) {
                drawerOffenders.append(name)
            }
            if code.contains("\"smp_"), name != "SampleIdentityRule.swift" { ruleOffenders.append(name) }
        }
        #expect(drawerOffenders.isEmpty, "createDrawer outside the creation service: \(drawerOffenders)")
        #expect(ruleOffenders.isEmpty, "smp_ spelled outside SampleIdentityRule: \(ruleOffenders)")
    }
}
