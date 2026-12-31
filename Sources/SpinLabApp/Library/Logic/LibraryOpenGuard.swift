import Foundation
import SpinLabCore

/// Keep interrupted copies and previously migrated or rolled-back roots read-only.
enum LibraryOpenGuard {
    static let legacyReason = "This Library uses an old format. Open it with an older version of SpinLab."

    static func blockReason(rootURL: URL) -> String? {
        for (name, reason) in [
            ("migration_in_progress.json", "This Library has an unfinished migration. It is read-only."),
            ("migrated_to.json", "This Library was migrated or rolled back. It is read-only.")
        ] {
            let marker = rootURL.appending(path: "_spinlab").appending(path: name)
            var info = stat()
            if lstat(marker.path, &info) == 0 || errno != ENOENT { return reason }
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
