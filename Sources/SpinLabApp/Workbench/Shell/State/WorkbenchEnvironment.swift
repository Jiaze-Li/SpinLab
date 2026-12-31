import Foundation

/// The Library access the Workbench stores are given.
struct WorkbenchEnvironment {
    var libraryAccess: any LibraryAccessCapability = LibraryStore()

    static let live = WorkbenchEnvironment()
}
