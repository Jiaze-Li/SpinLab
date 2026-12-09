import Foundation
import Testing
@testable import SpinLabApp

/// #349: the Inbox duplicate-content check must say "unknown" when it cannot read, never "no duplicate".
@Suite("Inbox V2 duplicate-content check")
struct V2DuplicateSourceCheckTests {
    typealias T = AssetTestSupport

    @Test("A stored file is a duplicate for its owner Sample only, with its dataset noted")
    func duplicateOnlyForOwner() throws {
        let s = try T.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let file = try T.writeFixture()
        let stored = try T.ingest(s, file: file, target: s.uidA)

        let results = V2DuplicateSourceCheck.evaluate(fileURL: file, sampleUIDs: [s.uidA, s.uidB], rootURL: s.root, service: s.service)
        guard case .duplicate(let sources, let hasDataset) = results[s.uidA] else {
            Issue.record("expected duplicate, got \(String(describing: results[s.uidA]))")
            return
        }
        #expect(sources.map(\.id) == [stored.sourceID])
        #expect(hasDataset == !stored.datasetIDs.isEmpty)
        #expect(results[s.uidB] == .noDuplicate)
    }

    @Test("A new file is not a duplicate")
    func newFileIsNotDuplicate() throws {
        let s = try T.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let file = try T.writeFixture()
        let results = V2DuplicateSourceCheck.evaluate(fileURL: file, sampleUIDs: [s.uidA], rootURL: s.root, service: s.service)
        #expect(results == [s.uidA: .noDuplicate])
    }

    @Test("An unreadable source file is unknown for every target, not 'no duplicate'")
    func unreadableFileIsUnknown() throws {
        let s = try T.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let missing = FileManager.default.temporaryDirectory.appending(path: "SpinLab_missing_\(UUID().uuidString).ibw")
        let results = V2DuplicateSourceCheck.evaluate(fileURL: missing, sampleUIDs: [s.uidA, s.uidB], rootURL: s.root, service: s.service)
        #expect(results.count == 2)
        for uid in [s.uidA, s.uidB] {
            guard case .unknown = results[uid] else {
                Issue.record("expected unknown for \(uid), got \(String(describing: results[uid]))")
                continue
            }
        }
    }

    @Test("An unreadable asset index is unknown, not 'no duplicate'")
    func unreadableIndexIsUnknown() throws {
        let s = try T.makeScenario()
        defer { try? FileManager.default.removeItem(at: s.root) }
        let file = try T.writeFixture()
        try T.ingest(s, file: file, target: s.uidA)
        try Data("not sqlite".utf8).write(to: LibraryAssetDatabase.databaseURL(rootURL: s.root))

        let results = V2DuplicateSourceCheck.evaluate(fileURL: file, sampleUIDs: [s.uidA], rootURL: s.root, service: s.service)
        guard case .unknown = results[s.uidA] else {
            Issue.record("expected unknown, got \(String(describing: results[s.uidA]))")
            return
        }
    }
}
