import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// Fault injection on `sample.json`, the one authority of a Sample: every write that reported success is on
/// disk, a record that cannot be read is never overwritten, and a writer changes only what it owns.
@Suite("Sample record: faults and concurrent writers", .serialized, .isolatedWriteLease)
struct SampleRecordFaultTests {
    private let uid = "smp_11111111111141118111111111111111"

    private func makeV2() throws -> (URL, LibraryStore, LibrarySample, URL) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-record-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        let marker = root.appending(path: "_spinlab", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
        try Data(#"{"version":2}"#.utf8).write(to: marker.appending(path: "layout_version.json"))
        for folder in ["records/batches", "records/samples"] {
            try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        LibraryWriteLease.shared.acquire(rootURL: root)
        let store = LibraryStore()
        store.ensureRoot(at: root)
        let sample = LibrarySample(
            id: "S1", displayName: "S1", batchId: "PN1", substrateRaw: "STO", substrateDisplay: "STO", substrateTokens: ["STO"],
            substrateTags: ["STO"], metadata: ["purpose": "Hall"], numericTags: [:], numericDisplay: [:],
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000), sampleUID: uid, origin: "native")
        let batch = LibraryBatch(id: "PN1", displayName: "PN1", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:],
                                 sampleKeys: [], updatedAt: Date(timeIntervalSince1970: 1_700_000_000), origin: "native")
        try store.createDrawer(for: sample, batch: batch, rootURL: root)
        return (root, store, sample, store.v2SampleDirectoryURL(root, sampleUID: uid).appending(path: "sample.json"))
    }

    private func onDisk(_ url: URL) throws -> LibrarySample {
        try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: Data(contentsOf: url))
    }

    @Test("Note, Result and device table written at the same time: nothing that reported success is lost")
    func concurrentWritersLoseNothing() async throws {
        let (root, store, sample, url) = try makeV2(); defer { try? FileManager.default.removeItem(at: root) }
        let rxx = try LibraryResultService(libraryStore: store).createDefinition(name: "Rxx", unit: "Ω", qualifier: "", rootURL: root)
        var lost: [String] = []
        for round in 1...200 {
            let previous = round == 1 ? nil : Double(round - 1)
            let table = try onDisk(url).deviceGeometry
            var next = SampleDeviceGeometry(); next.defaults.lxxUm = Double(round)
            let wanted = next
            let lease = LibraryWriteLease.shared
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try LibraryWriteLease.$testScoped.withValue(lease) {
                    _ = try LibraryNoteService(libraryStore: LibraryStore()).setNote(sample: sample, newNotes: "n\(round)", expectedNotesHash: nil, rootURL: root) } }
                group.addTask { try LibraryWriteLease.$testScoped.withValue(lease) {
                    _ = try LibraryResultService(libraryStore: LibraryStore()).setValue(sample: sample, definitionID: rxx.definitionID, newValue: Double(round), expectedCurrent: previous, rootURL: root) } }
                group.addTask { try LibraryWriteLease.$testScoped.withValue(lease) {
                    _ = try LibraryDeviceGeometryService(libraryStore: LibraryStore()).set(wanted, expected: table, sample: sample, rootURL: root) } }
                try await group.waitForAll()
            }
            let disk = try onDisk(url)
            if disk.notes != "n\(round)" { lost.append("round \(round): note") }
            if disk.results?[rxx.definitionID]?.value != Double(round) { lost.append("round \(round): result") }
            if disk.deviceGeometry != wanted { lost.append("round \(round): device table") }
            if !lost.isEmpty { break }
        }
        #expect(lost.isEmpty, "lost although reported saved: \(lost)")
    }

    @Test("Move to Trash while a Result is written: both are on disk")
    func trashAndResult() async throws {
        let (root, store, sample, url) = try makeV2(); defer { try? FileManager.default.removeItem(at: root) }
        let rxx = try LibraryResultService(libraryStore: store).createDefinition(name: "Rxx", unit: "Ω", qualifier: "", rootURL: root)
        var lost = 0
        for round in 1...200 {
            let before = try onDisk(url).results?[rxx.definitionID]?.value
            let lease = LibraryWriteLease.shared
            let saved = await withTaskGroup(of: (String, Bool).self) { group in
                group.addTask { LibraryWriteLease.$testScoped.withValue(lease) {
                    ("trash", (try? LibraryStore().moveSampleToTrash(sample: sample, rootURL: root)) != nil) } }
                group.addTask { LibraryWriteLease.$testScoped.withValue(lease) {
                    ("result", (try? LibraryResultService(libraryStore: LibraryStore()).setValue(sample: sample, definitionID: rxx.definitionID, newValue: Double(round), expectedCurrent: before, rootURL: root)) != nil) } }
                var done: [String: Bool] = [:]
                for await (name, ok) in group { done[name] = ok }
                return done
            }
            let disk = try onDisk(url)
            if saved["trash"] == true, disk.deletedAt == nil { lost += 1 }
            if saved["result"] == true, disk.results?[rxx.definitionID]?.value != Double(round) { lost += 1 }
            _ = try LibraryStore().restoreSampleFromTrash(sample: sample, rootURL: root)
        }
        #expect(lost == 0, "\(lost) saves lost although reported saved")
    }

    @Test("A damaged or unreadable record is never overwritten", arguments: ["truncated", "no permission", "empty"])
    func damagedRecordIsKept(_ fault: String) throws {
        let (root, store, sample, url) = try makeV2(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try LibraryNoteService(libraryStore: store).setNote(sample: sample, newNotes: "only on disk", expectedNotesHash: nil, rootURL: root)
        let good = try Data(contentsOf: url)
        switch fault {
        case "truncated": try good.prefix(good.count / 2).write(to: url)
        case "empty": try Data().write(to: url)
        default: try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        }
        let inode = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
        #expect(throws: (any Error).self) { try LibraryStore().updateSample(sample, rootURL: root) }
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int == inode, "the damaged record was replaced")
    }

    @Test("Creating over an existing record is refused and leaves it as it was", arguments: ["healthy", "truncated"])
    func createNeverReplaces(_ state: String) throws {
        let (root, store, sample, url) = try makeV2(); defer { try? FileManager.default.removeItem(at: root) }
        var stored = try onDisk(url); stored.origin = "registry"; stored.notes = "only on disk"
        try store.writeJSONChecked(stored, to: url)
        if state == "truncated" { try Data(contentsOf: url).prefix(100).write(to: url) }
        let before = try Data(contentsOf: url)
        var incoming = sample; incoming.origin = "registry"
        let batch = LibraryBatch(id: "PN1", displayName: "PN1", sheetName: "", metadata: [:], numericTags: [:], numericDisplay: [:], sampleKeys: [], updatedAt: Date())
        #expect(throws: (any Error).self) { try LibraryStore().createDrawer(for: incoming, batch: batch, rootURL: root) }
        #expect(try Data(contentsOf: url) == before, "the existing record changed")
    }

    @Test("A metadata edit from an old copy changes metadata only; every other stored field stays")
    func metadataEditOwnsMetadataOnly() throws {
        let (root, store, sample, url) = try makeV2(); defer { try? FileManager.default.removeItem(at: root) }
        let rxx = try LibraryResultService(libraryStore: store).createDefinition(name: "Rxx", unit: "Ω", qualifier: "", rootURL: root)
        _ = try LibraryNoteService(libraryStore: store).setNote(sample: sample, newNotes: "kept", expectedNotesHash: nil, rootURL: root)
        _ = try LibraryResultService(libraryStore: store).setValue(sample: sample, definitionID: rxx.definitionID, newValue: 5, expectedCurrent: nil, rootURL: root)
        func object() throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]) }
        let before = try object()
        var stale = sample
        stale.metadata["purpose"] = "RT"
        stale.notes = "old copy"; stale.results = nil; stale.deletedAt = Date(); stale.origin = "registry"
        stale.updatedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try LibraryStore().updateSample(stale, rootURL: root)
        let after = try object()
        let owned: Set = ["displayName", "substrateRaw", "substrateDisplay", "substrateTokens", "substrateTags", "metadata", "orderedMetadata",
                          "numericTags", "numericDisplay", "sourceSheetName", "sourceRowNumber", "updatedAt"]
        for key in Set(before.keys).union(after.keys).subtracting(owned) {
            #expect((before[key] as? NSObject) == (after[key] as? NSObject), "\(key) was changed by a metadata edit")
        }
        #expect((after["metadata"] as? [String: String])?["purpose"] == "RT")
    }

    @Test("A write that fails is reported, keeps the old record and leaves no stray file")
    func failedWriteKeepsOldRecord() throws {
        let (root, _, sample, url) = try makeV2(); defer { try? FileManager.default.removeItem(at: root) }
        let folder = url.deletingLastPathComponent()
        let before = try Data(contentsOf: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        #expect(throws: (any Error).self) {
            try LibraryNoteService(libraryStore: LibraryStore()).setNote(sample: sample, newNotes: "x", expectedNotesHash: nil, rootURL: root)
        }
        #expect(try Data(contentsOf: url) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["sample.json"])
    }

    @Test("A phone receipt written while the Sample is deleted never brings the Sample back")
    func deletionIsFinal() async throws {
        let (root, store, sample, url) = try makeV2(); defer { try? FileManager.default.removeItem(at: root) }
        let folder = url.deletingLastPathComponent()
        let op = AppliedPhoneOperation(operationId: "op", operationHash: "h", kind: "noteSet", appliedAt: Date(), cloudAckedAt: nil)
        _ = try LibraryNoteService(libraryStore: store).setNote(sample: sample, newNotes: "n", expectedNotesHash: nil, rootURL: root, phoneOp: op)
        let stored = try Data(contentsOf: url)
        var back = 0
        for _ in 1...200 {
            let lease = LibraryWriteLease.shared
            let deleted = await withTaskGroup(of: Bool?.self) { group in
                group.addTask { LibraryWriteLease.$testScoped.withValue(lease) {
                    (try? LibraryAssetService(libraryStore: LibraryStore()).removeSampleRecords(sampleUIDs: [uid], rootURL: root)) != nil } }
                group.addTask { LibraryWriteLease.$testScoped.withValue(lease) {
                    try? LibraryNoteService(libraryStore: LibraryStore()).markPhoneOpCloudAcked(sample: sample, operationId: "op", rootURL: root); return nil } }
                var ok = false
                for await result in group { if let result { ok = result } }
                return ok
            }
            if deleted, FileManager.default.fileExists(atPath: folder.path) { back += 1 }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try stored.write(to: url)
        }
        #expect(back == 0, "\(back) deleted Samples came back")
    }

    @Test("A change whose Sample folder disappears half-way fails and does not recreate it")
    func changeNeverRecreatesFolder() throws {
        let (root, store, _, url) = try makeV2(); defer { try? FileManager.default.removeItem(at: root) }
        let folder = url.deletingLastPathComponent()
        #expect(throws: (any Error).self) {
            try store.sampleRecords.change(in: folder) { disk in
                disk.notes = "x"
                try FileManager.default.removeItem(at: folder)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("What a write returns is exactly what is on disk")
    func returnedRecordIsTheStoredOne() throws {
        let (root, store, sample, url) = try makeV2(); defer { try? FileManager.default.removeItem(at: root) }
        let rxx = try LibraryResultService(libraryStore: store).createDefinition(name: "Rxx", unit: "Ω", qualifier: "", rootURL: root)
        let returned = try LibraryResultService(libraryStore: store).setValue(
            sample: sample, definitionID: rxx.definitionID, newValue: 1, expectedCurrent: nil, now: Date(timeIntervalSince1970: 1_700_000_000.7), rootURL: root)
        #expect(try onDisk(url) == returned)
    }
}
