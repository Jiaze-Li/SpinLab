import Foundation
import SpinLabCore

struct SaveLibrarySampleEditsUseCase {
    struct Input {
        var rootPath: String?
        var draft: LibrarySampleEditDraft?
        var baseSample: LibrarySample?
    }

    struct Output {
        var clearDraft: Bool
        var rootURLForCommit: URL?
        var nonFatalError: AppError?
    }

    func execute(
        input: Input,
        snapshotIndexFromFilesystem: (URL) -> LibraryIndex,
        applyDraft: (LibrarySampleEditDraft, LibrarySample) throws -> LibrarySample,
        updateSample: (LibrarySample, URL) throws -> String?
    ) -> Result<Output, AppError> {
        guard let rootPath = input.rootPath else {
            return .failure(.validation("Select a Library Root first."))
        }
        guard let draft = input.draft,
              let base = input.baseSample else {
            return .failure(.validation("No active edit draft."))
        }
        guard draft.sampleId == base.id else {
            return .failure(.state("Selection changed. Restart edit for the selected sample."))
        }

        let rootURL = URL(fileURLWithPath: rootPath)
        let snapshot = snapshotIndexFromFilesystem(rootURL)
        guard let current = snapshot.samples.first(where: { $0.id == draft.sampleId }) else {
            return .failure(.notFound("Selected sample no longer exists."))
        }
        guard current.updatedAt == draft.baseUpdatedAt else {
            return .failure(.state("Sample changed on disk. Reload and edit again."))
        }

        do {
            let updated = try applyDraft(draft, current)
            // Re-check right before the write: another writer may have changed the sample
            // since the first snapshot, and the write below would silently overwrite it.
            guard let latest = snapshotIndexFromFilesystem(rootURL).samples.first(where: { $0.id == draft.sampleId }),
                  latest.updatedAt == draft.baseUpdatedAt else {
                return .failure(.state("Sample changed on disk. Reload and edit again."))
            }
            let historyWarning = try updateSample(updated, rootURL)
            return .success(Output(
                clearDraft: true,
                rootURLForCommit: rootURL,
                nonFatalError: historyWarning.map { .io($0) }
            ))
        } catch {
            return .failure(AppError.from(error, fallback: "Failed to save sample edits."))
        }
    }
}
