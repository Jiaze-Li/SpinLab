import Foundation
import Observation
import SpinLabDomain

/// The Library root that owns the current analysis.
///
/// Each workflow has its own root on purpose. After the user switches Library, an analysis made
/// before the switch still belongs to the Library it was read from until that workflow searches again.
@MainActor
@Observable
final class WorkbenchLibraryLink {
    /// Set by the Shell on a search, by a pack restore or by a reopened Plot; empty before that.
    var rootPath: String = ""
}

/// A workflow store that reaches the Library through its `WorkbenchLibraryLink`.
@MainActor
protocol WorkbenchLibraryLinked: AnyObject {
    var libraryLink: WorkbenchLibraryLink { get }
}

extension WorkbenchLibraryLinked {
    var lastLibraryRootPath: String {
        get { libraryLink.rootPath }
        set { libraryLink.rootPath = newValue }
    }

    /// Keeps the current root; without one, takes the vault's, so that saving works after a pack
    /// restore without a search.
    func adoptLibraryRootIfUnset(from vault: AnalysisVault?) {
        if lastLibraryRootPath.isEmpty, let root = vault?.libraryRootPath {
            lastLibraryRootPath = root
        }
    }
}
