import Foundation
@testable import SpinLabApp
@testable import SpinLabDomain

// Drives the production snapshot path: capture through `InteractionSnapshotCoordinator`, the
// debounced store, a JSON round trip standing in for the disk, then `restoreAll` into fresh stores.

/// Keeps the snapshot as encoded bytes, so only what survives serialization comes back.
@MainActor
final class WorkbenchSnapshotDiskStandIn: SpinLabPersistence {
    var data: Data?
    var saveCount = 0

    init(snapshot: SpinLabInteractionSnapshot? = nil) {
        data = snapshot.flatMap { try? JSONEncoder().encode($0) }
    }

    var stored: SpinLabInteractionSnapshot {
        data.flatMap { try? JSONDecoder().decode(SpinLabInteractionSnapshot.self, from: $0) }
            ?? SpinLabInteractionSnapshot()
    }

    func loadPendingImports() -> [SpinLabDomain.PendingImport] { [] }
    func savePendingImports(_ imports: [SpinLabDomain.PendingImport]) {}
    func loadArchivedRecords() -> [SpinLabDomain.ArchivedRecord] { [] }
    func saveArchivedRecords(_ records: [SpinLabDomain.ArchivedRecord]) {}
    func loadProjects() -> [SpinLabDomain.Project] { [] }
    func saveProjects(_ projects: [SpinLabDomain.Project]) {}
    func loadInteractionSnapshot() -> SpinLabInteractionSnapshot { stored }
    func saveInteractionSnapshot(_ snapshot: SpinLabInteractionSnapshot) {
        saveCount += 1
        data = try? JSONEncoder().encode(snapshot)
    }
}

/// One app run: fresh stores restored from `disk`, ready to capture.
struct WorkbenchSnapshotSession {
    let coordinator: InteractionSnapshotCoordinator
    let inbox: InboxFeatureStore
    let library: LibraryFeatureStore
    let workbench: WorkbenchFeatureStore

    @MainActor
    func saveNow() {
        coordinator.captureAll(
            selectedArea: .workbench,
            inboxStore: inbox,
            libraryStore: library,
            workbenchStore: workbench,
            source: "test"
        )
        coordinator.flushNow(source: "test")
    }
}

@MainActor
func launchWorkbenchSession(_ disk: WorkbenchSnapshotDiskStandIn) -> WorkbenchSnapshotSession {
    let stub = LocalPersistenceStub(archivedRecords: [], projects: [])
    let session = WorkbenchSnapshotSession(
        coordinator: InteractionSnapshotCoordinator(
            interactionMemory: InteractionMemoryStore(persistence: disk)
        ),
        inbox: InboxFeatureStore(
            inboxRepository: InboxRepository(persistence: stub),
            routingCapabilities: .live,
            ruleRuntime: DefaultRuleRuntimeCapability(ruleProvider: FixedRules.bundled)
        ),
        library: LibraryFeatureStore(),
        workbench: WorkbenchFeatureStore(libraryRepository: LibraryRepository(persistence: stub))
    )
    session.coordinator.restoreAll(
        selectedAreaSetter: { _ in },
        inboxStore: session.inbox,
        libraryStore: session.library,
        workbenchStore: session.workbench
    )
    session.coordinator.markReady()
    return session
}
