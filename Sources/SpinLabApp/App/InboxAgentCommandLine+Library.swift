import Foundation
import SpinLabCore

/// Which Library an Agent command works on (#1010). The Library chosen in SpinLab stands in only for a command that
/// reads: a write names its Library, so a word left out or written wrong can never send it to the researcher's own one.
extension InboxAgentCommandLine {
    /// nil when a command that reads names no Library and none is chosen in SpinLab.
    static func library(of command: String, words: StrictArguments, writes: Bool, environment: Environment) throws -> URL? {
        let given = words["--library"]
        if writes, given == nil {
            let chosen = environment.settingsStore.load().rootPath.flatMap { $0.isEmpty ? nil : " SpinLab uses \($0)." } ?? ""
            throw AppError.validation("\(command) writes, so it needs --library <folder>, the Library it works on.\(chosen) Nothing was written.")
        }
        guard let path = given ?? environment.settingsStore.load().rootPath, !path.isEmpty else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        var isDirectory: ObjCBool = false
        if given != nil, !(FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) && isDirectory.boolValue) {
            throw AppError.validation("--library is not a folder")
        }
        if let isolation = environment.isolation, !isolation.authorizesLibraryRoot(root) {
            throw AppError.validation("Isolated test mode: --library must be the isolated Library")
        }
        return root
    }

    /// The Library and the `--out` file of a command, both checked against the isolated folders. The rules are read too.
    static func libraryAndOutput(
        of command: String, words: StrictArguments, writes: Bool = false, environment: Environment
    ) throws -> (library: URL, output: URL?) {
        guard let root = try library(of: command, words: words, writes: writes, environment: environment) else {
            throw AppError.validation("\(command) needs a Library: give --library or choose one in SpinLab")
        }
        let output = try outputFile(words, outside: root, environment: environment)
        _ = environment.configureRules()
        return (root, output)
    }

    static func outputFile(_ words: StrictArguments, outside libraryRoot: URL?, environment: Environment) throws -> URL? {
        guard let output = words["--out"].map({ URL(fileURLWithPath: $0, isDirectory: false) }) else { return nil }
        if let libraryRoot, InboxAgentArchivePlanner.isInside(output, of: libraryRoot) {
            throw AppError.validation("--out may not point into the Library")
        }
        if let isolation = environment.isolation, !isolation.authorizes(output) {
            throw AppError.validation("Isolated test mode: --out must be inside the isolated folders")
        }
        return output
    }

    /// For a change of SpinLab's own records (settings, relay switch), which belong to the Library SpinLab uses.
    static func requireChosenLibrary(of command: String, words: StrictArguments, environment: Environment) throws {
        guard let root = try library(of: command, words: words, writes: true, environment: environment) else { return }
        let chosen = environment.settingsStore.load().rootPath.map { IsolatedLaunch.canonical(URL(fileURLWithPath: $0, isDirectory: true)).path }
        guard environment.isolation != nil || chosen == IsolatedLaunch.canonical(root).path else {
            throw AppError.validation("--library is not the Library SpinLab uses, whose records \(command) changes. Nothing was written.")
        }
    }
}
