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
        try #require(alpha.sources.count == 6)
        #expect(SampleResultAssignmentSheet.targetUID(for: [alpha]) == f.e.s.uidA)
        // A borrowed RT stays owned by the other Sample and cannot change the target of the primary sweep.
        var borrowed = alpha
        borrowed.sources[5] = SampleResultSource(sampleUID: f.e.s.uidB, datasetID: f.rtHit.id, revision: 1)
        #expect(SampleResultAssignmentSheet.targetUID(for: [borrowed]) == f.e.s.uidA)
        var other = alpha
        other.sources = [borrowed.sources[5]]
        #expect(SampleResultAssignmentSheet.targetUID(for: [alpha, other]) == nil)
        #expect(alpha.method == SampleResultMethod(extraction: "HFE", signal: "3ω X", algorithm: ThreeOmegaAlgorithm.version))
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
                    targetBatchID: target.batchId, v2Binding: .init(sampleUID: f.e.s.uidA, sources: sources),
                    method: alpha.method))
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
        #expect(try stored()?.sources == alpha.sources && stored()?.method == alpha.method)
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
        #expect(try stored()?.value == 2 && stored()?.sources == nil && stored()?.method == .typedByHand)
    }

    @Test("With the device's own RT nothing has to be chosen: α and β are offered with their method and all six sources")
    @MainActor
    func resultWithoutChoosingRT() async throws {
        let flow = P5bThreeOmegaStoreFlowTests()
        let f = try flow.makeFixture(temperatures: ["10", "50", "150", "200", "300"], v3Step: 0.1)
        defer { flow.cleanup(f) }
        let source = try P2a.ingest(f.e, name: "dev_RT.lvm", bytes: RTFixtures.lvm(
            temperature: ["300", "200", "150", "50", "10"], resistance: ["120", "95", "80", "55", "45"]), channels: nil)
        _ = try f.e.service.amendSourceContext(
            sourceID: source, operationID: "dev", changes: SourceContextAmendment(conditions: ["device": "30deg"]), rootURL: f.e.root)
        _ = try P2a.standardize(f.e, source, name: "dev_RT.lvm")
        try flow.setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await flow.run(store, f.hits)
        try await flow.settle(store)
        let segment = try #require(store.scalingResult?.segments.first, "\(store.standardRun.notice ?? "")")
        for metric in [ThreeOmegaResultMetric.alpha, .beta] {
            let offered = try #require(store.resultCandidate(segment: segment, metric: metric))
            #expect(offered.sources.count == 6 && offered.value != 0)
            #expect(offered.method == SampleResultMethod(extraction: "HFE", signal: "3ω X", algorithm: ThreeOmegaAlgorithm.version))
            _ = try LibraryResultService(libraryStore: f.e.s.store).createDefinition(
                name: metric.entryName, unit: metric.unit, qualifier: "30deg", rootURL: f.e.root)
        }
        let found = try SearchWorkflowMeasurementsUseCase().execute(query: WorkflowSearchQuery(rawText: "3w PN501"), libraryRootURL: f.e.root)
        #expect(Set(found.map(\.id)) == Set(f.hits.map(\.id)))   // the query the app flow types
        if let path = ProcessInfo.processInfo.environment["SPINLAB_3W_RESULT_GUI_EXPORT_DIR"] {   // for three_omega_sample_result_flow.js
            _ = try f.e.s.store.syncIndexFromFilesystem(rootURL: f.e.root)
            try FileManager.default.copyItem(at: f.e.root, to: URL(fileURLWithPath: path, isDirectory: true))
        }
    }

    @Test("α from another device's RT: computed at once with the warning shown, and the warning is recorded with the written value")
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
            rootURL: f.e.root, textTokens: [], numericTerms: [], displayNameByID: [:]
        ).first { $0.id == rtID })
        try flow.setGeometry(f, lxx: 26)
        let store = ThreeOmegaWorkspaceStore(workflowID: "3w")
        store.lastLibraryRootPath = f.e.root.path
        try await flow.run(store, f.hits)
        try await flow.settle(store)
        store.selectRTHit(otherRT)
        try await flow.settle(store)

        let shown = try #require(store.standardPlan)
        #expect(shown.isReady, "\(shown.blockers)")
        #expect(shown.concerns.contains("RT is from device 60deg, the sweeps are device 30deg"))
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

        // Analysing the same device again keeps the chosen RT, so the warning (and α/β) follow it.
        try await flow.run(store, f.hits)
        try await flow.settle(store)
        #expect(store.selectedRTHit?.id == otherRT.id && store.standardPlan?.isReady == true)
        #expect(store.standardPlan?.concerns.contains("RT is from device 60deg, the sweeps are device 30deg") == true)
    }

    @Test("A small saved value is shown as it is, never as 0")
    @MainActor
    func smallValueIsNotShownAsZero() {
        #expect(SampleResultsSection.format(6.322443739e-8) == "6.32244e-08")
        #expect(SampleResultsSection.format(-6.322443739e-8) == "-6.32244e-08")
        #expect(SampleResultsSection.format(0) == "0")
        #expect(SampleResultsSection.format(0.25) == "0.25")
        #expect(SampleResultsSection.format(1198.4326512) == "1198.432651")
    }

    @Test("A stored Result without a sources or method field still reads, and its method stays unknown")
    func resultWithoutSourcesDecodes() throws {
        let json = #"{"value": 0.25, "updatedAt": "2026-11-01T08:00:00Z"}"#
        let value = try LibraryResultService.makeDecoder().decode(SampleResultValue.self, from: Data(json.utf8))
        #expect(value.value == 0.25 && value.sources == nil && value.method == nil)
    }
}
