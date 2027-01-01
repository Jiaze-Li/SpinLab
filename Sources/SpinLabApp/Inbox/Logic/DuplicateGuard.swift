import Foundation

/// Lets each measurement file into an import once: by path, against earlier imports and this one.
/// Equal content under another name is caught later, by `InboxFeatureStore.startImportFiles`.
struct DuplicateGuard {
    private let excludedOriginalPaths: Set<String>
    private var seenOriginalPaths: Set<String> = []

    init(
        excludedOriginalPaths: Set<String> = []
    ) {
        self.excludedOriginalPaths = Set(excludedOriginalPaths.map(Self.normalizedPath))
    }

    mutating func accepts(originalPath: String) -> Bool {
        let normalizedPath = Self.normalizedPath(originalPath)
        guard !excludedOriginalPaths.contains(normalizedPath) else {
            return false
        }
        guard seenOriginalPaths.insert(normalizedPath).inserted else {
            return false
        }

        return true
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
