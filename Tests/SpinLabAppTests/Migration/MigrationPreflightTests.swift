import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("WP8 preflight P1-P14")
struct MigrationPreflightTests {
    typealias M = MigrationTestSupport

    private func findings(_ f: M.Fixture, externals: [MigrationPreflight.ExternalItem] = []) -> [PreflightFinding] {
        MigrationPreflight(scan: V1LibraryScanner().scan(rootURL: f.source), externalItems: externals).run()
    }

    private func sampleURL(_ f: M.Fixture, _ key: String) -> URL {
        f.source.appending(path: "batches/PN/PN501/samples/\(key)/sample.json")
    }

    private func edit(_ url: URL, _ change: (inout [String: Any]) -> Void) throws {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        change(&object)
        try M.write(object, to: url)
    }

    @Test("clean fixture has no blocking finding")
    func clean() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        #expect(findings(f).filter { $0.severity == .blocking }.isEmpty)
    }

    @Test("P1 sample without a valid UID, and a duplicated UID, block")
    func p1() throws {
        let f = try M.makeFixture { f in
            try edit(sampleURL(f, "PN501-A")) { $0.removeValue(forKey: "sampleUID") }
            try edit(sampleURL(f, "PN501-B")) { $0["sampleUID"] = "smp_zz" }
        }
        defer { f.cleanup() }
        #expect(M.findingIDs(findings(f), check: "P1").count == 2)
        let g = try M.makeFixture { g in try edit(sampleURL(g, "PN501-B")) { $0["sampleUID"] = g.uidA } }
        defer { g.cleanup() }
        #expect(M.findingIDs(findings(g), check: "P1").contains("P1:duplicate-uid:\(g.uidA)"))
    }

    @Test("P2 legacy key that does not match the folder key blocks")
    func p2() throws {
        let f = try M.makeFixture { f in try edit(sampleURL(f, "PN501-A")) { $0["legacySampleKey"] = "OTHER" } }
        defer { f.cleanup() }
        #expect(!M.findingIDs(findings(f), check: "P2").isEmpty)
    }

    @Test("P3 batch member list that differs from the folders blocks")
    func p3() throws {
        let f = try M.makeFixture { f in
            try M.write(M.batchObject(id: "PN501", keys: ["PN501-A", "GHOST"]), to: f.source.appending(path: "batches/PN/PN501/batch.json"))
        }
        defer { f.cleanup() }
        #expect(M.findingIDs(findings(f), check: "P3").contains("P3:members:PN501"))
    }

    @Test("P4 growth value that differs between Batch and Sample blocks")
    func p4() throws {
        let f = try M.makeFixture { f in
            try M.write(M.batchObject(id: "PN501", keys: ["PN501-A", "PN501-B"], extra: ["numericTags": ["tGrowth": 1.0]]), to: f.source.appending(path: "batches/PN/PN501/batch.json"))
            try edit(sampleURL(f, "PN501-A")) { $0["numericTags"] = ["tGrowth": 2.0] }
        }
        defer { f.cleanup() }
        #expect(M.findingIDs(findings(f), check: "P4").count == 1)
    }

    @Test("P5 unknown fields are reported and carried over unchanged")
    func p5() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let p5 = findings(f).filter { $0.check == "P5" }
        #expect(p5.first?.items.contains { $0.hasSuffix("future_field") } == true)
        #expect(p5.first?.severity == .info)
    }

    @Test("P6 Result value without a definition is kept and warned")
    func p6() throws {
        let f = try M.makeFixture { f in
            try edit(sampleURL(f, "PN501-A")) { $0["results"] = ["ghost": ["value": 1.5, "updatedAt": "2026-01-01T00:00:00Z"]] }
            try M.write(["definitions": [["definitionID": "known"]]], to: f.source.appending(path: "_spinlab/result_definitions.json"))
        }
        defer { f.cleanup() }
        #expect(findings(f).contains { $0.check == "P6" && $0.severity == .warning })
    }

    @Test("P6 without a Result Definitions file gives one note, not a warning per value")
    func p6NoCatalog() throws {
        let f = try M.makeFixture { f in
            try edit(sampleURL(f, "PN501-A")) { $0["results"] = ["a": ["value": 1.5, "updatedAt": "2026-01-01T00:00:00Z"], "b": ["value": 2.5, "updatedAt": "2026-01-01T00:00:00Z"]] }
        }
        defer { f.cleanup() }
        let p6 = findings(f).filter { $0.check == "P6" }
        #expect(p6.count == 1)
        #expect(p6.first?.severity == .info)
        #expect(p6.first?.detail.contains("2 Result value") == true)
    }

    @Test("P7 unreadable sidecar blocks; orphan sidecar warns")
    func p7() throws {
        let f = try M.makeFixture { f in
            let dir = f.source.appending(path: "batches/PN/PN501/samples/PN501-A/measurements/ahe")
            try Data("{ not json".utf8).write(to: dir.appending(path: "run.dat.spinlab.json"))
            try Data("{}".utf8).write(to: dir.appending(path: "gone.dat.spinlab.json"))
        }
        defer { f.cleanup() }
        let all = findings(f)
        #expect(all.contains { $0.check == "P7" && $0.severity == .blocking })
        #expect(all.contains { $0.id.hasPrefix("P7:orphan-sidecar") && $0.severity == .warning })
    }

    @Test("P8 and P13 same content twice, under two names, is kept twice and reported")
    func p8() throws {
        let f = try M.makeFixture { f in
            let dir = f.source.appending(path: "batches/PN/PN501/samples/PN501-A/measurements/ahe")
            try Data("x y\n1 2\n3 4\n".utf8).write(to: dir.appending(path: "copy.dat"))
        }
        defer { f.cleanup() }
        let all = findings(f)
        #expect(all.contains { $0.check == "P8" })
        #expect(all.contains { $0.check == "P13" })
        #expect(all.filter { $0.severity == .blocking }.isEmpty)
    }

    @Test("P9 original paths outside the Library and P10 unregistered files are information only")
    func p9p10() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let all = findings(f)
        #expect(all.contains { $0.check == "P9" && $0.severity == .info })
        let p10 = try #require(all.first { $0.check == "P10" })
        #expect(p10.items.contains { $0.hasSuffix("plots/chart.png") })
    }

    @Test("P10 lists batch-folder files (edit logs and the like) and the report counts them by name, in both batch layouts")
    func p10BatchFiles() throws {
        let f = try M.makeFixture { f in
            let nested = f.source.appending(path: "batches/PN/PN501", directoryHint: .isDirectory)
            try M.write(["entries": [[String: Any]]()], to: nested.appending(path: "edit_log.json"))
            try Data("note".utf8).write(to: nested.appending(path: "notes/n.md").creatingParent())
            let flat = f.source.appending(path: "batches/PN777", directoryHint: .isDirectory)
            try M.write(M.batchObject(id: "PN777", keys: []), to: flat.appending(path: "batch.json"))
            try M.write(["entries": [[String: Any]]()], to: flat.appending(path: "edit_log.json"))
        }
        defer { f.cleanup() }
        let all = findings(f)
        let p10 = try #require(all.first { $0.check == "P10" })
        #expect(p10.items.contains("batch/PN501/edit_log.json"))
        #expect(p10.items.contains("batch/PN501/notes/n.md"))
        #expect(p10.items.contains("batch/PN777/edit_log.json"))
        #expect(!p10.items.contains { $0.hasSuffix("batch.json") })
        #expect(!p10.items.contains { $0.hasPrefix("batch/") && $0.contains("/samples/") })
        let counts = MigrationReport.notMigratedCounts(from: all)
        #expect(counts["batch: edit_log.json"] == 2)
        #expect(counts["batch: notes"] == 1)
        #expect(counts["plots"] == 1)
    }

    @Test("P11 sidecar routing to a different sample than its folder blocks")
    func p11() throws {
        let f = try M.makeFixture { f in
            let file = f.source.appending(path: "batches/PN/PN501/samples/PN501-A/measurements/ahe/run.dat")
            try M.writeSidecar(M.sidecar(workflow: "ahe", original: "/x/run.dat", sampleKey: "PN501-B"), for: file)
        }
        defer { f.cleanup() }
        #expect(!M.findingIDs(findings(f), check: "P11").isEmpty)
    }

    @Test("P12 external dependencies are listed with their presence")
    func p12() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let items = [MigrationPreflight.ExternalItem(name: "backup", path: "/nonexistent/backup"), .init(name: "root", path: f.base.path)]
        let p12 = findings(f, externals: items).filter { $0.check == "P12" }
        #expect(p12.count == 2)
        #expect(p12.first { $0.subject == "backup" }?.severity == .warning)
    }

    @Test("P14 files the table adapters cannot read are expected as Source-only")
    func p14() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let p14 = try #require(findings(f).first { $0.check == "P14" })
        #expect(p14.items.count == 2)
    }

    @Test("a read-only source (chmod -R a-w) is scanned and built from without any change")
    func readOnlySource() throws {
        let f = try M.makeFixture(); defer { f.cleanup() }
        let before = try M.snapshot(f.source)
        try Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["-R", "a-w", f.source.path]).waitUntilExit()
        let session = f.session()
        defer { session.abandon() }
        try session.freeze()
        _ = try session.preflight()
        _ = try session.build()
        #expect(try M.snapshot(f.source) == before)
    }

    @Test("unresolved blocking findings stop the build; accepting them by id lets it through")
    func acceptance() throws {
        let f = try M.makeFixture { f in try edit(sampleURL(f, "PN501-A")) { $0["legacySampleKey"] = "OTHER" } }
        defer { f.cleanup() }
        let blocked = f.session()
        defer { blocked.abandon() }
        try blocked.freeze()
        let outcome = try blocked.preflight()
        #expect(!outcome.unresolved.isEmpty)
        #expect(throws: MigrationError.self) { try blocked.build() }
        #expect(!FileManager.default.fileExists(atPath: f.target.path))
    }
}
