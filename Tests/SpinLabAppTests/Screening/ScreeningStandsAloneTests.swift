import Foundation
import Testing

/// The screening engine (`Workbench/Screening/Logic`) is an analysis of its own (#1167). The compiler keeps the rest of SpinLab out: the
/// engine is a module without any dependency. What the compiler lets through fails here and cannot be merged: an import, a file, the
/// clock, chance, a state.
@Suite("Screening: the engine stands alone")
struct ScreeningStandsAloneTests {
    private static let engine = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/SpinLabApp/Workbench/Screening/Logic", directoryHint: .isDirectory)

    /// The code without comments. Texts stay: what stands in `\()` is code too.
    private static func code(_ text: String) -> String { text.replacingOccurrences(of: #"(?m)(^|\s)//.*$"#, with: "", options: .regularExpression) }

    private static func words(_ code: String) -> Set<String> { Set(code.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init)) }

    /// What the engine may not name, and why.
    private static let forbidden: [(words: Set<String>, why: String)] = [
        (["FileManager", "FileHandle", "UserDefaults", "Bundle", "Process", "ProcessInfo", "URL", "URLSession", "NotificationCenter", "contentsOf"], "reaches files, settings or the network"),
        (["Date", "Clock", "ContinuousClock", "Calendar", "UUID", "random", "randomElement", "shuffled", "Task", "DispatchQueue", "async"], "depends on time, chance or threads"),
    ]

    private static func problems(_ text: String) throws -> [String] {
        let code = Self.code(text), names = words(code)
        let imports = code.split(separator: "\n").filter { words(String($0)).contains("import") && $0 != "import Foundation" }.map { "`\($0)`: only Foundation" }
        let reaches = forbidden.flatMap { rule in names.intersection(rule.words).sorted().map { "\($0) \(rule.why)" } }
        let state = code.contains(try Regex(#"(?m)^(\w+(\(\w+\))? )*(var |\s*(\w+(\(\w+\))? )*static var )\w+(: [^={]+)? ="#)) ? ["keeps a state"] : []
        return imports + reaches + state
    }

    @Test("The engine imports Foundation only, reaches nothing outside and keeps nothing")
    func standsAlone() throws {
        let files = try #require(FileManager.default.enumerator(at: Self.engine, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 5)
        for file in files {
            #expect(try Self.problems(String(contentsOf: file, encoding: .utf8)) == [], "\(file.lastPathComponent)")
        }
    }

    @Test("The check finds each thing it forbids", arguments: [
        "import SpinLabCore", "let text = \"\\(Date())\"", "let store = FileManager.default", "let text = try String(contentsOf: file)", "let now = Date()",
        "enum Kept {\n    static var last: String? = nil\n}", "    private static var count = 0", "    package static var count = 0", "var shared = 1", "nonisolated(unsafe) var shared = 1",
    ])
    func findsViolations(_ code: String) throws {
        #expect(try !Self.problems("import Foundation\n\n\(code)\n").isEmpty)
        #expect(try Self.problems("import Foundation\n\n/// \(code.replacingOccurrences(of: "\n", with: " "))\nlet limit = 3\n").isEmpty)
    }
}
