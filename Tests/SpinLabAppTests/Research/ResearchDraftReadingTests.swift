import Foundation
import Testing
@testable import SpinLabApp

/// What an agent without history has to go on when it writes a draft: the documented example and the messages (#1018).
@Suite("Reading a research draft")
struct ResearchDraftReadingTests {
    private func read(_ text: String) throws -> ResearchDraft {
        let file = FileManager.default.temporaryDirectory.appending(path: "draft-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(text.utf8).write(to: file)
        return try InboxAgentCommandLine.readDraft(file.path)
    }

    private func example() throws -> String {
        let page = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "docs/architecture/inbox/AGENT_CLI.md")
        let blocks = try String(contentsOf: page, encoding: .utf8).components(separatedBy: "```json\n").dropFirst().map { $0.components(separatedBy: "\n```")[0] }
        return try #require(blocks.first { $0.contains(ResearchContract.draftSchema) })
    }

    @Test("The example in the documentation is a complete draft with every field spelled as the code reads it")
    func documentedExample() throws {
        let text = try example()
        let draft = try read(text)
        #expect(!draft.claims.isEmpty && !draft.evidence.isEmpty && !draft.synthesis.next.isEmpty && draft.localOnly == true)
        // A misspelled optional field would be ignored silently: everything written must survive reading.
        func names(_ value: Any) -> Set<String> {
            if let object = value as? [String: Any] { return object.reduce(into: Set(object.keys)) { $0.formUnion(names($1.value)) } }
            return (value as? [Any])?.reduce(into: Set<String>()) { $0.formUnion(names($1)) } ?? []
        }
        let written = try JSONSerialization.jsonObject(with: Data(text.utf8))
        let kept = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft))
        #expect(names(written).subtracting(names(kept)).isEmpty, "\(names(written).subtracting(names(kept)))")
    }

    @Test("An unreadable draft names the field")
    func namesTheField() throws {
        let text = try example()
        func message(_ from: String, _ to: String) -> String {
            #expect(text.contains(from))
            do { _ = try read(text.replacingOccurrences(of: from, with: to)); return "" } catch { return error.localizedDescription }
        }
        #expect(message("\"summary\"", "\"sumary\"").contains("summary is missing"))
        #expect(message("\"state\": \"uncertain\"", "\"state\": \"open\"").contains("claims[1].state"))
        #expect(message("\"harmonic\": 3", "\"harmonic\": \"3w\"").contains("evidence[0].harmonic"))
    }
}
