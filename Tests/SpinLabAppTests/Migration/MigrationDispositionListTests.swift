import Foundation
import Testing
@testable import SpinLabApp

@Suite("WP8 3-omega disposition list (fail-closed)")
struct MigrationDispositionListTests {
    private func entries(oneOmega: Int = 6, declined: Int = 107) -> [ThreeOmegaDispositionList.Entry] {
        (0 ..< oneOmega).map { .init(sha256: String(format: "%064x", $0), disposition: .oneOmegaOnly) }
            + (0 ..< declined).map { .init(sha256: String(format: "%064x", 1000 + $0), disposition: .declined) }
    }

    private func write(_ entries: [ThreeOmegaDispositionList.Entry], in dir: URL) throws -> URL {
        struct File: Encodable { var version = 1; var entries: [ThreeOmegaDispositionList.Entry] }
        let url = dir.appending(path: "list.json")
        try JSONEncoder().encode(File(entries: entries)).write(to: url)
        return url
    }

    private func temp() throws -> URL { try MigrationTestSupport.makeBase() }

    @Test("a synthetic 6/107 list with the right digest loads")
    func loads() throws {
        let dir = try temp(); defer { try? FileManager.default.removeItem(at: dir) }
        let list = entries()
        let loaded = try ThreeOmegaDispositionList.load(from: write(list, in: dir), expectedDigest: ThreeOmegaDispositionList.digest(of: list))
        #expect(loaded.dispositionBySHA256.count == 113)
        #expect(loaded.dispositionBySHA256[String(format: "%064x", 0)] == .oneOmegaOnly)
    }

    @Test("missing list, wrong digest and wrong counts all stop")
    func failsClosed() throws {
        let dir = try temp(); defer { try? FileManager.default.removeItem(at: dir) }
        let list = entries()
        let digest = ThreeOmegaDispositionList.digest(of: list)
        #expect(throws: MigrationError.self) { try ThreeOmegaDispositionList.load(from: dir.appending(path: "none.json"), expectedDigest: digest) }
        let url = try write(list, in: dir)
        #expect(throws: MigrationError.self) { try ThreeOmegaDispositionList.load(from: url, expectedDigest: String(repeating: "0", count: 64)) }
        let short = entries(oneOmega: 5)
        let shortURL = try write(short, in: dir)
        #expect(throws: MigrationError.self) { try ThreeOmegaDispositionList.load(from: shortURL, expectedDigest: ThreeOmegaDispositionList.digest(of: short)) }
        var duplicated = list
        duplicated.append(list[0])
        let dupURL = try write(duplicated, in: dir)
        #expect(throws: MigrationError.self) { try ThreeOmegaDispositionList.load(from: dupURL, expectedDigest: ThreeOmegaDispositionList.digest(of: duplicated)) }
    }

    @Test("a required list that is missing stops the whole migration before anything is built")
    func sessionStops() throws {
        let f = try MigrationTestSupport.makeFixture(); defer { f.cleanup() }
        let session = f.session(policy: .required(url: f.base.appending(path: "none.json"), expectedDigest: "00"))
        defer { session.abandon() }
        try session.freeze()
        #expect(throws: MigrationError.self) { _ = try session.preflight() }
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
    }

    @Test("a listed file gets its disposition recorded as the Source's interpretation")
    func dispositionApplied() throws {
        let f = try MigrationTestSupport.makeFixture(); defer { f.cleanup() }
        let scan = V1LibraryScanner().scan(rootURL: f.source)
        let source = try #require(scan.samples.first { $0.uid == f.uidA }?.sources.first { $0.relativePath.hasSuffix("run.dat") })
        let one = V2LibraryBuilder.context(for: source, disposition: .oneOmegaOnly, oldPath: "p")
        #expect(one.interpretation[StandardizationDisposition.interpretationKey] == "profile:threeomega_zurich_lvm_1omega_only")
        let declined = V2LibraryBuilder.context(for: source, disposition: .declined, oldPath: "p")
        #expect(declined.interpretation[StandardizationDisposition.interpretationKey] == "declined")
    }
}
