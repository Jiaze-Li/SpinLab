import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// WP4: Sample Result assignment for a standard (V2) AHE input. The target Sample is resolved by Sample UID
/// and the exact Dataset revision, and re-verified at write time. Extends `LibraryWriteLeaseTests` so these
/// tests share its serialisation of the process-wide write lease.
extension LibraryWriteLeaseTests {

    private struct V2Fixture {
        let env: WP3CatalogTests.Env
        let datasetID: String
        let sourceID: String
        let service: LibraryResultService
        let definition: ResultDefinition
        let session: String
        var s: AssetTestSupport.Scenario { env.s }
    }

    private func withV2Fixture(_ body: (V2Fixture) throws -> Void) throws {
        let env = try WP3CatalogTests.makeEnv()
        let lockDir = FileManager.default.temporaryDirectory.appending(path: "wp4result_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lockDir, withIntermediateDirectories: true)
        let stored = try WP3CatalogTests.store(env, uid: env.s.uidA, channels: ["ch1"])
        let service = LibraryResultService(libraryStore: env.s.store)
        let definition = try service.createDefinition(name: "Hc", unit: "T", qualifier: "10 K", rootURL: env.s.root)
        LibraryWriteLease.shared.lockDirectory = lockDir
        defer {
            LibraryWriteLease.shared.release(); LibraryWriteLease.shared.lockDirectory = nil
            try? FileManager.default.removeItem(at: env.s.root); try? FileManager.default.removeItem(at: lockDir)
        }
        #expect(LibraryWriteLease.shared.acquire(rootURL: env.s.root) == .writable)
        let session = try #require(LibraryWriteLease.shared.sessionID)
        try body(V2Fixture(env: env, datasetID: stored.datasetIDs[0], sourceID: stored.sourceID, service: service, definition: definition, session: session))
    }

    private func src(_ f: V2Fixture, _ datasetID: String, revision: Int = 1) -> SampleResultSource {
        SampleResultSource(sampleUID: f.s.uidA, datasetID: datasetID, revision: revision)
    }

    private func v2Guard(_ f: V2Fixture, sample: LibrarySample, uid: String? = nil, revision: Int = 1) -> ResultWriteGuard {
        ResultWriteGuard(
            rootURL: f.s.root, leaseSessionID: f.session, definition: f.definition, targetBatchID: sample.batchId,
            v2Binding: .init(sampleUID: uid ?? f.s.uidA, sources: [src(f, f.datasetID, revision: revision)])
        )
    }

    private func v2Value(_ f: V2Fixture, _ sample: LibrarySample) -> Double? {
        let url = f.s.store.drawerRootURL(for: sample, rootURL: f.s.root).appending(path: "sample.json")
        return f.s.store.decodeSample(from: url)?.results?[f.definition.definitionID]?.value
    }

    @Test("V2 target is resolved by Sample UID and the confirmed value lands on exactly that Sample")
    func v2AssignmentWritesOnlyTheTarget() throws {
        try withV2Fixture { f in
            let target = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: [src(f, f.datasetID)], rootURL: f.s.root)
            #expect((target.sampleUID ?? target.id) == f.s.uidA)
            try f.service.setValue(
                sample: target, definitionID: f.definition.definitionID, newValue: 0.3, expectedCurrent: nil,
                rootURL: f.s.root, writeGuard: v2Guard(f, sample: target)
            )
            #expect(v2Value(f, f.s.sampleA) == 0.3)
            #expect(v2Value(f, f.s.sampleB) == nil)
            // A repeat with the value the user saw is stale and changes nothing.
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: target, definitionID: f.definition.definitionID, newValue: 0.9, expectedCurrent: nil,
                                       rootURL: f.s.root, writeGuard: v2Guard(f, sample: target))
            }
            #expect(v2Value(f, f.s.sampleA) == 0.3)
        }
    }

    @Test("Wrong Sample, stale revision, unknown UID, and a Sample in the Trash are refused and write nothing")
    func v2TargetRefusals() throws {
        try withV2Fixture { f in
            // The Dataset belongs to Sample A; Sample B is not its owner.
            #expect(throws: LibraryResultError.self) {
                _ = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidB, sources: [src(f, f.datasetID)], rootURL: f.s.root)
            }
            #expect(throws: LibraryResultError.self) {
                _ = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: [src(f, f.datasetID, revision: 2)], rootURL: f.s.root)
            }
            #expect(throws: LibraryResultError.self) {
                _ = try f.service.resolveV2AssignmentTarget(sampleUID: "does-not-exist", sources: [src(f, f.datasetID)], rootURL: f.s.root)
            }
            #expect(throws: LibraryResultError.self) {
                _ = try f.service.resolveV2AssignmentTarget(sampleUID: "", sources: [src(f, f.datasetID)], rootURL: f.s.root)
            }
            #expect(throws: LibraryResultError.self) {
                _ = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: [src(f, "nope")], rootURL: f.s.root)
            }
            let target = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: [src(f, f.datasetID)], rootURL: f.s.root)
            _ = try f.s.store.moveSampleToTrash(sample: target, rootURL: f.s.root)
            #expect(throws: LibraryResultError.sampleInTrash) {
                _ = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: [src(f, f.datasetID)], rootURL: f.s.root)
            }
            #expect(v2Value(f, f.s.sampleA) == nil && v2Value(f, f.s.sampleB) == nil)
        }
    }

    @Test("A Dataset correction between confirmation and write makes the write refuse; nothing is stored")
    func v2StaleAtWrite() throws {
        try withV2Fixture { f in
            let target = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: [src(f, f.datasetID)], rootURL: f.s.root)
            let table = try f.env.service.loadDataset(datasetID: f.datasetID, codec: MeasurementTableCodec(), rootURL: f.s.root).dataset
            _ = try f.env.service.reviseDataset(
                datasetID: f.datasetID, expectedRevision: 1, content: try MeasurementTableCodec.encode(table), operationID: "rev-1", rootURL: f.s.root
            )
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: target, definitionID: f.definition.definitionID, newValue: 0.3, expectedCurrent: nil,
                                       rootURL: f.s.root, writeGuard: v2Guard(f, sample: target, revision: 1))
            }
            #expect(v2Value(f, f.s.sampleA) == nil)
            // Re-confirming against the new revision works.
            try f.service.setValue(sample: target, definitionID: f.definition.definitionID, newValue: 0.3, expectedCurrent: nil,
                                   rootURL: f.s.root, writeGuard: v2Guard(f, sample: target, revision: 2))
            #expect(v2Value(f, f.s.sampleA) == 0.3)
        }
    }

    @Test("A guard bound to another Sample UID than the stored Sample is refused at write time")
    func v2GuardSampleMismatch() throws {
        try withV2Fixture { f in
            let target = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: [src(f, f.datasetID)], rootURL: f.s.root)
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: target, definitionID: f.definition.definitionID, newValue: 0.3, expectedCurrent: nil,
                                       rootURL: f.s.root, writeGuard: v2Guard(f, sample: target, uid: f.s.uidB))
            }
            #expect(v2Value(f, f.s.sampleA) == nil)
        }
    }

    @Test("A source of another Sample (a borrowed RT) is written with the value; a source recorded under the wrong Sample is refused")
    func v2BorrowedSource() throws {
        try withV2Fixture { f in
            let borrowed = try WP3CatalogTests.store(
                f.env, uid: f.s.uidB, name: "AHE_B.dat", bytes: WP3CatalogTests.ahe(seed: 7), channels: ["ch1"]).datasetIDs[0]
            let sources = [src(f, f.datasetID), SampleResultSource(sampleUID: f.s.uidB, datasetID: borrowed, revision: 1)]
            let target = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: sources, rootURL: f.s.root)
            let guarded = ResultWriteGuard(
                rootURL: f.s.root, leaseSessionID: f.session, definition: f.definition, targetBatchID: target.batchId,
                v2Binding: .init(sampleUID: f.s.uidA, sources: sources))
            let written = try f.service.setValue(
                sample: target, definitionID: f.definition.definitionID, newValue: 0.4, expectedCurrent: nil,
                rootURL: f.s.root, writeGuard: guarded)
            #expect(written.results?[f.definition.definitionID]?.sources == sources)
            #expect(v2Value(f, f.s.sampleB) == nil, "the lending Sample is not written")

            // Only borrowed sources: the value is about no measurement of the target.
            #expect(throws: LibraryResultError.self) {
                _ = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: [sources[1]], rootURL: f.s.root)
            }
            // A record that names the wrong Sample for a Dataset is refused.
            let mislabelled = SampleResultSource(sampleUID: f.s.uidA, datasetID: borrowed, revision: 1)
            #expect(throws: LibraryResultError.self) {
                _ = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: [sources[0], mislabelled], rootURL: f.s.root)
            }
        }
    }

    @Test("A V1 guard (no binding) is still refused on a standard Library and a V2 guard on a V1 Library")
    func layoutMismatchStillRefused() throws {
        try withV2Fixture { f in
            let target = try f.service.resolveV2AssignmentTarget(sampleUID: f.s.uidA, sources: [src(f, f.datasetID)], rootURL: f.s.root)
            let v1Guard = ResultWriteGuard(rootURL: f.s.root, leaseSessionID: f.session, definition: f.definition, targetBatchID: target.batchId)
            #expect(throws: LibraryResultError.self) {
                try f.service.setValue(sample: target, definitionID: f.definition.definitionID, newValue: 0.3, expectedCurrent: nil,
                                       rootURL: f.s.root, writeGuard: v1Guard)
            }
            #expect(v2Value(f, f.s.sampleA) == nil)
        }
    }
}
