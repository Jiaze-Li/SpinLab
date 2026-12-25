import Foundation

/// The file-system and Library access the Workbench stores are given.
struct WorkbenchEnvironment {
    var fileManager: FileManager = .default
    var libraryAccess: any LibraryAccessCapability = LibraryStore()

    static let live = WorkbenchEnvironment()
}
