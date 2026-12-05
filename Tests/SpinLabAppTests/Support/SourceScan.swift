import Foundation

/// Source-inspection helpers. A missing, unreadable or empty scan input throws, so a
/// "must not contain" assertion can never pass without having looked at any source.
/// An empty *match* list is a legitimate result.

enum SourceScanError: Error {
    case notADirectory(String)
    case cannotEnumerate(String)
    case noSwiftFiles(String)
}

func requiredSwiftFiles(under directory: URL) throws -> [URL] {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
          isDirectory.boolValue else {
        throw SourceScanError.notADirectory(directory.path)
    }
    var enumerationError: Error?
    guard let enumerator = FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles],
        errorHandler: { _, error in
            enumerationError = error
            return false
        }
    ) else {
        throw SourceScanError.cannotEnumerate(directory.path)
    }
    let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    if let enumerationError { throw enumerationError }
    guard !files.isEmpty else { throw SourceScanError.noSwiftFiles(directory.path) }
    return files
}

/// Names of the Swift files under `directory` whose text contains `pattern`.
func swiftFileNames(containing pattern: String, under directory: URL) throws -> [String] {
    try requiredSwiftFiles(under: directory)
        .filter { try String(contentsOf: $0, encoding: .utf8).contains(pattern) }
        .map(\.lastPathComponent)
}
