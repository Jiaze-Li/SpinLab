import Foundation
import SpinLabCore

/// Keep interrupted copies and previously migrated or rolled-back roots read-only.
enum LibraryOpenGuard {
    static let legacyReason = "This Library uses an old format. Open it with an older version of SpinLab."

    static func blockReason(rootURL: URL) -> String? {
        let metadata = rootURL.appending(path: "_spinlab")
        let unreadable = "Cannot inspect Library metadata safely. This Library is read-only."
        var info = stat()
        if lstat(metadata.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR else { return unreadable }
        } else if errno != ENOENT {
            return unreadable
        }
        for (name, reason) in [
            ("migration_in_progress.json", "This Library has an unfinished migration. It is read-only."),
            ("migrated_to.json", "This Library was migrated or rolled back. It is read-only.")
        ] {
            // A sentinel blocks even when corrupt. Never follow a link or open a pipe.
            let marker = metadata.appending(path: name)
            if lstat(marker.path, &info) == 0 {
                return info.st_mode & S_IFMT == S_IFREG ? reason : unreadable
            }
            if errno != ENOENT { return unreadable }
        }
        switch LibraryLayoutRouter.resolve(rootURL: rootURL) {
        case .v1: return legacyReason
        case .v2, .uninitialized: return nil
        case let .invalid(error): return error.localizedDescription
        }
    }

    @discardableResult
    static func acquire(_ lease: LibraryWriteLease, rootURL: URL?, as holder: LibraryWriteLease.Holder = .app) -> LibraryWriteLease.State {
        let state = lease.acquire(rootURL: rootURL, as: holder)
        guard let rootURL, let reason = blockReason(rootURL: rootURL) else { return state }
        return lease.restrictToReadOnly(reason: reason)
    }
}
