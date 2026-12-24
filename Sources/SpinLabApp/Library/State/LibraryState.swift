import Foundation
import Observation

/// The single pending-navigation record: a full navigation that a dirty Drawer
/// draft deferred. There is never more than one waiting record.
struct LibraryPendingNavigation {
    /// Drawer identity whose draft the user is being asked about.
    struct DraftBinding {
        var prefix: String?
        var batchId: String?
        var sampleId: String?
    }

    var target: AppRoutePath
    /// The Drawer draft this request was deferred for. Save/Discard act only if
    /// the live draft still has this identity; otherwise the request is stale.
    var boundDraft: DraftBinding
}

@Observable
final class LibraryState {
    var sampleEditBaseSample: LibrarySample?
    var sampleEditOriginalDraft: LibrarySampleEditDraft?
    var pendingNavigation: LibraryPendingNavigation?
}
