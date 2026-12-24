import Foundation

struct AppRouteStack: Equatable {
    var paths: [AppRoutePath]

    init(paths: [AppRoutePath]) {
        self.paths = paths
    }

    var terminalPath: AppRoutePath? {
        paths.last
    }
}

@MainActor
struct AppRouter {
    func routePath(for nodeKind: SidebarMenuNodeKind) -> AppRoutePath? {
        switch nodeKind {
        case let .area(area):
            switch area {
            case .inbox:
                return .inbox
            case .workbench:
                return .workbench
            case .library:
                return .library
            case .publish:
                return .publish
            }
        case .inboxReserved:
            return .inbox
        case let .workbenchWorkflow(id):
            return .workbenchWorkflow(id: id)
        case let .libraryWorkflowGallery(id):
            return .libraryWorkflowGallery(id: id)
        case .librarySearch:
            return .librarySearch
        case .libraryTrash:
            return .libraryTrash
        case let .libraryBatch(prefix, batchId, sampleId):
            return .libraryDrawer(prefix: prefix, batchId: batchId, sampleId: sampleId)
        case .libraryPrefix, .libraryWorkflowsGroup, .info:
            return nil
        }
    }

    func navigate(to path: AppRoutePath, perform: (AppRoutePath) -> Void) {
        perform(path)
    }

    func navigate(to stack: AppRouteStack, perform: (AppRoutePath) -> Void) {
        // Only the terminal path is committed. Earlier entries are context for
        // humans/links; executing them would commit intermediate pages (and run
        // the dirty-draft guard once per segment) before the real target.
        guard let terminal = stack.terminalPath else {
            return
        }
        navigate(to: terminal, perform: perform)
    }
}
