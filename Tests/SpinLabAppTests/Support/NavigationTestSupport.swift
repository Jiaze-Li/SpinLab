import Foundation
@testable import SpinLabApp

// Deep-link strings are a test harness for navigation only: the app registers no URL scheme and
// nothing in product code builds or parses them, so they live here (dead-code batch 6, #363).

extension AppRouteStack {
    init(_ path: AppRoutePath) {
        self.init(paths: [path])
    }
}

extension AppRouter {
    // MARK: Deep links

    /// Percent-encodes one path segment. `/` and `%` are always escaped so a
    /// Sample/Batch key containing `/` stays a single, reversible segment.
    static func encodeSegment(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/%")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func decodeSegment(_ value: String) -> String {
        value.removingPercentEncoding ?? value
    }

    /// Canonical deep link for a route. Inverse of `deepLinkToRouteStack` for
    /// every route that has a link form.
    /// Returns nil for targets with no link form (e.g. archived-record opens).
    func deepLink(for path: AppRoutePath) -> String? {
        let enc = Self.encodeSegment
        switch path {
        case .inbox:
            return "inbox"
        case .publish:
            return "publish"
        case .workbench, .workbenchArea:
            return "workbench"
        case .workbenchArchivedRecord:
            return nil
        case let .workbenchWorkflow(id):
            return "workbench/\(enc(id))"
        case .library:
            return "library"
        case .librarySearch:
            return "library/search"
        case .libraryTrash:
            return "library/trash"
        case let .libraryDrawer(prefix, batchId, sampleId):
            var link = "library/\(enc(prefix))/\(enc(batchId))"
            if let sampleId {
                link += "/\(enc(sampleId))"
            }
            return link
        case let .libraryWorkflowGallery(id):
            return "library/workflows/\(enc(id))"
        }
    }

    func deepLinkToRouteStack(_ deepLink: String) -> AppRouteStack? {
        let normalized = deepLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return nil
        }
        let components = normalized.split(separator: "/").map { Self.decodeSegment(String($0)) }.filter { !$0.isEmpty }
        guard !components.isEmpty else {
            return nil
        }

        let root = components[0].lowercased()
        switch root {
        case "inbox":
            return AppRouteStack(.inbox)
        case "publish":
            return components.count == 1 ? AppRouteStack(.publish) : nil
        case "workbench":
            if components.count >= 2 {
                return AppRouteStack(paths: [.workbench, .workbenchWorkflow(id: components[1])])
            }
            return AppRouteStack(.workbench)
        case "library":
            if components.count == 1 {
                return AppRouteStack(.library)
            }
            if components.count == 2 && components[1].lowercased() == "search" {
                return AppRouteStack(.librarySearch)
            }
            if components.count == 2 && components[1].lowercased() == "trash" {
                return AppRouteStack(.libraryTrash)
            }
            if components.count == 2 && components[1].lowercased() == "management" {
                return AppRouteStack(.library)
            }
            if components.count == 3 && components[1].lowercased() == "workflows" {
                return AppRouteStack(paths: [.library, .libraryWorkflowGallery(id: components[2])])
            }
            if components[1].lowercased() == "workflows" {
                return components.count == 2 ? AppRouteStack(.library) : nil
            }
            // library/<prefix>/<batch>[/<sample>]. More than four raw segments
            // means an unescaped "/" inside a key: ambiguous, so refuse it
            // rather than guess (and possibly open a different sample).
            if components.count >= 3 && components.count <= 4 {
                let sampleId = components.count == 4 ? components[3] : nil
                return AppRouteStack(paths: [.library, .libraryDrawer(prefix: components[1], batchId: components[2], sampleId: sampleId)])
            }
            return nil
        default:
            return nil
        }
    }
}

extension SpinLabAppState {
    func openDeepLink(_ path: String) -> Bool {
        let router = AppRouter()
        guard let stack = router.deepLinkToRouteStack(path) else {
            return false
        }
        navigate(to: stack)
        return true
    }

    func openArchivedRecordInWorkbench(_ recordID: UUID) {
        navigate(to: .workbenchArchivedRecord(id: recordID))
    }
}
