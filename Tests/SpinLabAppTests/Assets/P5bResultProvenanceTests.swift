import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// K8: a Result written by a Workbench keeps every Dataset it was computed from, and one changed or foreign
/// file refuses the whole write. Extends `LibraryWriteLeaseTests` to share its serialisation of the
/// process-wide write lease. Synthetic data only.
extension LibraryWriteLeaseTests {

    @Test("α from 5 field sweeps and 1 RT stores all six sources; any one of them changed or foreign refuses the write")
    @MainActor
    func resultKeepsEverySource() async throws {
        let flow = P5bThreeOmegaStoreFlowTests()
        let f = try flow.makeFixture(temperatures: ["10", "50", "150", "200", "300"])
        defer {
            LibraryWriteLease.shared.release(); LibraryWriteLease.shared.lockDirectory = nil
            flow.cleanup(f)
        }
        try flow.setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await flow.run(store, f.hits)
        try await flow.settle(store)
        store.selectRTHit(f.rtHit)
        try await flow.settle(store)
        let segment = try #require(store.scalingResult?.segments.first)
        let alpha = try #require(store.resultCandidate(segment: segment, metric: .alpha))
        #expect(alpha.sources.count == 6)
        #expect(Set(alpha.sources.map(\.datasetID)) == Set(f.hits.map(\.id) + [f.rtHit.id]))

        f.lease.release()
        LibraryWriteLease.shared.lockDirectory = f.lockDir
        #expect(LibraryWriteLease.shared.acquire(rootURL: f.e.root) == .writable)
        f.e.service.writeLease = LibraryWriteLease.shared
        let service = LibraryResultService(libraryStore: f.e.s.store)
        let definition = try service.createDefinition(name: "alpha", unit: alpha.unit, qualifier: "30deg", rootURL: f.e.root)
        let target = try service.resolveV2AssignmentTarget(sampleUID: f.e.s.uidA, sources: alpha.sources, rootURL: f.e.root)
        func write(_ sources: [SampleResultSource], expected: Double?, value: Double) throws -> LibrarySample {
            try service.setValue(
                sample: target, definitionID: definition.definitionID, newValue: value, expectedCurrent: expected, rootURL: f.e.root,
                writeGuard: ResultWriteGuard(
                    rootURL: f.e.root, leaseSessionID: try #require(LibraryWriteLease.shared.sessionID), definition: definition,
                    targetBatchID: target.batchId, v2Binding: .init(sampleUID: f.e.s.uidA, sources: sources)))
        }
        func stored() throws -> SampleResultValue? {
            let url = f.e.s.store.drawerRootURL(for: target, rootURL: f.e.root).appending(path: "sample.json")
            return try LibraryResultService.makeDecoder().decode(LibrarySample.self, from: Data(contentsOf: url))
                .results?[definition.definitionID]
        }

        // Each position is checked, not only the first: a wrong revision or a foreign owner anywhere refuses.
        for index in alpha.sources.indices {
            let source = alpha.sources[index]
            for wrong in [
                SampleResultSource(sampleUID: source.sampleUID, datasetID: source.datasetID, revision: source.revision + 1),
                SampleResultSource(sampleUID: f.e.s.uidB, datasetID: source.datasetID, revision: source.revision),
            ] {
                var sources = alpha.sources
                sources[index] = wrong
                #expect(throws: LibraryResultError.self) { _ = try write(sources, expected: nil, value: alpha.value) }
            }
        }
        #expect(try stored() == nil)

        _ = try write(alpha.sources, expected: nil, value: alpha.value)
        #expect(try stored()?.sources == alpha.sources)
        #expect(service.sourceDescriptions(alpha.sources, rootURL: f.e.root).count == 6)

        // The RT file (the last source) is really removed from the Library: the same candidate can no longer be written.
        let rtEntry = try #require(try f.e.service.listMeasurementCatalog(
            query: MeasurementCatalogQuery(datasetID: f.rtHit.id), rootURL: f.e.root).datasets.first)
        let deletion = try f.e.service.planAssetDeletion(target: .source(rtEntry.sourceID), rootURL: f.e.root)
        _ = try f.e.service.commitAssetDeletion(target: .source(rtEntry.sourceID), plan: deletion, operationID: "del-rt", rootURL: f.e.root)
        #expect(throws: LibraryResultError.self) { _ = try write(alpha.sources, expected: alpha.value, value: 1) }
        #expect(try stored()?.value == alpha.value && stored()?.sources == alpha.sources)
        #expect(service.sourceDescriptions(alpha.sources, rootURL: f.e.root).last?.contains("no longer") == true)

        // A hand-typed value replaces the computed one and carries no sources.
        _ = try service.setValue(
            sample: target, definitionID: definition.definitionID, newValue: 2, expectedCurrent: alpha.value, rootURL: f.e.root)
        #expect(try stored()?.value == 2 && stored()?.sources == nil)
    }

    @Test("α from another device's RT: asked, confirmed, recorded with the value; a new RT or analysis asks again")
    @MainActor
    func confirmedDoubtIsRecorded() async throws {
        let flow = P5bThreeOmegaStoreFlowTests()
        let f = try flow.makeFixture(temperatures: ["10", "150"])
        defer {
            LibraryWriteLease.shared.release(); LibraryWriteLease.shared.lockDirectory = nil
            flow.cleanup(f)
        }
        // An RT of the same Sample, recorded for another device.
        let source = try P2a.ingest(f.e, name: "other_RT.lvm", bytes: RTFixtures.lvm(temperature: ["300", "5", "150"]), channels: nil)
        _ = try f.e.service.amendSourceContext(
            sourceID: source, operationID: "dev", changes: SourceContextAmendment(conditions: ["device": "60deg"]), rootURL: f.e.root)
        let rtID = try #require(try P2a.standardize(f.e, source, name: "other_RT.lvm").datasetIDs.first)
        let otherRT = try #require(try SearchWorkflowMeasurementsUseCase().standardDatasetHits(
            rootURL: f.e.root, libraryAccess: f.e.s.store, textTokens: [], numericTerms: [], displayNameByID: [:]
        ).first { $0.id == rtID })
        try flow.setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await flow.run(store, f.hits)
        try await flow.settle(store)
        store.selectRTHit(otherRT)
        try await flow.settle(store)

        let asked = try #require(store.standardPlan)
        #expect(asked.blockers.isEmpty && !asked.isReady, "\(asked.blockers)")
        #expect(asked.unconfirmed.contains("RT is from device 60deg, the sweeps are device 30deg"))
        #expect(store.scalingResult == nil)

        store.confirmStandardConcerns(asked.concerns)
        try await flow.settle(store)
        let segment = try #require(store.scalingResult?.segments.first)
        let alpha = try #require(store.resultCandidate(segment: segment, metric: .alpha))
        #expect(alpha.conditions["confirmed"]?.contains("RT is from device 60deg") == true)

        f.lease.release()
        LibraryWriteLease.shared.lockDirectory = f.lockDir
        #expect(LibraryWriteLease.shared.acquire(rootURL: f.e.root) == .writable)
        let service = LibraryResultService(libraryStore: f.e.s.store)
        let definition = try service.createDefinition(name: "alpha", unit: alpha.unit, qualifier: "30deg", rootURL: f.e.root)
        let target = try service.resolveV2AssignmentTarget(sampleUID: f.e.s.uidA, sources: alpha.sources, rootURL: f.e.root)
        let written = try service.setValue(
            sample: target, definitionID: definition.definitionID, newValue: alpha.value, expectedCurrent: nil, rootURL: f.e.root,
            writeGuard: ResultWriteGuard(
                rootURL: f.e.root, leaseSessionID: try #require(LibraryWriteLease.shared.sessionID), definition: definition,
                targetBatchID: target.batchId,
                v2Binding: .init(sampleUID: f.e.s.uidA, sources: alpha.sources, confirmations: alpha.confirmations)))
        let stored = try #require(written.results?[definition.definitionID])
        #expect(stored.confirmations == alpha.confirmations && stored.sources == alpha.sources)

        // Choosing the RT again asks again; so does analysing again.
        store.selectRTHit(otherRT)
        try await flow.settle(store)
        #expect(store.standardPlan?.isReady == false && !store.isCurrent(alpha))
        store.confirmStandardConcerns(store.standardPlan?.concerns ?? [])
        try await flow.settle(store)
        #expect(store.standardPlan?.isReady == true)
        try await flow.run(store, f.hits)
        store.selectRTHit(otherRT)
        try await flow.settle(store)
        #expect(store.standardRun.confirmedConcerns.isEmpty && store.standardPlan?.isReady == false)
    }

    @Test("A stored Result without a sources field still reads")
    func resultWithoutSourcesDecodes() throws {
        let json = #"{"value": 0.25, "updatedAt": "2026-11-01T08:00:00Z"}"#
        let value = try LibraryResultService.makeDecoder().decode(SampleResultValue.self, from: Data(json.utf8))
        #expect(value.value == 0.25 && value.sources == nil)
    }
}
