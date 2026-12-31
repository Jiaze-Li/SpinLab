import Foundation
import Testing
@testable import SpinLabApp

/// Creating samples uses fixed rules here, so the rules another suite loads cannot change the result.
@Suite("Unified Sample creation, legacy backfill and authority guard (PR 220)")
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
        #expect(NativeSampleCreationService.makeSampleUID().hasPrefix("smp_"))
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

    // MARK: AC-4 / AC-5 backfill

    @Test("Backfill: dry run writes nothing; real run issues smp_ in place, records the old key and is idempotent")
    func backfillHappyPathAndIdempotence() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(); try store.initializeLegacyFixture(at: root)
        try legacyDrawer(store, root: root, id: "LEG_01")
        try legacyDrawer(store, root: root, id: "LEG_02")
        let measurement = store.sampleDirectoryURL(root, batchID: "OLD", sampleKey: "LEG_01").appending(path: "measurements/data.dat")
        try FileManager.default.createDirectory(at: measurement.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "1 2 3".write(to: measurement, atomically: true, encoding: .utf8)
        _ = try store.syncIndexFromFilesystem(rootURL: root)

        let before = try snapshot(root)
        let dry = try LegacySampleBackfillService().run(libraryStore: store, rootURL: root, dryRun: true)
        #expect(dry.pending.count == 2 && dry.issued == 0)
        #expect(try snapshot(root) == before, "dry run must leave the disk untouched")

        var rebuilds = 0
        var service = LegacySampleBackfillService()
        service.hooks.onIndexRebuild = { rebuilds += 1 }
        let report = try service.run(libraryStore: store, rootURL: root, dryRun: false)
        #expect(report.succeeded && report.issued == 2 && rebuilds == 1 && report.indexRebuilds == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "_smp_backfill_backups").path).count == 1, "one backup folder")
        let index = try store.readOnlyCompleteIndex(rootURL: root)
        #expect(Set(index.samples.map(\.id)) == ["LEG_01", "LEG_02"], "ids and folders do not change")
        for s in index.samples {
            #expect(SampleIdentityRule.isValidUID(s.sampleUID ?? ""))
            #expect(s.legacySampleKey == s.id)
        }
        #expect(try String(contentsOf: measurement, encoding: .utf8) == "1 2 3")

        let uids = Set(index.samples.compactMap(\.sampleUID))
        let again = try service.run(libraryStore: store, rootURL: root, dryRun: false)
        #expect(again.issued == 0 && again.skippedAlreadyIssued == 2)
        #expect(Set(try store.readOnlyCompleteIndex(rootURL: root).samples.compactMap(\.sampleUID)) == uids)
    }

    @Test("Backfill: a failed backup aborts before any sample is written")
    func backfillBackupFailureWritesNothing() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(); try store.initializeLegacyFixture(at: root)
        try legacyDrawer(store, root: root, id: "LEG_01")
        _ = try store.syncIndexFromFilesystem(rootURL: root)
        let before = try snapshot(root)
        var service = LegacySampleBackfillService()
        struct Boom: Error {}
        service.hooks.beforeBackup = { throw Boom() }
        #expect(throws: LegacySampleBackfillService.BackfillError.self) {
            try service.run(libraryStore: store, rootURL: root, dryRun: false)
        }
        #expect(try snapshot(root) == before)
    }

    @Test("Backfill: one failed sample write keeps that file intact, issues no ghost UID and the run reports failure")
    func backfillSingleWriteFailure() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(); try store.initializeLegacyFixture(at: root)
        try legacyDrawer(store, root: root, id: "LEG_01")
        try legacyDrawer(store, root: root, id: "LEG_02")
        _ = try store.syncIndexFromFilesystem(rootURL: root)
        let failingFile = store.sampleDirectoryURL(root, batchID: "OLD", sampleKey: "LEG_02").appending(path: "sample.json")
        let original = try Data(contentsOf: failingFile)

        var service = LegacySampleBackfillService()
        struct WriteBoom: Error {}
        service.hooks.beforeSampleWrite = { if $0.id == "LEG_02" { throw WriteBoom() } }
        var rebuilds = 0
        service.hooks.onIndexRebuild = { rebuilds += 1 }
        let report = try service.run(libraryStore: store, rootURL: root, dryRun: false)

        #expect(!report.succeeded && report.issued == 1 && report.failures.count == 1)
        #expect(report.missingAfterwards == ["LEG_02"], "completeness check must flag the sample without an ID")
        #expect(rebuilds == 1)
        #expect(try Data(contentsOf: failingFile) == original)
        let index = try store.readOnlyCompleteIndex(rootURL: root)
        #expect(index.samples.first { $0.id == "LEG_02" }?.sampleUID == nil)
        #expect(SampleIdentityRule.isValidUID(index.samples.first { $0.id == "LEG_01" }?.sampleUID ?? ""))
    }

    @Test("Backfill is exclusive: a second run while one is in progress changes nothing, and the lock is released afterwards")
    func backfillIsExclusive() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(); try store.initializeLegacyFixture(at: root)
        try legacyDrawer(store, root: root, id: "LEG_01")
        _ = try store.syncIndexFromFilesystem(rootURL: root)
        let file = store.sampleDirectoryURL(root, batchID: "OLD", sampleKey: "LEG_01").appending(path: "sample.json")
        let original = try Data(contentsOf: file)

        var inner: Error?
        var service = LegacySampleBackfillService()
        // While the first run is in progress (before its first sample write), start a second real run.
        service.hooks.beforeSampleWrite = { _ in
            do { _ = try LegacySampleBackfillService().run(libraryStore: store, rootURL: root, dryRun: false) } catch { inner = error }
        }
        // The nested run must be refused; the outer run proceeds normally.
        _ = try service.run(libraryStore: store, rootURL: root, dryRun: false)
        #expect((inner as? LegacySampleBackfillService.BackfillError) == .alreadyRunning)
        #expect(try Data(contentsOf: file) != original, "the first run still issued its ID")

        // Lock released: a later run is allowed (nothing pending, so it is a no-op that succeeds).
        let again = try LegacySampleBackfillService().run(libraryStore: store, rootURL: root, dryRun: false)
        #expect(again.succeeded && again.issued == 0)
    }

    @Test("Backfill never overwrites a UID another run issued after the plan was read")
    func backfillKeepsConcurrentlyIssuedUID() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(); try store.initializeLegacyFixture(at: root)
        try legacyDrawer(store, root: root, id: "LEG_01")
        _ = try store.syncIndexFromFilesystem(rootURL: root)
        let file = store.sampleDirectoryURL(root, batchID: "OLD", sampleKey: "LEG_01").appending(path: "sample.json")
        let rival = "smp_aaaa-bbbb"
        var service = LegacySampleBackfillService()
        service.hooks.beforeSampleWrite = { _ in
            var other = try #require(store.decodeSample(from: file))
            other.sampleUID = rival
            try store.writeSampleChecked(other, to: file.deletingLastPathComponent())
        }
        let report = try service.run(libraryStore: store, rootURL: root, dryRun: false)
        #expect(report.issued == 0 && report.succeeded)
        #expect(try store.readOnlyCompleteIndex(rootURL: root).samples.first?.sampleUID == rival)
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
