import Foundation

/// Moves the files a plan discards (#638) to the Trash. Each file is checked against the plan first: it must still be
/// a regular file inside the input folder with the planned bytes, otherwise it is kept and reported. Only the input
/// folder is touched, never the personal archive or the Library, and the run needs neither `--clean-input` nor a
/// stored Source.
struct InboxAgentDiscardRunner {
    let inputRoot: URL
    var trash: (URL) throws -> Void

    func run(_ files: [InboxAgentPreview.FileEntry]) -> InboxAgentApplyResult.Discard {
        var result = InboxAgentApplyResult.Discard(files: [])
        for file in files {
            let (outcome, reason) = discard(file)
            result.files.append(.init(path: file.path, reason: file.discard ?? "", outcome: outcome, detail: reason))
            switch outcome {
            case "movedToTrash": result.movedToTrash += 1
            case "failed": result.failed += 1
            default: result.kept += 1
            }
        }
        return result
    }

    private func discard(_ file: InboxAgentPreview.FileEntry) -> (String, String?) {
        guard file.state == "local", let sha = file.sha256 else { return ("kept", "The plan holds no bytes for it.") }
        guard let url = InboxAgentInputCleanup.verifiedInput(file.path, in: inputRoot, sha256: sha) else {
            return ("kept", "The file changed or cannot be read since the plan was made.")
        }
        do {
            try trash(url)
            return ("movedToTrash", nil)
        } catch {
            return ("failed", error.localizedDescription)
        }
    }
}
