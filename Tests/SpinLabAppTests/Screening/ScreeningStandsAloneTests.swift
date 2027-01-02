import Foundation
import Testing

/// The screening engine (`Workbench/Screening/Logic`) is an analysis of its own (#1167): it uses nothing else of SpinLab and touches
/// nothing outside its report. A change that breaks this fails here and cannot be merged.
@Suite("Screening: the engine stands alone")
struct ScreeningStandsAloneTests {
    private static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources", directoryHint: .isDirectory)

    /// The code without comments. Texts stay: what stands in `\()` is code too.
    private static func code(_ text: String) -> String { text.replacingOccurrences(of: #"(?m)(^|\s)//.*$"#, with: "", options: .regularExpression) }

    private static func words(_ code: String) -> Set<String> { Set(code.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init)) }

    /// What the engine may not do, each with why.
    private static let forbidden = [
        (#"\b(FileManager|FileHandle|UserDefaults|Bundle|Process|ProcessInfo|URL|URLSession|NotificationCenter|Data\(contentsOf)\b"#, "reaches files, settings or the network"),
        (#"\b(Date|Clock|Calendar|UUID|random|randomElement|shuffled|Task|DispatchQueue|async)\b"#, "depends on time, chance or threads"),
        (#"(?m)^\s*(private |fileprivate )?static var \w+(: [^={]+)? ="#, "keeps a state"),
        (#"(?m)^var "#, "keeps a state"),
    ]

    private static func problems(_ text: String, foreign: Set<String>) throws -> [String] {
        let code = Self.code(text)
        let imports = code.split(separator: "\n").filter { $0.contains(#/\bimport\b/#) && $0 != "import Foundation" }.map { "`\($0)`: only Foundation" }
        let names = words(code).intersection(foreign).sorted().map { "\($0) belongs to another part of SpinLab" }
        return try imports + names + forbidden.filter { try code.contains(Regex($0.0)) }.map(\.1)
    }

    private static func declared(_ text: String) throws -> [String] {
        let pattern = try Regex(#"(?m)^(?:package |public |private |fileprivate |final |indirect |@\w+ )*(?:struct|class|enum|actor|protocol|typealias) (\w+)"#, as: (Substring, Substring).self)
        return text.matches(of: pattern).map { String($0.output.1) }
    }

    @Test("The engine uses Foundation and its own types, and nothing else")
    func standsAlone() throws {
        let files = try #require(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        func isEngine(_ file: URL) -> Bool { file.path.contains("/Workbench/Screening/Logic/") }
        let engine = files.filter(isEngine), others = files.filter { !isEngine($0) }
        #expect(engine.count > 5 && others.count > 500)
        let foreign = Set(try others.flatMap { try Self.declared(String(contentsOf: $0, encoding: .utf8)) })
        for file in engine {
            #expect(try Self.problems(String(contentsOf: file, encoding: .utf8), foreign: foreign) == [], "\(file.lastPathComponent)")
        }
    }

    @Test("The check finds each thing it forbids", arguments: [
        "import SpinLabCore", "let quality: ThreeOmegaLoopExtraction.Quality", "let text = \"\\(ThreeOmegaLoopExtraction.limit)\"", "let store = FileManager.default", "let now = Date()",
        "enum Kept {\n    static var last: String? = nil\n}", "    private static var count = 0", "var shared = 1",
    ])
    func findsViolations(_ code: String) throws {
        #expect(try !Self.problems("import Foundation\n\n\(code)\n", foreign: ["ThreeOmegaLoopExtraction"]).isEmpty)
        #expect(try Self.problems("import Foundation\n\n/// \(code.replacingOccurrences(of: "\n", with: " "))\nlet limit = 3\n", foreign: ["ThreeOmegaLoopExtraction"]).isEmpty)
    }
}
