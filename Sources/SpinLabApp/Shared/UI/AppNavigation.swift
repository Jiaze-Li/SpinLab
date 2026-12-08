import Foundation

// App-wide navigation vocabulary. Areas name areas and targets with it; App performs the navigation.

enum AppArea: String, CaseIterable, Identifiable, Codable {
    case inbox = "Inbox"
    case workbench = "Workbench"
    case library = "Library"
    case publish = "Publish"

    var id: String { rawValue }
}

/// A navigation target anywhere in the app.
enum AppRoutePath: Equatable {
    case inbox
    case workbench
    /// Switch to the Workbench area keeping whatever Workbench route it had.
    case workbenchArea
    /// Open a specific archived record in the Workbench. The record ID is part
    /// of the target so a deferred request keeps (and is compared by) it.
    case workbenchArchivedRecord(id: UUID)
    case workbenchWorkflow(id: String)
    /// Library Management (Library root).
    case library
    /// Library Search workspace.
    case librarySearch
    /// Library Trash workspace.
    case libraryTrash
    /// Library Sample Workspace for the given Batch / Sample.
    case libraryDrawer(prefix: String, batchId: String, sampleId: String?)
    case libraryWorkflowGallery(id: String)
    /// Publish area: web library publishing status and trigger.
    case publish
}

/// Result of a navigation request. Only `.committed` changes any state.
enum NavigationOutcome: Equatable {
    /// Guard cleared; Route, Selection and Focus were committed together.
    case committed
    /// Deferred behind the unsaved-edit prompt; nothing was changed.
    case deferred
    /// A different request is already waiting on the prompt; nothing changed.
    case blockedByPendingRequest
    /// The target no longer exists (e.g. archived record gone); nothing changed
    /// and the user was told.
    case aborted
}
