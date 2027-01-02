import Foundation

/// The open app's side of `--inbox-agent topics save | submit`: it answers what a command hands over for as long as the app
/// runs. It belongs to the app and not to its window: the app keeps the Library locked after its window was closed, so
/// without an answer no command could save until somebody quit it.
enum ResearchSaveResponder {
    @MainActor
    @discardableResult
    static func start(publishing publishStore: PublishFeatureStore) -> Task<Void, Never> {
        Task.detached(priority: .utility) {
            await ResearchTopicSaveQueue.runLoop(
                // Results of the analysis tools come from SpinLab's own data folder, where the command line keeps them too; only tests name another.
                filling: ThreeOmegaResearchEvidence.Filling(),
                shouldKeepLocal: { draft, libraryRoot in
                    PublishFeatureStore.shouldKeepResearchSaveLocal(
                        draft: draft, libraryRoot: libraryRoot, webRepoPath: LibrarySettingsStore().load().webLibraryRepoPath
                    )
                },
                onSaved: { result, draft, libraryRoot in
                    let outcome = PublishFeatureStore.recordResearchSaveForSync(
                        result: result, draft: draft, libraryRoot: libraryRoot, webRepoPath: LibrarySettingsStore().load().webLibraryRepoPath
                    )
                    result.syncState = outcome.syncState.rawValue
                    result.syncHoldReason = outcome.syncHoldReason?.rawValue
                    if let note = outcome.syncNote { result.syncNote = note }
                    if outcome.record?.syncState == .syncPending, let topicID = result.topicID {
                        Task { @MainActor in publishStore.syncResearchTopic(topicID: topicID, libraryRoot: libraryRoot) }
                    }
                }
            )
        }
    }
}
