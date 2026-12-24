import Foundation

/// Lets each measurement file into an import once: by path and by file name, against earlier imports and this one.
/// Equal content under another name is caught later, by `InboxFeatureStore.startImportFiles`.
struct DuplicateGuard {
    private let excludedOriginalPaths: Set<String>
    private let excludedFileNames: Set<String>
    private var seenOriginalPaths: Set<String> = []
    private var seenFileNames: Set<String> = []

    init(
        excludedOriginalPaths: Set<String> = [],
        excludedFileNames: Set<String> = []
    ) {
        self.excludedOriginalPaths = Set(excludedOriginalPaths.map(Self.normalizedPath))
        self.excludedFileNames = Set(excludedFileNames.map { $0.lowercased() })
    }

    mutating func accepts(originalPath: String) -> Bool {
        let normalizedPath = Self.normalizedPath(originalPath)
        guard !excludedOriginalPaths.contains(normalizedPath) else {
            return false
        }
        guard seenOriginalPaths.insert(normalizedPath).inserted else {
            return false
        }

        let fileName = URL(fileURLWithPath: originalPath).lastPathComponent.lowercased()
        guard !excludedFileNames.contains(fileName) else {
            return false
        }
        return seenFileNames.insert(fileName).inserted
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }
}
