import Foundation
import SpinLabCore
import Testing
@testable import SpinLabApp

/// Fault injection on `batch.json`: undoing a failed creation never undoes what someone else saved meanwhile,
/// and a Batch file that cannot be read is never overwritten.
@Suite("Batch record: failed creations and damaged files", .serialized, .isolatedWriteLease)
struct BatchRecordFaultTests {
    /// Runs `action` once, right before the file operation that first satisfies `when`: a second writer
    /// arriving at exactly that moment, without threads or sleeps.
    private final class InterleavingFileManager: FileManager, @unchecked Sendable {
        var when: (String) -> Bool = { _ in false }
        var action: (() -> Void)?

        private func arrive(_ path: String) {
            guard let action, when(path) else { return }
            self.action = nil
            action()
        }

        override func fileExists(atPath path: String) -> Bool { arrive(path); return super.fileExists(atPath: path) }
        override func fileExists(atPath path: String, isDirectory: UnsafeMutablePointer<ObjCBool>?) -> Bool {
            arrive(path); return super.fileExists(atPath: path, isDirectory: isDirectory)
        }
    }

    private let sro: [GrowthRawField] = [
        GrowthRawField("material", "SRO"), GrowthRawField("growthTemperature", "700"), GrowthRawField("oxygenPressure", "100 mT"),
        GrowthRawField("growthPulseCount", "2000"), GrowthRawField("growthDate", "2026-11-30")
    ]
    private let service = NativeSampleCreationService(ruleProvider: FixedRules.bundled)

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-batch-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        LibraryWriteLease.shared.acquire(rootURL: root)
        try LibraryStore().initializeV2Library(at: root)
        return root
    }

    private func draft(_ batch: String, _ uid: String = SampleIdentityRule.makeRandomUID()) -> CreateNativeSampleDraft {
        CreateNativeSampleDraft(batchId: batch, substrateDescription: "STO(001)", sampleUID: uid)
    }

    private func create(_ batch: String, uid: String, in root: URL) throws {
        let outcome = service.createSample(draft: draft(batch, uid), rootURL: root, libraryStore: LibraryStore(), settings: .default)
        guard case .success = outcome else { throw NSError(domain: "seed: \(outcome)", code: 1) }
    }

    private func appendGrowth(_ operation: String, batch: String, sample: String, in root: URL) throws {
        _ = try LibraryStore().growth.commitGrowthAppend(
            GrowthAppendSubmission(operationID: operation, batchID: batch, growthTypeID: "pld", fields: sro, sampleUIDs: [sample],
                                   origin: .interactive, orderCheck: .acknowledged), rootURL: root)
    }

    private func lock(_ folder: URL) { try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path) }
    private func unlock(_ folder: URL) { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

    @Test("A Growth saved while New Sample + Growth fails is kept; the failed Growth and its Samples are gone")
    func otherGrowthSurvivesFailedCreation() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let seed = SampleIdentityRule.makeRandomUID(), mine = SampleIdentityRule.makeRandomUID()
        try create("PN1", uid: seed, in: root)
        let batchURL = root.appending(path: "records/batches/PN1"), index = LibraryStore().indexDirectoryURL(root)
        let files = InterleavingFileManager()
        // Once this creation's own Growth is on disk: another writer adds one, then the index cannot be written.
        files.when = { _ in ((try? LibraryStore().growth.loadGrowthRecord(batchID: "PN1", rootURL: root))?.growths.count ?? 0) == 1 }
        files.action = { try! appendGrowth("theirs", batch: "PN1", sample: seed, in: root); lock(index) }
        defer { unlock(index) }

        let outcome = service.createSamplesWithFirstGrowth(
            drafts: [draft("PN1", mine)], growth: FirstGrowthRequest(operationID: "mine", growthTypeID: "pld", fields: sro),
            rootURL: root, libraryStore: LibraryStore(fileManager: files), settings: .default)

        guard case .failure = outcome else { Issue.record("expected a failure: \(outcome)"); return }
        #expect(files.action == nil, "the second writer never ran")
        let kept = try LibraryStore().growth.loadGrowthRecord(batchID: "PN1", rootURL: root).growths.map(\.creation.id)
        #expect(kept == ["theirs"])
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "records/samples/\(mine)").path))
        #expect(FileManager.default.fileExists(atPath: batchURL.path))
    }

    @Test("A Growth saved between a creation's Batch write and its failure is kept")
    func otherGrowthSurvivesFailedSampleWrite() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let seed = SampleIdentityRule.makeRandomUID(), mine = SampleIdentityRule.makeRandomUID()
        try create("PN2", uid: seed, in: root)
        let batchJSON = root.appending(path: "records/batches/PN2/batch.json")
        let before = try Data(contentsOf: batchJSON)
        let folder = root.appending(path: "records/samples/\(mine)")
        // The Sample's folder exists but cannot be written, so the creation fails after its Batch write.
        let breaking = InterleavingFileManager()
        breaking.when = { $0 == folder.appending(path: "sample.json").path && FileManager.default.fileExists(atPath: folder.path) }
        breaking.action = {
            lock(folder)
            breaking.when = { $0 == folder.path }
            breaking.action = { try! appendGrowth("theirs", batch: "PN2", sample: seed, in: root); unlock(folder) }
        }

        let outcome = service.createSample(draft: draft("PN2", mine), rootURL: root, libraryStore: LibraryStore(fileManager: breaking), settings: .default)

        guard case .failure = outcome else { Issue.record("expected a failure: \(outcome)"); return }
        #expect(breaking.action == nil, "the second writer never ran")
        #expect(try LibraryStore().growth.loadGrowthRecord(batchID: "PN2", rootURL: root).growths.map(\.creation.id) == ["theirs"])
        #expect(try Data(contentsOf: batchJSON) != before)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("A new Batch another writer already uses is not removed when the creation that made it fails")
    func newBatchInUseIsKept() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let mine = SampleIdentityRule.makeRandomUID(), theirs = SampleIdentityRule.makeRandomUID()
        let index = LibraryStore().indexDirectoryURL(root)
        let files = InterleavingFileManager()
        files.when = { _ in ((try? LibraryStore().growth.loadGrowthRecord(batchID: "PN3", rootURL: root))?.growths.count ?? 0) == 1 }
        files.action = {
            try! create("PN3", uid: theirs, in: root)
            try! appendGrowth("theirs", batch: "PN3", sample: theirs, in: root)
            lock(index)
        }
        defer { unlock(index) }

        let outcome = service.createSamplesWithFirstGrowth(
            drafts: [draft("PN3", mine)], growth: FirstGrowthRequest(operationID: "mine", growthTypeID: "pld", fields: sro),
            rootURL: root, libraryStore: LibraryStore(fileManager: files), settings: .default)

        guard case .failure = outcome else { Issue.record("expected a failure: \(outcome)"); return }
        #expect(files.action == nil, "the second writer never ran")
        #expect(try LibraryStore().growth.loadGrowthRecord(batchID: "PN3", rootURL: root).growths.map(\.creation.id) == ["theirs"])
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "records/samples/\(theirs)/sample.json").path))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "records/samples/\(mine)").path))
    }

    @Test("A creation that fails alone leaves the Batch exactly as it was", arguments: [true, false])
    func failedCreationRestoresBatch(existed: Bool) throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let batchURL = root.appending(path: "records/batches/PN4"), index = LibraryStore().indexDirectoryURL(root)
        if existed { try create("PN4", uid: SampleIdentityRule.makeRandomUID(), in: root) }
        let before = try? Data(contentsOf: batchURL.appending(path: "batch.json"))
        let files = InterleavingFileManager()
        files.when = { _ in ((try? LibraryStore().growth.loadGrowthRecord(batchID: "PN4", rootURL: root))?.growths.count ?? 0) == 1 }
        files.action = { lock(index) }
        defer { unlock(index) }
        let outcome = service.createSamplesWithFirstGrowth(
            drafts: [draft("PN4")], growth: FirstGrowthRequest(operationID: "mine", growthTypeID: "pld", fields: sro),
            rootURL: root, libraryStore: LibraryStore(fileManager: files), settings: .default)
        guard case .failure = outcome else { Issue.record("expected a failure: \(outcome)"); return }
        #expect((try? Data(contentsOf: batchURL.appending(path: "batch.json"))) == before)
        #expect(FileManager.default.fileExists(atPath: batchURL.path) == existed)
    }

    @Test("Adding a Sample from an old copy of its Batch does not put the old values back")
    func addingSampleKeepsNewerBatchValues() throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let first = SampleIdentityRule.makeRandomUID(), store = LibraryStore()
        try create("PN6", uid: first, in: root)
        let batchURL = root.appending(path: "records/batches/PN6")
        let old = try store.batchRecords.read(in: batchURL)
        try store.batchRecords.save(in: batchURL) { existing in
            var batch = try #require(existing)
            batch.metadata["note"] = "newer"
            return batch
        }
        var second = try store.sampleRecords.read(in: root.appending(path: "records/samples/\(first)"))
        second.id = SampleIdentityRule.makeRandomUID(); second.sampleUID = second.id
        try store.createDrawer(for: second, batch: old, rootURL: root)
        #expect(try store.batchRecords.read(in: batchURL).metadata["note"] == "newer")
    }

    @Test("A Batch file that cannot be read is never overwritten", arguments: ["truncated", "empty", "no permission"])
    func damagedBatchIsKept(fault: String) throws {
        let root = try makeRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore()
        let batch = LibraryBatch(id: "PN5", displayName: "PN5", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:],
                                 sampleKeys: [], updatedAt: Date(timeIntervalSince1970: 1_700_000_000), origin: "registry")
        func sample(_ uid: String) -> LibrarySample {
            LibrarySample(id: uid, displayName: uid, batchId: "PN5", substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: [],
                          substrateTags: [], metadata: [:], numericTags: [:], numericDisplay: [:], updatedAt: Date(), sampleUID: uid, origin: "registry")
        }
        try store.createDrawer(for: sample(SampleIdentityRule.makeRandomUID()), batch: batch, rootURL: root)
        let url = store.resolvedBatchDirectoryURL(root, batchID: "PN5").appending(path: "batch.json")
        let good = try Data(contentsOf: url)
        switch fault {
        case "truncated": try good.prefix(good.count / 2).write(to: url)
        case "empty": try Data().write(to: url)
        default: try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        }
        func inode() throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int }
        let before = try inode()
        #expect(throws: (any Error).self) {
            _ = try LibraryStore().batchRecords.save(in: url.deletingLastPathComponent()) { _ in batch }
        }
        #expect(throws: (any Error).self) {
            try LibraryStore().createDrawer(for: sample(SampleIdentityRule.makeRandomUID()), batch: batch, rootURL: root)
        }
        #expect(try inode() == before, "the damaged Batch file was replaced")
    }
}
