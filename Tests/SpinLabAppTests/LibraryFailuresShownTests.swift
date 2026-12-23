import Foundation
import SpinLabCore
import SpinLabDomain
import Testing
@testable import SpinLabApp

/// Fault injection on the files next to the records: a history or a measurement's settings file that cannot be
/// read or written reaches the user, and a Sample that was saved is not reported as failed.
@Suite("Library: failures reach the user", .serialized, .isolatedWriteLease)
@MainActor
struct LibraryFailuresShownTests {
    @MainActor private struct World {
        let root: URL
        let uid: String
        let store = LibraryFeatureStore()
        var sampleURL: URL { root.appending(path: "records/samples/\(uid)") }
        var batchURL: URL { root.appending(path: "records/batches/PN1") }
        var sample: LibrarySample { get throws { try store.libraryStore.sampleRecords.read(in: sampleURL) } }
    }

    private final class Alerts { var shown: [(message: String, title: String)] = [] }

    private func makeWorld() throws -> (World, Alerts) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "spinlab-shown-\(UUID().uuidString)", directoryHint: .isDirectory).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        LibraryWriteLease.shared.acquire(rootURL: root)
        let world = World(root: root, uid: SampleIdentityRule.makeRandomUID()), alerts = Alerts()
        try world.store.libraryStore.initializeV2Library(at: root)
        let outcome = NativeSampleCreationService(ruleProvider: FixedRules.bundled).createSample(
            draft: CreateNativeSampleDraft(batchId: "PN1", substrateDescription: "STO(001)", sampleUID: world.uid),
            rootURL: root, libraryStore: world.store.libraryStore, settings: .default)
        guard case .success = outcome else { throw NSError(domain: "seed: \(outcome)", code: 1) }
        world.store.librarySettings.rootPath = root.path
        world.store.libraryActiveSelectionSource = .drawer
        world.store.configureFacade(
            mutationService: LibraryMutationService(), saveEditsUseCase: SaveLibrarySampleEditsUseCase(), appLogger: AppLogger.shared,
            resolveRegistrySourceURL: { nil }, applyExistingIndex: { _ in }, refreshActionablePreviewGroups: { _, _ in },
            commitLibraryMutation: { _, _ in }, loadExistingDrawers: {},
            presentError: { error, title in alerts.shown.append((error.localizedDescription, title)) }, persistInteractionSnapshot: {})
        return (world, alerts)
    }

    private func setPermissions(_ mode: Int, _ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// Edits one value of the Sample the way the edit form does.
    private func edit(_ world: World, to value: String) throws -> LibraryFeatureStore.SaveLibrarySampleEditsOutcome? {
        world.store.beginEditingSelectedLibrarySample(selectedSample: try world.sample)
        world.store.librarySampleEditDraft?.substrateTagsText = value
        return world.store.saveLibrarySampleEdits()
    }

    @Test("An edit whose history cannot be written is saved, closed and shown with a warning", arguments: ["damaged Sample history", "locked Batch folder"])
    func editSavedWithHistoryWarning(fault: String) throws {
        let (world, alerts) = try makeWorld(); defer { try? FileManager.default.removeItem(at: world.root) }
        let history = world.sampleURL.appending(path: "sample_change_log.json"), damaged = Data("[{".utf8)
        if fault == "damaged Sample history" { try damaged.write(to: history) } else { try setPermissions(0o555, world.batchURL) }
        defer { try? setPermissions(0o755, world.batchURL) }
        let before = try world.sample

        guard case let .success(_, warning, _) = try edit(world, to: "STO, 001, annealed") else { Issue.record("the save was reported as failed"); return }

        #expect(try world.sample != before)
        #expect(world.store.librarySampleEditDraft == nil, "a kept draft would fail on the next save")
        #expect(warning?.localizedDescription.contains("could not be added to its history") == true)
        #expect(alerts.shown.map(\.title) == ["Saved with a Warning"])
        if fault == "damaged Sample history" {
            #expect(try Data(contentsOf: history) == damaged, "the damaged history was overwritten")
            #expect(world.store.sampleChangeLog(for: try world.sample).error != nil, "a damaged history must not look empty")
        } else {
            #expect(world.store.sampleChangeLog(for: try world.sample).entries.count == 1)
        }
    }

    @Test("An edit with a healthy history has no warning")
    func editWithoutWarning() throws {
        let (world, alerts) = try makeWorld(); defer { try? FileManager.default.removeItem(at: world.root) }
        guard case let .success(_, warning, _) = try edit(world, to: "STO, 001, annealed") else { Issue.record("not saved"); return }
        #expect(warning == nil && alerts.shown.isEmpty)
        let history = world.store.sampleChangeLog(for: try world.sample)
        #expect(history.entries.count == 1 && history.error == nil)
    }

    @Test("A measurement override that cannot be saved is shown", arguments: ["missing", "damaged", "locked folder"])
    func overrideFailureIsShown(fault: String) throws {
        let (world, alerts) = try makeWorld(); defer { try? FileManager.default.removeItem(at: world.root) }
        let folder = world.root.appending(path: "measurement"), file = folder.appending(path: "a.dat.spinlab.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var sidecar = SpinLabFileSidecar(
            workflow: "ahe", workflowDisplayName: "AHE", channels: [], sourceFilePath: "/a.dat", appliedAt: Date(timeIntervalSince1970: 0),
            ruleSnapshot: SidecarRuleSnapshot(ruleSetVersion: 1, ruleSetFingerprint: "x", appliedAt: Date(timeIntervalSince1970: 0),
                                              fields: SidecarRuleFields(sampleID: nil, conditions: [:], substrateTags: [])))
        sidecar.userOverrides.conditions["temperature"] = ManualValueOverride(value: "300K", reason: "manual", at: Date(timeIntervalSince1970: 0))
        switch fault {
        case "damaged": try Data("{".utf8).write(to: file)
        case "locked folder":
            try LibrarySidecarWriter().saveSidecar(sidecar, at: file)
            try setPermissions(0o555, folder)
        default: break
        }
        defer { try? setPermissions(0o755, folder) }
        let before = try? Data(contentsOf: file)
        let measurement = AppliedMeasurement(id: file.path, workflow: "ahe", workflowDisplayName: "AHE", conditions: [:], appliedAt: Date(), sourceFileName: "a.dat")

        world.store.saveConditionOverride(measurement: measurement, conditionId: "temperature", value: "10K")
        world.store.removeConditionOverride(measurement: measurement, conditionId: "temperature")
        world.store.saveWorkflowOverride(measurement: measurement, workflowOverride: "iv")
        world.store.clearWorkflowOverride(measurement: measurement)

        #expect(alerts.shown.map(\.title) == Array(repeating: "Save Failed", count: 4))
        #expect(alerts.shown.allSatisfy { !$0.message.isEmpty })
        #expect((try? Data(contentsOf: file)) == before)
    }
}
