import Foundation

/// Source-inspection helpers. A missing, unreadable or empty scan input throws, so a
/// "must not contain" assertion can never pass without having looked at any source.
/// An empty *match* list is a legitimate result.

enum SourceScanError: Error {
    case notADirectory(String)
    case cannotEnumerate(String)
    case noSwiftFiles(String)
    case notExactlyOne(String, [String])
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

/// The one Workbench source named `fileName`, wherever its Shell or workflow directory is.
/// Throws unless exactly one exists, so a renamed or duplicated file never passes silently.
func workbenchSourceURL(_ fileName: String, projectRoot: URL) throws -> URL {
    let workbench = projectRoot.appendingPathComponent("Sources/SpinLabApp/Workbench", isDirectory: true)
    let matches = try requiredSwiftFiles(under: workbench).filter { $0.lastPathComponent == fileName }
    guard matches.count == 1 else { throw SourceScanError.notExactlyOne(fileName, matches.map(\.path)) }
    return matches[0]
}

/// The `Logic` directories of the Workbench shell and of every workflow.
func workbenchLogicDirectories(projectRoot: URL) throws -> [URL] {
    let workbench = projectRoot.appendingPathComponent("Sources/SpinLabApp/Workbench", isDirectory: true)
    let workflows = workbench.appendingPathComponent("Workflows", isDirectory: true)
    let names = try FileManager.default.contentsOfDirectory(atPath: workflows.path).filter { !$0.hasPrefix(".") }
    return [workbench.appendingPathComponent("Shell/Logic", isDirectory: true)]
        + names.sorted().map { workflows.appendingPathComponent("\($0)/Logic", isDirectory: true) }
}
