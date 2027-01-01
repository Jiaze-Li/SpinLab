import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// Task 12: the confirmation-time guard on `LibraryResultService.setValue` and target resolution.
/// Extends `LibraryWriteLeaseTests` so these tests share its serialisation of the process-wide lease.
extension LibraryWriteLeaseTests {

    private struct Fixture {
        var root: URL
        var lockDir: URL
        var store: LibraryStore
        var service: LibraryResultService
        var sample: LibrarySample
        var other: LibrarySample
        var definition: ResultDefinition
        var session: String, datasetID: String
    }

    private func t12Temp(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "spinlab-t12-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private func t12Bytes(_ root: URL) -> [String: Data] {
        var result: [String: Data] = [:]
        let enumerator = FileManager.default.enumerator(atPath: root.path)
        for case let rel as String in enumerator?.allObjects ?? [] {
            // SQLite's shared-memory lock table changes on reads, even without a database write.
            if rel == "_spinlab/library.sqlite-shm" { continue }
            if let data = FileManager.default.contents(atPath: root.appending(path: rel).path) { result[rel] = data }
        }
        return result
    }

    private func withFixture(unit: String = "mT", _ body: (Fixture) throws -> Void) throws {
        let env = try WP3CatalogTests.makeEnv(), lockDir = try t12Temp("locks")
        let root = env.s.root, store = env.s.store
        let sample = env.s.sampleA, other = env.s.sampleB
        let stored = try WP3CatalogTests.store(env, uid: env.s.uidA)
        let service = LibraryResultService(libraryStore: store)
        let definition = try service.createDefinition(name: "Hc", unit: unit, qualifier: "300 K", rootURL: root)
        LibraryWriteLease.shared.lockDirectory = lockDir
        defer {
            LibraryWriteLease.shared.release(); LibraryWriteLease.shared.lockDirectory = nil
            try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: lockDir)
        }
        #expect(LibraryWriteLease.shared.acquire(rootURL: root) == .writable)
        let session = try #require(LibraryWriteLease.shared.sessionID)
        try body(Fixture(root: root, lockDir: lockDir, store: store, service: service, sample: sample, other: other,
                         definition: definition, session: session, datasetID: stored.datasetIDs[0]))
    }

    private func t12Guard(_ f: Fixture, batch: String? = nil) -> ResultWriteGuard {
        ResultWriteGuard(rootURL: f.root, leaseSessionID: f.session, definition: f.definition, targetBatchID: batch ?? f.sample.batchId, v2Binding: .init(sampleUID: f.sample.id, sources: [.init(sampleUID: f.sample.id, datasetID: f.datasetID, revision: 1)]))
    }

    private func t12Value(_ f: Fixture, _ sample: LibrarySample) -> Double? {
        let url = f.store.drawerRootURL(for: sample, rootURL: f.root).appending(path: "sample.json")
        return f.store.decodeSample(from: url)?.results?[f.definition.definitionID]?.value
    }

    @Test("guarded write stores exactly the confirmed number on the one Sample and nothing else")
    func guardedWriteHappyPath() throws {
        try withFixture { f in
            let before = t12Bytes(f.root)
            try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 50, expectedCurrent: nil,
                                   rootURL: f.root, writeGuard: t12Guard(f))
            #expect(t12Value(f, f.sample) == 50)
            #expect(t12Value(f, f.other) == nil)
            let after = t12Bytes(f.root)
            let changed = Set(after.keys).symmetricDifference(before.keys).union(after.keys.filter { before[$0] != after[$0] })
            #expect(changed.allSatisfy { $0.hasSuffix(f.sample.id + "/sample.json") }, "only the target sample.json changes: \(changed)")
            // Repeated confirmation (even with the same number) is refused, not written twice.
            #expect(throws: LibraryResultError.staleValue) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 50, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f))
            }
        }
    }

    @Test("a value changed elsewhere after the panel opened is refused; the new value survives")
    func staleValueRefused() throws {
        try withFixture { f in
            try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 7, expectedCurrent: nil, rootURL: f.root)
            #expect(throws: LibraryResultError.staleValue) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 50, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f))
            }
            #expect(t12Value(f, f.sample) == 7)
        }
    }

    @Test("a Definition whose unit or qualifier changed is refused; a rename alone is fine; a deleted one is unknown")
    func definitionChanges() throws {
        try withFixture { f in
            let id = f.definition.definitionID
            _ = try f.service.updateDefinition(definitionID: id, name: "Hc renamed", unit: "mT", qualifier: "300 K", rootURL: f.root)
            try f.service.setValue(sample: f.sample, definitionID: id, newValue: 1, expectedCurrent: nil, rootURL: f.root, writeGuard: t12Guard(f))
            try f.service.setValue(sample: f.sample, definitionID: id, newValue: nil, expectedCurrent: 1, rootURL: f.root)

            _ = try f.service.updateDefinition(definitionID: id, name: "Hc", unit: "T", qualifier: "300 K", rootURL: f.root)
            #expect(throws: LibraryResultError.definitionChanged) {
                try f.service.setValue(sample: f.sample, definitionID: id, newValue: 50, expectedCurrent: nil, rootURL: f.root, writeGuard: t12Guard(f))
            }
            _ = try f.service.updateDefinition(definitionID: id, name: "Hc", unit: "mT", qualifier: "10 K", rootURL: f.root)
            #expect(throws: LibraryResultError.definitionChanged) {
                try f.service.setValue(sample: f.sample, definitionID: id, newValue: 50, expectedCurrent: nil, rootURL: f.root, writeGuard: t12Guard(f))
            }
            try f.service.deleteDefinition(definitionID: id, rootURL: f.root)
            #expect(throws: LibraryResultError.unknownDefinition(id)) {
                try f.service.setValue(sample: f.sample, definitionID: id, newValue: 50, expectedCurrent: nil, rootURL: f.root, writeGuard: t12Guard(f))
            }
            #expect(t12Value(f, f.sample) == nil)
        }
    }

    @Test("a Sample moved to the Trash, or a different batch identity, is refused")
    func sampleStateRefused() throws {
        try withFixture { f in
            #expect(throws: LibraryResultError.libraryChanged("target Sample identity")) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f, batch: "PN999"))
            }
            #expect(throws: LibraryResultError.libraryChanged("target Sample identity")) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f, batch: ""))
            }
            let url = f.store.drawerRootURL(for: f.sample, rootURL: f.root).appending(path: "sample.json")
            var trashed = try #require(f.store.decodeSample(from: url))
            trashed.deletedAt = Date()
            try f.store.writeJSONChecked(trashed, to: url)
            #expect(throws: LibraryResultError.targetUnavailable("A measurement behind this value is no longer available for an active Sample; nothing was written. Run the analysis again.")) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f))
            }
            #expect(t12Value(f, f.sample) == nil)
        }
    }

    @Test("switching Library and coming back (A→B→A) invalidates an earlier confirmation; so does a different root")
    func sessionAndRootChanges() throws {
        try withFixture { f in
            let otherLib = try t12Temp("other")
            defer { try? FileManager.default.removeItem(at: otherLib) }
            // Different root than the one confirmed against.
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: otherLib, writeGuard: t12Guard(f))
            }
            // A → B → A.
            #expect(LibraryWriteLease.shared.acquire(rootURL: otherLib) == .writable)
            #expect(LibraryWriteLease.shared.acquire(rootURL: f.root) == .writable)
            #expect(throws: LibraryResultError.libraryChanged("the Library was reopened")) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f))
            }
            // Same-root reopen.
            let reopenedGuard = ResultWriteGuard(rootURL: f.root, leaseSessionID: try #require(LibraryWriteLease.shared.sessionID),
                                                 definition: f.definition, targetBatchID: f.sample.batchId, v2Binding: t12Guard(f).v2Binding)
            LibraryWriteLease.shared.acquire(rootURL: f.root)
            #expect(throws: LibraryResultError.libraryChanged("the Library was reopened")) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: reopenedGuard)
            }
            #expect(t12Value(f, f.sample) == nil)
        }
    }

    @Test("a lost or read-only lease refuses the guarded write; nothing changes on disk")
    func leaseLost() throws {
        try withFixture { f in
            let holder = LibraryWriteLease(lockDirectory: f.lockDir)
            LibraryWriteLease.shared.release()
            #expect(holder.acquire(rootURL: f.root) == .writable)
            #expect(LibraryWriteLease.shared.acquire(rootURL: f.root) != .writable)
            defer { holder.release() }
            let readOnlyGuard = ResultWriteGuard(rootURL: f.root, leaseSessionID: try #require(LibraryWriteLease.shared.sessionID),
                                                 definition: f.definition, targetBatchID: f.sample.batchId, v2Binding: t12Guard(f).v2Binding)
            let before = t12Bytes(f.root)
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: readOnlyGuard)
            }
            #expect(t12Bytes(f.root) == before)

            // No lease at all (released): guarded write is refused even though plain `ensureWritable` would pass.
            LibraryWriteLease.shared.release()
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f))
            }
            #expect(t12Bytes(f.root) == before)
        }
    }

    @Test("An old or unreadable layout is refused without writing")
    func layoutChanged() throws {
        try withFixture { f in
            let before = t12Bytes(f.root)
            let marker = f.root.appending(path: "_spinlab/layout_version.json")
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"version":1}"#.utf8).write(to: marker)
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f))
            }
            #expect(throws: LibraryResultError.self) {
                _ = try f.service.resolveV2AssignmentTarget(sampleUID: f.sample.id, sources: t12Guard(f).v2Binding.sources, rootURL: f.root)
            }
            try Data("{not json".utf8).write(to: marker)
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f))
            }
            try FileManager.default.removeItem(at: marker)
            // Nothing but our own marker file changed.
            let sampleURL = f.store.drawerRootURL(for: f.sample, rootURL: f.root).appending(path: "sample.json")
            #expect(FileManager.default.contents(atPath: sampleURL.path) == before.first { $0.key.hasSuffix(f.sample.id + "/sample.json") }?.value)
        }
    }

    @Test("corrupt Catalog or sample.json is refused and the disk is untouched")
    func corruptFiles() throws {
        try withFixture { f in
            let sampleURL = f.store.drawerRootURL(for: f.sample, rootURL: f.root).appending(path: "sample.json")
            let good = try Data(contentsOf: sampleURL)
            try Data("{corrupt".utf8).write(to: sampleURL)
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f))
            }
            #expect(try Data(contentsOf: sampleURL) == Data("{corrupt".utf8))
            try good.write(to: sampleURL)

            let catalogURL = f.service.catalogURL(f.root)
            let goodCatalog = try Data(contentsOf: catalogURL)
            try Data("{corrupt".utf8).write(to: catalogURL)
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 5, expectedCurrent: nil,
                                       rootURL: f.root, writeGuard: t12Guard(f))
            }
            #expect(try Data(contentsOf: catalogURL) == Data("{corrupt".utf8))
            try goodCatalog.write(to: catalogURL)
            #expect(t12Value(f, f.sample) == nil)
        }
    }

    @Test("non-finite numbers are refused before anything is read or written")
    func nonFiniteRefused() throws {
        try withFixture { f in
            for bad in [Double.nan, .infinity, -.infinity] {
                #expect(throws: LibraryResultError.invalidValue) {
                    try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: bad, expectedCurrent: nil,
                                           rootURL: f.root, writeGuard: t12Guard(f))
                }
            }
        }
    }

    @Test("manual entry without a guard behaves as before; zero is a real value")
    func manualPathUnchanged() throws {
        try withFixture { f in
            try f.service.setValue(sample: f.sample, definitionID: f.definition.definitionID, newValue: 0, expectedCurrent: nil, rootURL: f.root)
            #expect(t12Value(f, f.sample) == 0, "zero is a real value")
            #expect(try f.service.currentValueOnDisk(sample: f.sample, definitionID: f.definition.definitionID, rootURL: f.root) == 0)
        }
    }
}
